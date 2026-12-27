import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:jhentai/src/database/database.dart';

class GalleryHistoryDao {
  static Future<int> selectTotalCount() {
    return appDb.galleryHistoryV2.count().getSingle();
  }

  static Future<List<GalleryHistoryV2Data>> selectAll() {
    return (appDb.select(appDb.galleryHistoryV2)
          ..orderBy([
            (tbl) => OrderingTerm(expression: tbl.lastReadTime, mode: OrderingMode.asc),
            (tbl) => OrderingTerm(expression: tbl.gid, mode: OrderingMode.asc),
          ]))
        .get();
  }

  static Future<List<GalleryHistoryV2Data>> selectByPageIndex(int pageIndex, int pageSize) {
    return (appDb.select(appDb.galleryHistoryV2)
          ..orderBy([
            (tbl) => OrderingTerm(expression: tbl.lastReadTime, mode: OrderingMode.desc),
            (tbl) => OrderingTerm(expression: tbl.gid, mode: OrderingMode.desc),
          ])
          ..limit(pageSize, offset: pageIndex * pageSize))
        .get();
  }

  static Future<int> replaceHistory(GalleryHistoryV2Data history) {
    return appDb.into(appDb.galleryHistoryV2).insertOnConflictUpdate(history);
  }

  static Future<void> importHistory(List<GalleryHistoryV2Data> histories) {
    return appDb.transaction(() async {
      // The native executor runs on the UI isolate. Yield only between batches.
      for (final (index, rows) in histories.slices(2000).indexed) {
        if (index > 0) {
          await Future<void>.delayed(Duration.zero);
        }
        await batchReplaceHistory(rows);
      }

      // A trigger can ignore a write or change an earlier batch without raising
      // an error. Check the final value of each gid while rollback is possible.
      final expected = {for (final row in histories) row.gid: row};
      for (final (index, gids) in expected.keys.slices(500).indexed) {
        if (index > 0) {
          await Future<void>.delayed(Duration.zero);
        }
        final saved = await (appDb.select(appDb.galleryHistoryV2)..where((row) => row.gid.isIn(gids))).get();
        if (saved.length != gids.length || saved.any((row) => row != expected[row.gid])) {
          throw StateError('Gallery history import did not persist the expected rows');
        }
      }
    });
  }

  static Future<void> batchReplaceHistory(List<GalleryHistoryV2Data> histories) async {
    if (histories.isEmpty) {
      return;
    }

    return appDb.batch((batch) {
      return batch.insertAllOnConflictUpdate(appDb.galleryHistoryV2, histories);
    });
  }

  static Future<int> deleteHistory(int gid) => _delete(gid);

  static Future<int> deleteAllHistory() => _delete(null);

  // Clearing history during a partial upgrade must remove the pending source
  // as well. Otherwise a later launch can import an explicitly deleted row.
  static Future<int> _delete(int? gid) {
    final db = appDb;
    return db.transaction(() async {
      final old = db.delete(db.galleryHistory);
      final current = db.delete(db.galleryHistoryV2);
      if (gid != null) {
        old.where((row) => row.gid.equals(gid));
        current.where((row) => row.gid.equals(gid));
      }
      final removed = await old.go() + await current.go();
      final where = gid == null ? '' : 'WHERE gid = ?1';
      final remaining = await db.customSelect(
        'SELECT 1 FROM gallery_history $where UNION ALL SELECT 1 FROM gallery_history_v2 $where LIMIT 1',
        variables: [if (gid != null) Variable(gid)],
      ).getSingleOrNull();
      if (remaining != null) {
        throw StateError('Gallery history deletion did not persist');
      }
      return removed;
    });
  }

  static Future<int> selectTotalCountOld() {
    return appDb.galleryHistory.count().getSingle();
  }

  // Keep only overlapping keys. A deletion while earlier pages are being
  // converted must not turn a previously migrated row into a new insert.
  static Future<Set<int>> selectOldGidsAlreadyMigrated() async {
    final old = appDb.galleryHistory;
    final current = appDb.galleryHistoryV2;
    final live = appDb.selectOnly(current)
      ..addColumns([current.gid])
      ..where(current.gid.equalsExp(old.gid));
    final query = appDb.selectOnly(old)
      ..addColumns([old.gid])
      ..where(existsQuery(live));
    return (await query.map((row) => row.read(old.gid)!).get()).toSet();
  }

  static Future<List<GalleryHistoryData>> selectOldPage(int? after, int limit) {
    final query = appDb.select(appDb.galleryHistory);
    if (after != null) {
      query.where((row) => row.gid.isBiggerThanValue(after));
    }
    return (query
          ..orderBy([(row) => OrderingTerm.asc(row.gid)])
          ..limit(limit))
        .get();
  }

  static Future<Map<int, GalleryHistoryV2Data>> selectMigrationTargets(Iterable<int> gids) async {
    final rows = await (appDb.select(appDb.galleryHistoryV2)..where((row) => row.gid.isIn(gids))).get();
    return {for (final row in rows) row.gid: row};
  }

  static Future<void> migrateOldPage(
    List<GalleryHistoryData> page,
    Map<int, GalleryHistoryV2Data> converted,
    Map<int, GalleryHistoryV2Data> current,
    Set<int> existing,
  ) {
    final sources = {
      for (final row in page)
        if (converted.containsKey(row.gid)) row.gid: row
    };
    return appDb.transaction(() async {
      // A live record wins. A competing insert must fail the transaction, never overwrite it.
      final old = appDb.galleryHistory;
      // A user can delete either this page or the whole library while the
      // converter is running. Only the surviving originals may be imported.
      final present = await (appDb.select(old)..where((row) => row.gid.isIn(sources.keys))).get();
      final pending = {for (final row in present) row.gid};
      sources.removeWhere((gid, _) => !pending.contains(gid));
      if (sources.isEmpty) {
        return;
      }
      final missing = converted.values.where((row) => pending.contains(row.gid) && !existing.contains(row.gid) && !current.containsKey(row.gid)).toList();
      final retained = current.isEmpty ? current : await selectMigrationTargets(current.keys);
      final expected = {for (final row in missing) row.gid: row, for (final gid in retained.keys) gid: current[gid]!};
      await appDb.batch((batch) => batch.insertAll(appDb.galleryHistoryV2, missing));

      final removed = await (appDb.delete(old)..where((row) => row.gid.isIn(sources.keys))).goAndReturn();
      final remaining = await (appDb.select(old)
            ..where((row) => row.gid.isIn(sources.keys))
            ..limit(1))
          .getSingleOrNull();
      if (removed.length != sources.length || removed.any((row) => row != sources[row.gid]) || remaining != null) {
        throw StateError('Legacy gallery history changed during migration');
      }
      final saved = await selectMigrationTargets(sources.keys);
      for (final gid in sources.keys) {
        if (saved[gid] != expected[gid]) {
          throw StateError('Gallery history was not preserved during migration');
        }
      }
    });
  }
}
