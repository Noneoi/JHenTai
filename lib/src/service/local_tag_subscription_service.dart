import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../database/database.dart';
import '../enum/eh_namespace.dart';
import '../model/search_config.dart';

final localTagSubscriptionService = LocalTagSubscriptionService();

enum LocalTagSearchIssue { emptySelection, invalidTag, tooManyTags, queryTooLong }

typedef LocalTagSearchResult = ({SearchConfig? config, LocalTagSearchIssue? issue});

class LocalTagSubscriptionService extends ChangeNotifier {
  LocalTagSubscriptionService([this._database]);

  // The site limits positive title/tag terms and the unencoded search string.
  static const maxSearchTags = 5;
  static const maxSearchLength = 200;

  static const _configKey = 'localTagSubscription';
  static final _namespacePattern = RegExp(r'^[a-z][a-z0-9]*$');
  static final _keyPattern = RegExp(r'^[a-zA-Z0-9 .-]+$');

  final AppDb? _database;
  AppDb get _db => _database ?? appDb;

  Future<bool> contains(TagData tag) async {
    final identity = _identity(_requireTag(tag));
    final db = _db;
    final table = db.localConfig;
    final query = db.selectOnly(table)
      ..addColumns([table.subConfigKey])
      ..where(table.configKey.equals(_configKey) & table.subConfigKey.equals(identity));
    return await query.getSingleOrNull() != null;
  }

  /// Read a fresh snapshot, newest first. Translation fields are display data.
  Future<List<TagData>> listTags() async {
    final db = _db;
    final rows = await (db.select(db.localConfig)
          ..where((row) => row.configKey.equals(_configKey))
          ..orderBy([(row) => OrderingTerm.desc(row.utime.cast<int>()), (row) => OrderingTerm.asc(row.subConfigKey)]))
        .get();
    return [
      for (final row in rows)
        if (_readTag(row) case final tag?) tag,
    ];
  }

  /// Keep the first saved translation and position when that tag already exists.
  Future<bool> add(TagData tag) async {
    final saved = _requireTag(tag);
    final db = _db;
    final table = db.localConfig;
    final inserted = await db.into(table).insertReturningOrNull(
          LocalConfigCompanion.insert(
            configKey: _configKey,
            subConfigKey: _identity(saved),
            value: jsonEncode(saved),
            utime: DateTime.now().microsecondsSinceEpoch.toString(),
          ),
          onConflict: DoNothing(target: [table.configKey, table.subConfigKey]),
        );
    if (inserted != null) {
      notifyListeners();
    }
    return inserted != null;
  }

  Future<bool> remove(TagData tag) async {
    final identity = _identity(_requireTag(tag));
    final db = _db;
    final deleted = await (db.delete(db.localConfig)..where((row) => row.configKey.equals(_configKey) & row.subConfigKey.equals(identity))).go();
    if (deleted != 0) {
      notifyListeners();
    }
    return deleted != 0;
  }

  /// Reuse the regular gallery query. Reject an unrepresentable selection as a whole.
  LocalTagSearchResult buildSearch(Iterable<TagData> selected) {
    final tags = <String, TagData>{};
    for (final selectedTag in selected) {
      final tag = _canonicalTag(selectedTag);
      if (tag == null) {
        return (config: null, issue: LocalTagSearchIssue.invalidTag);
      }
      tags.putIfAbsent(_identity(tag), () => tag);
    }
    if (tags.isEmpty) {
      return (config: null, issue: LocalTagSearchIssue.emptySelection);
    }
    if (tags.length > maxSearchTags) {
      return (config: null, issue: LocalTagSearchIssue.tooManyTags);
    }

    final query = SearchConfig(tags: tags.values.toList());
    if (query.computeFullKeywords().length > maxSearchLength) {
      return (config: null, issue: LocalTagSearchIssue.queryTooLong);
    }
    return (config: query, issue: null);
  }

  static String _identity(TagData tag) => '${tag.namespace}:${tag.key}';

  static TagData? _canonicalTag(TagData tag) {
    final rawNamespace = tag.namespace.trim().toLowerCase();
    final namespace = EHNamespace.findNameSpaceFromDescOrAbbr(rawNamespace)?.desc ?? rawNamespace;
    final key = tag.key.trim();
    // Quoted search terms preserve spaces. A quote or operator is outside
    // the site's tag alphabet and has no documented literal escape.
    if (!_namespacePattern.hasMatch(namespace) || !_keyPattern.hasMatch(key)) {
      return null;
    }
    return TagData(namespace: namespace, key: key, translatedNamespace: tag.translatedNamespace, tagName: tag.tagName);
  }

  static TagData _requireTag(TagData tag) {
    final canonical = _canonicalTag(tag);
    if (canonical == null) {
      throw ArgumentError('Expected a namespaced site tag.', 'tag');
    }
    return canonical;
  }

  static TagData? _readTag(LocalConfigData row) {
    TagData? tag;
    try {
      final data = jsonDecode(row.value);
      if (data is Map<String, dynamic>) {
        tag = _canonicalTag(TagData.fromJson(data));
      }
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
    return tag != null && _identity(tag) == row.subConfigKey ? tag : null;
  }
}
