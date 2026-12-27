import 'package:collection/collection.dart';
import 'package:drift/drift.dart';

import '../database.dart';

class ArchiveDao {
  // Only needed while the next automatic step could be an unlock POST.
  // No password, cookie or link goes into this local, non-exported row.
  static const _ownerKey = 'archiveUnlockOwner';

  static String _receipt(ArchiveDownloadedData row, String account) => '$account/${row.isOriginal}/${row.insertTime}';

  static Future<bool> ownsUnlock(AppDb db, ArchiveDownloadedData row, String? account) async {
    if (account == null) {
      return false;
    }
    final saved = await (db.select(db.localConfig)
          ..where((r) => r.configKey.equals(_ownerKey) & r.subConfigKey.equals(row.gid.toString())))
        .getSingleOrNull();
    return saved?.value == _receipt(row, account);
  }

  static Future<void> clearUnlock(AppDb db, int gid) =>
      (db.delete(db.localConfig)..where((r) => r.configKey.equals(_ownerKey) & r.subConfigKey.equals(gid.toString()))).go();

  // Called under the same writer transaction as the transfer status.
  static Future<void> bindUnlock(AppDb db, ArchiveDownloadedData row, String? account) async {
    if (account == null) {
      return clearUnlock(db, row.gid);
    }
    await db.into(db.localConfig).insertOnConflictUpdate(LocalConfigData(
      configKey: _ownerKey,
      subConfigKey: row.gid.toString(),
      value: _receipt(row, account),
      utime: DateTime.now().toString(),
    ));
    if (!await ownsUnlock(db, row, account)) {
      throw StateError('Archive authorization was not recorded');
    }
  }

  static Future<List<ArchiveDownloadedData>> selectArchives() {
    return (appDb.select(appDb.archiveDownloaded)..orderBy([(archive) => OrderingTerm(expression: archive.sortOrder)])).get();
  }

  static Future<Map<int, ArchiveDownloadedData>> selectArchivesByGid(Iterable<int> gids, {AppDb? database}) async {
    final db = database ?? appDb;
    final archives = <int, ArchiveDownloadedData>{};
    for (final chunk in gids.slices(500)) {
      final rows = await (db.select(db.archiveDownloaded)..where((archive) => archive.gid.isIn(chunk))).get();
      archives.addEntries(rows.map((row) => MapEntry(row.gid, row)));
    }
    return archives;
  }

  static Future<int> insertArchive(ArchiveDownloadedCompanion archive) {
    return appDb.into(appDb.archiveDownloaded).insert(archive);
  }

  static Future<bool> insertArchiveIfAbsent(ArchiveDownloadedData archive) async {
    final table = appDb.archiveDownloaded;
    return await appDb.into(table).insertReturningOrNull(archive, onConflict: DoNothing(target: [table.gid])) != null;
  }

  // Archive tasks predate queue IDs. Match the immutable fields, including
  // the directory recorded for this particular download.
  static Expression<bool> matchesTask($ArchiveDownloadedTable row, ArchiveDownloadedData task) =>
      row.gid.equals(task.gid) &
      row.token.equals(task.token) &
      row.title.equals(task.title) &
      row.galleryUrl.equals(task.galleryUrl) &
      row.insertTime.equals(task.insertTime) &
      row.isOriginal.equals(task.isOriginal) &
      row.pageCount.equals(task.pageCount) &
      row.sanitizedTitle.equalsNullable(task.sanitizedTitle);

  static Future<int> updateArchive(ArchiveDownloadedCompanion archive, {ArchiveDownloadedData? task}) {
    // A worker in another window can still hold the URLs of a retired source.
    return (appDb.update(appDb.archiveDownloaded)
          ..where((row) => task == null ? row.gid.equals(archive.gid.value) : matchesTask(row, task) & row.parseSource.equals(task.parseSource)))
        .write(archive);
  }

  // A source change, resume, re-unlock and completion must refer to the same transfer.
  // Checking the URLs also detects a peer switching away and back again.
  static Future<int> updateTransferIfCurrent(AppDb db, ArchiveDownloadedData before, ArchiveDownloadedCompanion change) {
    return (db.update(db.archiveDownloaded)
          ..where((row) =>
              matchesTask(row, before) &
              row.archiveStatusCode.equals(before.archiveStatusCode) &
              row.parseSource.equals(before.parseSource) &
              row.downloadPageUrl.equalsNullable(before.downloadPageUrl) &
              row.downloadUrl.equalsNullable(before.downloadUrl)))
        .write(change);
  }

  static Future<int> updateArchiveTags(int gid, String tags) {
    return (appDb.update(appDb.archiveDownloaded)..where((a) => a.gid.equals(gid))).write(
      ArchiveDownloadedCompanion(
        tags: Value(tags),
        tagRefreshTime: Value(DateTime.now().toString()),
      ),
    );
  }

  static Future<void> moveArchives(Iterable<int> gids, String group, {String? from}) async {
    final change = ArchiveDownloadedCompanion(groupName: Value(group));
    for (final chunk in gids.slices(500)) {
      final query = appDb.update(appDb.archiveDownloaded)..where((row) => row.gid.isIn(chunk));
      if (from != null) {
        query.where((row) => row.groupName.equals(from));
      }
      if (await query.write(change) != chunk.length) {
        throw StateError('Incomplete archive group move');
      }
    }
  }

  static Future<void> updateArchiveOrder(Map<int, int> order) {
    return appDb.batch((batch) {
      for (final entry in order.entries) {
        final change = ArchiveDownloadedCompanion(sortOrder: Value(entry.value));
        batch.update(appDb.archiveDownloaded, change, where: (row) => row.gid.equals(entry.key));
      }
    });
  }

  static Future<int> deleteArchive(int gid) async {
    await clearUnlock(appDb, gid);
    return (appDb.delete(appDb.archiveDownloaded)..where((archive) => archive.gid.equals(gid))).go();
  }

  static Future<int> updateArchiveStatus(int oldStatusIndex, int newStatusCode) {
    return (appDb.update(appDb.archiveDownloaded)..where((a) => a.archiveStatusCode.equals(oldStatusIndex)))
        .write(ArchiveDownloadedCompanion(archiveStatusCode: Value(newStatusCode)));
  }

  static Future<List<ArchiveDownloadedOldData>> selectOldArchives() {
    return (appDb.select(appDb.archiveDownloadedOld)..orderBy([(archive) => OrderingTerm(expression: archive.sortOrder)])).get();
  }

  static Future<int> updateOldArchive(ArchiveDownloadedOldCompanion archive) {
    return (appDb.update(appDb.archiveDownloadedOld)..where((a) => a.gid.equals(archive.gid.value))).write(archive);
  }
}
