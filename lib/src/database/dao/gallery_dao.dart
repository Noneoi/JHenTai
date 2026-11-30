import 'package:collection/collection.dart';
import 'package:drift/drift.dart';

import '../database.dart';

typedef GalleryQueueEntry = ({GalleryDownloadedData gallery, String taskId, int revision, int attempt, bool everDownloaded});
typedef GalleryDownloadRun = ({String taskId, int attempt});

class GalleryDao {
  static Future<List<GalleryQueueEntry>> selectQueueEntries(AppDb db, {List<int>? gids}) async {
    final where = gids == null ? '' : 'WHERE g.gid IN (${List.filled(gids.length, '?').join(', ')})';
    final rows = await db.customSelect('''
      SELECT g.*, q.task_id, q.scope_revision, q.download_attempt, q.ever_downloaded
      FROM gallery_downloaded_v2 AS g JOIN gallery_queue_identity AS q USING (gid)
      $where
    ''', variables: [if (gids != null) for (final gid in gids) Variable<int>(gid)]).get();
    return [
      for (final row in rows)
        (
          gallery: db.galleryDownloaded.map(row.data),
          taskId: row.read<String>('task_id'),
          revision: row.read<int>('scope_revision'),
          attempt: row.read<int>('download_attempt'),
          everDownloaded: row.read<int>('ever_downloaded') != 0,
        )
    ];
  }

  static Future<List<GalleryDownloadedData>> selectGalleries() {
    return appDb.select(appDb.galleryDownloaded).get();
  }

  static Future<GalleryDownloadedData?> selectGallery(int gid, {String? taskId}) async {
    if (taskId != null) {
      final entries = await selectQueueEntries(appDb, gids: [gid]);
      return entries.isNotEmpty && entries.single.taskId == taskId ? entries.single.gallery : null;
    }
    return (appDb.select(appDb.galleryDownloaded)..where((gallery) => gallery.gid.equals(gid))).getSingleOrNull();
  }

  static Future<GalleryDownloadedData?> selectGalleryForRun(int gid, GalleryDownloadRun run, {int? status}) async {
    final entry = (await selectQueueEntries(appDb, gids: [gid])).singleOrNull;
    if (entry == null ||
        entry.taskId != run.taskId ||
        entry.attempt != run.attempt ||
        (status != null && entry.gallery.downloadStatusIndex != status)) {
      return null;
    }
    return entry.gallery;
  }

  static Future<bool> containsGallery(int gid) async {
    final table = appDb.galleryDownloaded;
    final query = appDb.selectOnly(table)
      ..addColumns([table.gid])
      ..where(table.gid.equals(gid));
    return await query.getSingleOrNull() != null;
  }

  static Future<Set<int>> selectExistingGids(Iterable<int> gids) async {
    final existing = <int>{};
    final table = appDb.galleryDownloaded;
    for (final chunk in gids.slices(500)) {
      final rows = await (appDb.selectOnly(table)
            ..addColumns([table.gid])
            ..where(table.gid.isIn(chunk)))
          .get();
      existing.addAll(rows.map((row) => row.read(table.gid)!));
    }
    return existing;
  }

  static Future<List<GalleryDownloadedData>> selectGalleriesForTagRefresh(int pageNo, int pageSize) {
    return (appDb.select(appDb.galleryDownloaded)
          ..orderBy([(gallery) => OrderingTerm(expression: gallery.tagRefreshTime)])
          ..limit(pageSize, offset: (pageNo - 1) * pageSize))
        .get();
  }

  static Future<int> insertGallery(GalleryDownloadedCompanion gallery) {
    return appDb.into(appDb.galleryDownloaded).insert(gallery);
  }

  static Future<bool> insertGalleryIfAbsent(GalleryDownloadedData gallery) async {
    final table = appDb.galleryDownloaded;
    return await appDb.into(table).insertReturningOrNull(gallery, onConflict: DoNothing(target: [table.gid])) != null;
  }

  /// Update a single gallery row. When [fromStatusIndex] is provided, the
  /// update is gated on the current `downloadStatusIndex` matching — a CAS
  /// guard preventing a status-flipping path (e.g. reDownloadImage setting
  /// `downloading`) from overwriting a concurrent status change (e.g.
  /// pauseAll setting `paused`). Mirrors [batchUpdateGallery]'s CAS param.
  /// Returns 0 rows updated if the CAS failed.
  static Future<int> updateGallery(GalleryDownloadedCompanion gallery, {int? fromStatusIndex}) {
    final update = appDb.update(appDb.galleryDownloaded);
    if (fromStatusIndex == null) {
      return (update..where((a) => a.gid.equals(gallery.gid.value))).write(gallery);
    }
    return (update
          ..where((a) => a.gid.equals(gallery.gid.value) & a.downloadStatusIndex.equals(fromStatusIndex)))
        .write(gallery);
  }

