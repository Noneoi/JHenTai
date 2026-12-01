import 'package:collection/collection.dart';

import '../database.dart';

class TagCountDao {
  static const int _batchSize = 200;
  static const int _readBatchSize = 8000;

  static Future<void> replaceTagCount(List<TagCountData> tagCountData) {
    return appDb.transaction(() async {
      await deleteAllTagCount();

      for (int i = 0; i < tagCountData.length; i += _batchSize) {
        await appDb.batch((batch) {
          batch.insertAll(appDb.tagCount, tagCountData.skip(i).take(_batchSize).toList());
        });

        await Future.delayed(const Duration(milliseconds: 10));
      }
    });
  }

  static Future<List<TagCountData>> batchSelectTagCount(List<String> namespaceWithKeys) async {
    // Keep broad matches under SQLite's bind parameter limit. Common searches
    // still batch all their counts into one indexed query.
    if (namespaceWithKeys.length <= _readBatchSize) {
      return _selectCounts(namespaceWithKeys);
    }
    final counts = <TagCountData>[];
    for (final keys in namespaceWithKeys.slices(_readBatchSize)) {
      counts.addAll(await _selectCounts(keys));
    }
    return counts;
  }

  static Future<List<TagCountData>> _selectCounts(List<String> keys) =>
      (appDb.select(appDb.tagCount)..where((table) => table.namespaceWithKey.isIn(keys))).get();

  static Future<int> insertTagCount(TagCountData tagCountData) {
    return appDb.into(appDb.tagCount).insert(tagCountData);
  }

  static Future<int> deleteAllTagCount() {
    return appDb.delete(appDb.tagCount).go();
  }
}
