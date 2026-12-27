import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../database/database.dart';
import '../model/gallery.dart';
import '../model/gallery_history_model.dart';
import '../model/gallery_url.dart';
import '../network/eh_request.dart';
import '../setting/user_setting.dart';
import '../utils/convert_util.dart';

final readLaterService = ReadLaterService();

class ReadLaterEntry {
  const ReadLaterEntry({required GalleryUrl galleryUrl, required String title}) : this._(galleryUrl, title, null, null);

  const ReadLaterEntry._(this.galleryUrl, this.title, this._savedAt, this._details);

  final GalleryUrl galleryUrl;
  final String title;
  final String? _savedAt;
  final Map<String, dynamic>? _details;

  Map<String, dynamic>? get _visible {
    if (galleryUrl.isEH) {
      return _details;
    }
    final owner = _details?['owner'];
    return owner is String && owner == _currentOwner() ? _details : null;
  }

  String? get coverUrl => ReadLaterService._validCover(galleryUrl, _visible?['coverUrl']);

  static final _date = DateFormat('yyyy-MM-dd HH:mm', 'en_US');

  static String? _minute(Object? value) {
    if (value is! String || value.length < 16) {
      return null;
    }
    final minute = value.substring(0, 16).replaceFirst('T', ' ');
    return _date.tryParseStrict(minute, true) == null ? null : minute;
  }

  // Build only visible cards. A local snapshot carries no favorite, vote,
  // watched-tag, progress or download state. The saved title always wins.
  Gallery get gallery {
    final data = _visible ?? const <String, dynamic>{};
    String text(String key) => data[key] is String ? data[key] as String : '';
    final pages = data['pageCount'];
    final rating = data['rating'];
    final tags = data['tags'];
    final card = galleryHistoryModel2Gallery(GalleryHistoryModel(
      galleryUrl: galleryUrl,
      title: title,
      category: text('category'),
      coverUrl: ReadLaterService._validCover(galleryUrl, data['coverUrl']) ?? '',
      pageCount: pages is int && pages > 0 ? pages : 0,
      rating: rating is num && rating > 0 && rating <= 5 ? rating.toDouble() : 0,
      language: text('language'),
      uploader: text('uploader'),
      publishTime: _minute(data['publishTime']) ?? '',
      isExpunged: data['isExpunged'] == true,
      tags: tags is List ? tags.whereType<String>().toList() : [],
    ));
    if (card.pageCount == 0) {
      card.pageCount = null;
    }
    final labels = data['tagNames'];
    if (labels is Map) {
      for (final tag in card.tags.values.expand((group) => group)) {
        final raw = tag.tagData;
        final label = labels['${raw.namespace}:${raw.key}'];
        if (label is String && label.isNotEmpty) {
          tag.tagData = raw.copyWith(tagName: Value(label));
        }
      }
    }
    return card;
  }
}

// A local EX thumbnail belongs to a verified member. Keep cookies, including
// the raw member ID, out of the reading list and recheck on account changes.
String? _currentOwner() {
  final member = userSetting.ipbMemberId.value;
  if (member == null || !ehRequest.matchesCurrentAccount) {
    return null;
  }
  return sha256.convert(utf8.encode('readLaterCover:$member')).toString();
}

class ReadLaterService extends ChangeNotifier {
  ReadLaterService([this._database]);

  // Keep the original plain title intact for older clients. A cover belongs
  // to exactly one address and one insertion time, even after a downgrade.
  static const _configKey = 'readLater';
  static const _coverKey = 'readLaterCover';
  static const _batchSize = 400;
  final AppDb? _database;

  AppDb get _db => _database ?? appDb;

  // Only accept the sites' static thumbnail paths, including on database
  // reads. No headers, credentials, query strings or local files.
  static final _thumbnail = RegExp(
    r'^https://(?:'
    r'(?:ehgt\.org/(?:t/)?|s\.exhentai\.org/t/)[a-f0-9]{2}/[a-f0-9]{2}/[a-f0-9]{40}-\d+-\d+-\d+-[a-z0-9]+_\d+\.(?:jpg|webp)'
    r'|(?:ehgt\.org|s\.exhentai\.org)/w/\d{2}/\d{3}/\d{5}-[a-z0-9]{8}\.webp'
    r')$',
  );

