import 'package:drift/drift.dart';
import 'package:jhentai/src/database/database.dart';

class ArchiveGroupDao {
  static Future<List<ArchiveGroupData>> selectArchiveGroups() {
    return (appDb.select(appDb.archiveGroup)..orderBy([(archive) => OrderingTerm(expression: archive.sortOrder)])).get();
  }

  static Future<int> insertArchiveGroup(ArchiveGroupData archiveGroupData) {
    return appDb.into(appDb.archiveGroup).insert(archiveGroupData, mode: InsertMode.insertOrIgnore);
  }

  static Future<void> changeGroup(String? from, String? to, {required bool destinationExists}) async {
    final groups = appDb.archiveGroup;
    if (from != null) {
      // A task outside the caller's snapshot must not lose its group.
      final remaining = appDb.select(appDb.archiveDownloaded)
        ..where((row) => row.groupName.equals(from))
        ..limit(1);
      if (await remaining.getSingleOrNull() != null) {
        throw StateError('Archive group is not empty');
      }
      final changed = to == null || destinationExists
          ? await (appDb.delete(groups)..where((row) => row.groupName.equals(from))).go()
          : await (appDb.update(groups)..where((row) => row.groupName.equals(from))).write(ArchiveGroupCompanion(groupName: Value(to)));
      if (changed != 1) {
        throw StateError('Missing archive group');
      }
    } else if (!destinationExists && to != null) {
      final last = await (appDb.select(groups)
            ..orderBy([(row) => OrderingTerm.desc(row.sortOrder)])
            ..limit(1))
          .getSingleOrNull();
      await insertArchiveGroup(ArchiveGroupData(groupName: to, sortOrder: (last?.sortOrder ?? -1) + 1));
    }

    if (to != null && await (appDb.select(groups)..where((row) => row.groupName.equals(to))).getSingleOrNull() == null) {
      throw StateError('Missing destination archive group');
    }
  }

  static Future<void> updateArchiveGroupOrder(List<String> order) async {
    await appDb.batch((batch) {
      for (final (index, name) in order.indexed) {
        final change = ArchiveGroupCompanion(sortOrder: Value(index));
        batch.update(appDb.archiveGroup, change, where: (row) => row.groupName.equals(name));
      }
    });
    final stored = await selectArchiveGroups();
    if (stored.length != order.length || stored.indexed.any((e) => e.$2.sortOrder != e.$1 || e.$2.groupName != order[e.$1])) {
      throw StateError('Incomplete archive group order');
    }
  }
}
