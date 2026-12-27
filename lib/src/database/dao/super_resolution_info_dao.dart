import 'package:drift/drift.dart';
import 'package:jhentai/src/database/database.dart';

class SuperResolutionInfoDao {
  static Future<List<SuperResolutionInfoData>> selectAllSuperResolutionInfo() {
    return (appDb.select(appDb.superResolutionInfo)).get();
  }

  static Future<int> insertSuperResolutionInfo(SuperResolutionInfoData entry) {
    return appDb.into(appDb.superResolutionInfo).insert(entry);
  }

  // The last SQLite row id may be unchanged if a trigger skipped the insert.
  static Future<bool> insertResult(AppDb db, SuperResolutionInfoData entry) async =>
      await db.into(db.superResolutionInfo).insertReturningOrNull(entry) == entry;

  static Expression<bool> _matches($SuperResolutionInfoTable row, SuperResolutionInfoData expected) =>
      row.gid.equals(expected.gid) & row.type.equals(expected.type) & row.status.equals(expected.status) & row.imageStatuses.equals(expected.imageStatuses);

  static Future<bool> updateResult(AppDb db, SuperResolutionInfoData expected, SuperResolutionInfoData next) async {
    return await (db.update(db.superResolutionInfo)..where((row) => _matches(row, expected))).write(next) == 1;
  }

  static Future<SuperResolutionInfoData?> result(AppDb db, int gid, int type) =>
      (db.select(db.superResolutionInfo)..where((row) => row.gid.equals(gid) & row.type.equals(type))).getSingleOrNull();

  static Future<int> deleteSuperResolutionInfo(int gid, int type) {
    return (appDb.delete(appDb.superResolutionInfo)..where((tbl) => tbl.gid.equals(gid) & tbl.type.equals(type))).go();
  }

  static Future<void> deleteResult(AppDb db, SuperResolutionInfoData expected) async {
    final table = db.superResolutionInfo;
    final removed = await (db.delete(table)..where((row) => _matches(row, expected))).go();
    if (removed != 1 || await result(db, expected.gid, expected.type) != null) {
      throw StateError('Super-resolution result changed');
    }
  }

  // Startup may have read an obsolete row while another window was restoring
  // a download. Orphan cleanup never authorizes touching files.
  static Future<int> deleteOrphan(SuperResolutionInfoData entry, {required bool archive}) {
    final db = appDb;
    final source = archive
        ? (db.select(db.archiveDownloaded)..where((row) => row.gid.equals(entry.gid)))
        : (db.select(db.galleryDownloaded)..where((row) => row.gid.equals(entry.gid)));
    return (db.delete(db.superResolutionInfo)..where((row) => _matches(row, entry) & notExistsQuery(source))).go();
  }

  static Future<List<OldSuperResolutionInfoData>> selectAllOldSuperResolutionInfo() {
    return (appDb.select(appDb.oldSuperResolutionInfo)).get();
  }
}
