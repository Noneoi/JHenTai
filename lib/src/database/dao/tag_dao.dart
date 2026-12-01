import 'package:drift/drift.dart';
import 'package:jhentai/src/database/database.dart';

typedef TagLibraryPage = ({List<TagData> tags, String? nextKey});

class TagDao {
  /// Check the installed table and this tag in the same SQLite snapshot.
  /// An empty/replaced library must never make every site tag look untranslated.
  static Selectable<bool> missingTranslation(String namespace, String key) => appDb.customSelect(
        '''
        SELECT EXISTS (SELECT 1 FROM tag WHERE namespace > '' AND namespace <> 'rows')
           AND NOT EXISTS (SELECT 1 FROM tag WHERE namespace = ? AND _key = ? COLLATE NOCASE AND trim(tagName) <> '') AS missing
        ''',
        variables: [Variable.withString(namespace), Variable.withString(key)],
        readsFrom: {appDb.tag},
      ).map((row) => row.read<bool>('missing'));

  static Future<List<String>> browseNamespaces() async {
    final table = appDb.tag;
    final query = appDb.selectOnly(table, distinct: true)
      ..addColumns([table.namespace])
      ..where(table.namespace.isNotIn(['', 'rows']))
      ..orderBy([OrderingTerm.asc(table.namespace)]);
    return query.map((row) => row.read(table.namespace)!).get();
  }

  /// Both the ordering and the cursor use the existing (namespace, _key) index.
  static Future<TagLibraryPage> browsePage({
    required String namespace,
    required String text,
    required int pageSize,
    String? afterKey,
  }) async {
    if (pageSize < 1) {
      throw RangeError.range(pageSize, 1, null, 'pageSize');
    }
    if (namespace.isEmpty || namespace == 'rows') {
      return (tags: const <TagData>[], nextKey: null);
    }
    final table = appDb.tag;
    final filter = text.trim();
    final needle = Variable.withString(filter).lower();
    Expression<bool> contains(Expression<String> column) =>
        FunctionCallExpression<int>('instr', [column.lower(), needle]).isBiggerThanValue(0);

    final query = appDb.selectOnly(table)
      ..addColumns([table.namespace, table.key, table.translatedNamespace, table.tagName])
      ..where(
        table.namespace.equals(namespace) &
            (afterKey == null ? const Constant(true) : table.key.isBiggerThanValue(afterKey)) &
            (filter.isEmpty ? const Constant(true) : contains(table.key) | contains(table.tagName)),
      )
      ..orderBy([OrderingTerm.asc(table.key)])
      ..limit(pageSize + 1);
    final tags = await query.map((row) => TagData(
          namespace: row.read(table.namespace)!,
          key: row.read(table.key)!,
          translatedNamespace: row.read(table.translatedNamespace),
          tagName: row.read(table.tagName),
        )).get();
    if (tags.length <= pageSize) {
      return (tags: tags, nextKey: null);
    }
    return (tags: tags.take(pageSize).toList(), nextKey: tags[pageSize - 1].key);
  }

  static Future<List<TagData>> selectTagByNamespaceAndKey(String namespace, String key) async {
    return (appDb.select(appDb.tag)..where((tag) => tag.namespace.equals(namespace) & tag.key.equals(key))).get();
  }

  static Future<List<TagData>> selectTagsByNamespaceAndKeys(String namespace, List<String> keys) {
    return (appDb.select(appDb.tag)..where((tag) => tag.namespace.equals(namespace) & tag.key.isIn(keys))).get();
  }

  static Future<List<TagData>> selectTagsByKey(String key) {
    return (appDb.select(appDb.tag)..where((tag) => tag.key.equals(key))).get();
  }

  static Future<List<TagData>> selectAllTags() {
    return (appDb.select(appDb.tag)).get();
  }

  static Future<List<TagData>> searchFullTags(String namespacePattern, String keyPattern) {
    return (appDb.select(appDb.tag)
          ..where((tag) =>
              (tag.namespace.equals(namespacePattern.toLowerCase()) | tag.translatedNamespace.equals(namespacePattern)) &
              (tag.key.like(keyPattern.toLowerCase()) | tag.tagName.like(keyPattern))))
        .get();
  }

  static Future<List<TagData>> searchFullTagsIncludeIntro(String namespacePattern, String keyPattern) {
    return (appDb.select(appDb.tag)
          ..where((tag) =>
              (tag.namespace.equals(namespacePattern.toLowerCase()) | tag.translatedNamespace.equals(namespacePattern)) &
              (tag.key.like(keyPattern.toLowerCase()) | tag.tagName.like(keyPattern) | tag.intro.like(keyPattern.toLowerCase()))))
        .get();
  }

  static Future<List<TagData>> searchTags(String pattern) {
    return (appDb.select(appDb.tag)..where((tag) => tag.key.like(pattern) | tag.tagName.like(pattern))).get();
  }

  static Future<List<TagData>> searchTagsIncludeIntro(String pattern) {
    return (appDb.select(appDb.tag)..where((tag) => tag.key.like(pattern) | tag.tagName.like(pattern) | tag.intro.like(pattern))).get();
  }

  static Future<int> insertTag(TagData tag) {
    return appDb.into(appDb.tag).insert(tag);
  }

  static Future<int> deleteAllTags() {
    return appDb.delete(appDb.tag).go();
  }
}