  static String? _validCover(GalleryUrl gallery, Object? url) {
    return url is String && url.length <= 256 && (!gallery.isEH || url.startsWith('https://ehgt.org/')) && _thumbnail.hasMatch(url) ? url : null;
  }

  // Lists may omit fields available on the detail page. Only carry over
  // public fields with meaningful values. History has no rating provenance.
  static Map<String, dynamic> _publicFields(Map<String, dynamic> data) => {
        for (final key in const ['category', 'language', 'uploader', 'publishTime'])
          if (data[key] case String value when value.trim().isNotEmpty) key: value,
        if (data['pageCount'] case int pages when pages > 0) 'pageCount': pages,
        if (data['isExpunged'] case bool removed) 'isExpunged': removed,
        if (data['tags'] case List tags when tags.isNotEmpty) 'tags': tags.whereType<String>().toList(),
      };

  static Map<String, dynamic>? _snapshot(GalleryUrl address, Gallery? gallery) {
    if (gallery == null || gallery.galleryUrl.url != address.url || (!address.isEH && !ehRequest.ownsExCover(address, gallery.cover))) {
      return null;
    }
    final owner = address.isEH ? null : _currentOwner();
    if (!address.isEH && owner == null) {
      return null;
    }
    final data = _publicFields(gallery2GalleryHistoryModel(gallery).toJson());
    if (ReadLaterEntry._minute(data['publishTime']) == null) {
      data.remove('publishTime');
    }
    final names = <String, String>{};
    for (final tag in gallery.tags.values.expand((group) => group)) {
      final raw = tag.tagData;
      if (raw.tagName != null && raw.tagName!.isNotEmpty) {
        names['${raw.namespace}:${raw.key}'] = raw.tagName!;
      }
    }
    return {
      'galleryUrl': address.url,
      if (owner != null) 'owner': owner,
      if (_validCover(address, gallery.cover.url) case final cover?) 'coverUrl': cover,
      ...data,
      if (!gallery.ratingFromHistory && !gallery.hasRated && gallery.rating > 0 && gallery.rating <= 5) 'rating': gallery.rating,
      if (names.isNotEmpty) 'tagNames': names,
    };
  }

  static Map<String, dynamic>? _decode(String address, String? value, {required bool isEH}) {
    if (value == null) {
      return null;
    }
    try {
      final data = jsonDecode(value);
      if (data is Map<String, dynamic> && data['galleryUrl'] == address && isEH == (data['owner'] == null)) {
        return data;
      }
    } on FormatException {
      // Damaged metadata must not hide the book.
    }
    return null;
  }

  Future<bool> contains(String galleryUrl) async {
    final url = _requireAddress(galleryUrl);
    final db = _db;
    final table = db.localConfig;
    final query = db.selectOnly(table)
      ..addColumns([table.subConfigKey])
      ..where(table.configKey.equals(_configKey) & table.subConfigKey.equals(url.url));
    return await query.getSingleOrNull() != null;
  }

