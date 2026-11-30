import 'package:drift/drift.dart';

import '../database/database.dart';
import '../model/gallery_url.dart';

const readLaterService = ReadLaterService();

class ReadLaterEntry {
  const ReadLaterEntry({required this.galleryUrl, required this.title});

  final GalleryUrl galleryUrl;
  final String title;
}

/// Stores one local SQLite row per canonical gallery address.
class ReadLaterService {
  const ReadLaterService([this._database]);

  // The cloud config service exports and imports its own keys via ConfigEnum.
  static const _configKey = 'readLater';
  final AppDb? _database;

  AppDb get _db => _database ?? appDb;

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
    final rows = await (db.select(db.localConfig)
          ..where((row) => row.configKey.equals(_configKey))
          ..orderBy([(row) => OrderingTerm.desc(row.utime.cast<int>()), (row) => OrderingTerm.asc(row.subConfigKey)]))
        .get();
    // A stored key must already be a complete, canonical address.
    return [
      for (final row in rows)
        if (GalleryUrl.tryParse(row.subConfigKey) case final url? when url.gid > 0 && url.url == row.subConfigKey)
          ReadLaterEntry(galleryUrl: url, title: row.value),
    ];
  }

  /// Saves the displayed title as-is and returns true when a row was inserted.
  /// A duplicate returns false and keeps its original title and position.
  /// Invalid input throws [ArgumentError]. Database write failures propagate.
  Future<bool> add({required String galleryUrl, required String title}) async {
    final url = _requireAddress(galleryUrl);
    if (title.trim().isEmpty) {
      throw ArgumentError('Expected a nonblank gallery title.', 'title');
    }
    final db = _db;
    final table = db.localConfig;
    final inserted = await db.into(table).insertReturningOrNull(
          LocalConfigCompanion.insert(
            configKey: _configKey,
            subConfigKey: url.url,
            value: title,
            utime: DateTime.now().microsecondsSinceEpoch.toString(),
          ),
          onConflict: DoNothing(target: [table.configKey, table.subConfigKey]),
        );
    return inserted != null;
  }

  /// Returns true when a row was removed, and false when it was already absent.
  /// Invalid input throws [ArgumentError]. Database write failures propagate.
  Future<bool> remove(String galleryUrl) async {
    final url = _requireAddress(galleryUrl);
    final db = _db;
    final deleted = await (db.delete(db.localConfig)..where((row) => row.configKey.equals(_configKey) & row.subConfigKey.equals(url.url))).go();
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