  static Future<int> updateStatusForTask(
    int gid,
    GalleryDownloadRun run,
    int fromStatusIndex,
    int toStatusIndex, {
    bool requireAllPages = false,
  }) {
    final db = appDb;
    final pageCondition = requireAllPages
        ? '''
      AND page_count > 0 AND page_count = (
        SELECT count(*) FROM image WHERE image.gid = gallery_downloaded_v2.gid
          AND serialNo >= 0 AND serialNo < gallery_downloaded_v2.page_count AND downloadStatusIndex = ?
      )
    '''
        : '';
    return db.customUpdate('''
      UPDATE gallery_downloaded_v2 SET download_status_index = ?
      WHERE gid = ? AND download_status_index = ? AND EXISTS (
        SELECT 1 FROM gallery_queue_identity WHERE gid = ? AND task_id = ? AND download_attempt = ?
      )
      $pageCondition
    ''', variables: [
      Variable<int>(toStatusIndex),
      Variable<int>(gid),
      Variable<int>(fromStatusIndex),
      Variable<int>(gid),
      Variable<String>(run.taskId),
      Variable<int>(run.attempt),
      if (requireAllPages) Variable<int>(toStatusIndex),
    ], updates: {
      db.galleryDownloaded
    });
  }

  /// Bulk status transition scoped to the live task identities. The caller
  /// updates image rows for the returned GIDs in the same transaction.
  static Future<Set<int>> updateStatusesForTasks(Map<int, GalleryDownloadRun> identities, int fromStatusIndex, int toStatusIndex) async {
    final db = appDb;
    final updated = <int>{};
    for (final chunk in identities.entries.toList().slices(300)) {
      final tuples = List.filled(chunk.length, '(?, ?, ?)').join(', ');
      final rows = await db.customWriteReturning('''
        WITH candidates(gid, task_id, download_attempt) AS (VALUES $tuples)
        UPDATE gallery_downloaded_v2 SET download_status_index = ?
        WHERE download_status_index = ? AND gid IN (
          SELECT q.gid FROM candidates c JOIN gallery_queue_identity q USING (gid, task_id, download_attempt)
        )
        RETURNING gid
      ''', variables: [
        for (final identity in chunk) ...[
          Variable<int>(identity.key), Variable<String>(identity.value.taskId), Variable<int>(identity.value.attempt),
        ],
        Variable<int>(toStatusIndex),
        Variable<int>(fromStatusIndex),
      ], updates: {
        db.galleryDownloaded,
      });
      updated.addAll(rows.map((row) => row.read<int>('gid')));
    }
    return updated;
  }

  static Future<int> updateGalleryTags(int gid, String tags) {
    return (appDb.update(appDb.galleryDownloaded)..where((g) => g.gid.equals(gid))).write(
      GalleryDownloadedCompanion(
        tags: Value(tags),
        tagRefreshTime: Value(DateTime.now().toString()),
      ),
    );
  }

  /// Batch-update gallery rows. When [fromStatusIndex] is provided, each row
  /// is updated only if its current `downloadStatusIndex` matches — a CAS
  /// (compare-and-swap) guard that prevents bulk pause/resume from
  /// overwriting a winning concurrent write (e.g. a download completing →
  /// `downloaded` while pauseAll is mid-transaction). Mirrors the WHERE-
  /// condition pattern used by [GalleryImageDao.updateImageStatusByGids].
  /// Callers that don't touch `downloadStatusIndex` (e.g. tag refresh) omit
  /// it and get an unconditional update on `gid`.
  static Future<void> batchUpdateGallery(
    List<GalleryDownloadedCompanion> galleries, {
    int? fromStatusIndex,
  }) {
    return appDb.batch((batch) async {
      for (GalleryDownloadedCompanion gallery in galleries) {
        if (fromStatusIndex == null) {
          batch.update(appDb.galleryDownloaded, gallery, where: (a) => a.gid.equals(gallery.gid.value));
        } else {
          batch.update(
            appDb.galleryDownloaded,
            gallery,
            where: (a) => a.gid.equals(gallery.gid.value) & a.downloadStatusIndex.equals(fromStatusIndex),
          );
        }
      }
    });
  }

  static Future<int> reGroupGallery(String oldGroupName, String newGroupName) {
    return (appDb.update(appDb.galleryDownloaded)..where((a) => a.groupName.equals(oldGroupName)))
        .write(GalleryDownloadedCompanion(groupName: Value(newGroupName)));
  }

  static Future<int> deleteGallery(int gid) {
    return (appDb.delete(appDb.galleryDownloaded)..where((gallery) => gallery.gid.equals(gid))).go();
  }

  static Future<List<GalleryDownloadedOldData>> selectOldGalleries() {
    return (appDb.select(appDb.galleryDownloadedOld)..orderBy([(gallery) => OrderingTerm(expression: gallery.insertTime)])).get();
  }
}