  /// Reads fresh entries, newest first, with the address breaking ties. Call on
  /// opening or resuming the list and after writes to see committed changes.
  /// Read failures propagate to the caller.
  Future<List<ReadLaterEntry>> listEntries() async {
    final db = _db;
    // Project four fields to avoid constructing two config objects per book.
    final query = db.customSelect(
      'SELECT b.sub_config_key AS addr, b.value AS title, b.utime AS stamp, c.value AS snapshot '
      'FROM local_config AS b LEFT OUTER JOIN local_config AS c ON '
      'c.config_key = ? AND c.sub_config_key = b.sub_config_key AND c.utime = b.utime '
      'WHERE b.config_key = ? ORDER BY CAST(b.utime AS INTEGER) DESC, b.sub_config_key ASC',
      variables: [Variable.withString(_coverKey), Variable.withString(_configKey)],
      readsFrom: {db.localConfig},
    );
    final entries = <ReadLaterEntry>[];
    final missing = <String, int>{};
    final rows = await query.get();
    for (var index = 0; index < rows.length; index++) {
      // SQLite and JSON decoding share the UI isolate. Let pending events run
      // between batches without paging or re-reading the ordered snapshot.
      if (index > 0 && index % _batchSize == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      final row = rows[index];
      final address = row.read<String>('addr');
      final gallery = GalleryUrl.tryParse(address);
      if (gallery != null && gallery.gid > 0 && gallery.url == address) {
        final details = _decode(address, row.readNullable<String>('snapshot'), isEH: gallery.isEH);
        final entry = ReadLaterEntry._(gallery, row.read<String>('title'), row.read<String>('stamp'), details);
        if (gallery.isEH && entry.coverUrl == null) {
          missing[address] = entries.length;
        }
        entries.add(entry);
      }
    }
    if (missing.isNotEmpty) {
      await _findLegacyCards(db, entries, missing);
    }
    return entries;
  }

  // Older history and archives have no account attribution. Borrow public
  // covers by exact address only, in batches, without migrating any rows.
  static Future<void> _findLegacyCards(AppDb db, List<ReadLaterEntry> entries, Map<String, int> missing) async {
    Set<int> missingIds() => {for (final index in missing.values) entries[index].galleryUrl.gid};

    void attach(String address, int gid, Object? image, {String? token, Map<String, dynamic>? history}) {
      final index = missing[address];
      if (index == null) {
        return;
      }
      final entry = entries[index];
      final gallery = entry.galleryUrl;
      if (gallery.gid != gid || (token != null && gallery.token != token)) {
        return;
      }
      final cover = _validCover(gallery, image);
      final fields = history == null ? <String, dynamic>{} : _publicFields(history);
      if (entry._details case final snapshot?) {
        fields.addAll(snapshot);
      }
      fields['coverUrl'] = cover;
      entries[index] = ReadLaterEntry._(gallery, entry.title, entry._savedAt, fields);
      if (cover != null) {
        missing.remove(address);
      }
    }

    for (final (batch, gids) in missingIds().slices(_batchSize).indexed) {
      if (batch > 0) {
        await Future<void>.delayed(Duration.zero);
      }
      try {
        final placeholders = List.filled(gids.length, '?').join(', ');
        final rows = await db.customSelect(
          'SELECT gid, jsonBody FROM gallery_history_v2 WHERE gid IN ($placeholders)',
          variables: [for (final gid in gids) Variable<int>(gid)],
          readsFrom: {db.galleryHistoryV2},
        ).get();
        for (final row in rows) {
          try {
            final data = jsonDecode(row.read<String>('jsonBody'));
            if (data is Map<String, dynamic> && data['galleryUrl'] is String) {
              attach(data['galleryUrl'], row.read<int>('gid'), data['coverUrl'], history: data);
            }
          } on FormatException {
            continue;
          }
        }
      } on Exception {
        // History is optional. The list may still have a matching archive.
      }
    }

    // History can resolve one token while a different address with the same
    // gid still needs an archive. Regroup only the unresolved addresses.
    for (final gids in missingIds().slices(_batchSize)) {
      try {
        final placeholders = List.filled(gids.length, '?').join(', ');
        final rows = await db.customSelect(
          'SELECT gid, token, gallery_url, cover_url FROM archive_downloaded_v2 WHERE gid IN ($placeholders)',
          variables: [for (final gid in gids) Variable<int>(gid)],
          readsFrom: {db.archiveDownloaded},
        ).get();
        for (final row in rows) {
          if (row.data case {'gallery_url': String address, 'gid': int gid, 'token': String token}) {
            attach(address, gid, row.data['cover_url'], token: token);
          }
        }
      } on Exception {
        // Archived covers are optional too.
      }
    }
  }

  /// A duplicate keeps its original title and position, but can supply a
  /// fresh snapshot. The return value describes insertion of the book.
  Future<bool> add({required String galleryUrl, required String title, Gallery? gallery}) async {
    final url = _requireAddress(galleryUrl);
    if (title.trim().isEmpty) {
      throw ArgumentError('Expected a nonblank gallery title.', 'title');
    }
    final snapshot = _snapshot(url, gallery);
    final db = _db;
    final table = db.localConfig;
    final (inserted, changed) = await db.transaction(() async {
      final book = await db.into(table).insertReturningOrNull(
            LocalConfigCompanion.insert(
              configKey: _configKey,
              subConfigKey: url.url,
              value: title,
              utime: DateTime.now().microsecondsSinceEpoch.toString(),
            ),
            onConflict: DoNothing(target: [table.configKey, table.subConfigKey]),
          );
      if (snapshot == null) {
        return (book != null, false);
      }
      final saved = book ?? await (db.select(table)..where((row) => row.configKey.equals(_configKey) & row.subConfigKey.equals(url.url))).getSingle();
      return (book != null, await _writeSnapshot(db, saved, url, snapshot, inserted: book != null));
    });
    if (inserted || changed) {
      notifyListeners();
    }
    return inserted;
  }

  /// The user may have removed and re-added this address while details loaded.
  Future<void> rememberGallery(ReadLaterEntry entry, Gallery gallery) async {
    final savedAt = entry._savedAt;
    if (savedAt == null || entry.galleryUrl.url != gallery.galleryUrl.url) {
      return;
    }
    final snapshot = _snapshot(entry.galleryUrl, gallery);
    if (snapshot == null) {
      return;
    }
    final db = _db;
    final changed = await db.transaction(() async {
      final book = await (db.select(db.localConfig)
            ..where((row) => row.configKey.equals(_configKey) & row.subConfigKey.equals(entry.galleryUrl.url) & row.utime.equals(savedAt)))
          .getSingleOrNull();
      return book != null && await _writeSnapshot(db, book, entry.galleryUrl, snapshot, coverAtOpen: entry.coverUrl);
    });
    if (changed) {
      notifyListeners();
    }
  }

  static Future<bool> _writeSnapshot(AppDb db, LocalConfigData book, GalleryUrl address, Map<String, dynamic> snapshot,
      {bool inserted = false, String? coverAtOpen}) async {
    // A different request may have replaced the cover since the row opened.
    // Merge only from the current insertion, inside the book's transaction.
    final current = inserted
        ? null
        : await (db.select(db.localConfig)
              ..where((row) => row.configKey.equals(_coverKey) & row.subConfigKey.equals(address.url) & row.utime.equals(book.utime)))
            .getSingleOrNull();
    if (!address.isEH && snapshot['owner'] != _currentOwner()) {
      return false;
    }
    final previous = _decode(address.url, current?.value, isEH: address.isEH);
    if (previous != null && previous['owner'] == snapshot['owner']) {
      final currentCover = _validCover(address, previous['coverUrl']);
      // A late response that still shows the opening image cannot undo a
      // newer replacement. The only fallback is the database value above.
      if (currentCover != null && snapshot['coverUrl'] == coverAtOpen) {
        snapshot.remove('coverUrl');
      }
      snapshot = {
        ..._publicFields(previous),
        if (currentCover != null) 'coverUrl': currentCover,
        if (previous['rating'] case num rating when rating > 0 && rating <= 5) 'rating': rating,
        ...snapshot,
      };
      // Only retain translations of tags that are still on the card.
      if (previous['tagNames'] case final Map labels) {
        final names = snapshot['tagNames'] as Map<String, String>? ?? {};
        for (final tag in snapshot['tags'] as List<String>? ?? const <String>[]) {
          if (labels[tag] case String label when label.isNotEmpty) {
            names.putIfAbsent(tag, () => label);
          }
        }
        if (names.isNotEmpty) {
          snapshot['tagNames'] = names;
        }
      }
    }
    if (const DeepCollectionEquality().equals(previous, snapshot)) {
      return false;
    }
    await db.into(db.localConfig).insertOnConflictUpdate(book.copyWith(configKey: _coverKey, value: jsonEncode(snapshot)));
    return true;
  }

  /// Returns false when the book was already absent.
  Future<bool> remove(String galleryUrl) async {
    final url = _requireAddress(galleryUrl);
    final db = _db;
    final table = db.localConfig;
    final deleted = await db.transaction(() async {
      final count = await (db.delete(table)..where((row) => row.configKey.equals(_configKey) & row.subConfigKey.equals(url.url))).go();
      await (db.delete(table)..where((row) => row.configKey.equals(_coverKey) & row.subConfigKey.equals(url.url))).go();
      return count;
    });
    if (deleted != 0) {
      notifyListeners();
    }
    return deleted != 0;
  }

  static GalleryUrl _requireAddress(String address) {
    final url = GalleryUrl.tryParseAddress(address);
    if (url == null) {
      throw ArgumentError('Expected a complete HTTPS gallery address.', 'galleryUrl');
    }
    return url;
  }
}
