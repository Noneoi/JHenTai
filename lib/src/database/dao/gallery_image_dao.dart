import 'package:drift/drift.dart';

import '../../model/gallery_image.dart';
import '../database.dart';
import 'gallery_dao.dart';

class GalleryImageDao {
  static const _activeQueueTask = '''
    EXISTS (
      SELECT 1 FROM gallery_downloaded_v2 AS gallery JOIN gallery_queue_identity USING (gid)
      WHERE gallery.gid = ? AND task_id = ? AND download_attempt = ? AND gallery.download_status_index = ?
    )
  ''';

  static const _sameSource = 'url = ? AND originalImageUrl IS ? AND path = ? AND imageHash = ? AND source_revision IS ?';

  static List<Variable<Object>> _sourceValues(ImageData page) => [
        Variable<String>(page.url),
        Variable<String>(page.originalImageUrl),
        Variable<String>(page.path),
        Variable<String>(page.imageHash),
        Variable<int>(page.sourceRevision),
      ];

  static List<Variable<Object>> _taskValues(int gid, GalleryDownloadRun run, int activeStatus) => [
        Variable<int>(gid),
        Variable<String>(run.taskId),
        Variable<int>(run.attempt),
        Variable<int>(activeStatus),
      ];

  static bool sameSource(ImageData a, ImageData b) =>
      a.url == b.url &&
      a.originalImageUrl == b.originalImageUrl &&
      a.path == b.path &&
      a.imageHash == b.imageHash &&
      a.sourceRevision == b.sourceRevision;

  static Future<List<ImageData>> selectImages() {
    return appDb.select(appDb.image).get();
  }

  static Future<List<ImageData>> selectImagesByGalleryId(int gid, {String? taskId}) {
    if (taskId != null) {
      final db = appDb;
      return db.customSelect('''
        SELECT image.* FROM image JOIN gallery_queue_identity USING (gid)
        WHERE image.gid = ? AND task_id = ? ORDER BY serialNo
      ''', variables: [Variable<int>(gid), Variable<String>(taskId)]).map((row) => db.image.map(row.data)).get();
    }
    return (appDb.select(appDb.image)
          ..where((tbl) => tbl.gid.equals(gid))
          ..orderBy([(image) => OrderingTerm(expression: image.serialNo)]))
        .get();
  }

  static Future<ImageData?> selectImage(int gid, int serialNo) =>
      (appDb.select(appDb.image)..where((row) => row.gid.equals(gid) & row.serialNo.equals(serialNo))).getSingleOrNull();

  /// Distinguishes a page with no source yet from a task that is no longer active.
  static Future<({ImageData? page})?> selectPageForRun(int gid, int serialNo, GalleryDownloadRun run, int activeStatus) async {
    final db = appDb;
    final row = await db.customSelect('''
      SELECT image.* FROM gallery_downloaded_v2 AS gallery
      JOIN gallery_queue_identity USING (gid)
      LEFT JOIN image ON image.gid = gallery.gid AND image.serialNo = ?
      WHERE gallery.gid = ? AND task_id = ? AND download_attempt = ? AND gallery.download_status_index = ?
    ''', variables: [Variable<int>(serialNo), ..._taskValues(gid, run, activeStatus)]).getSingleOrNull();
    return row == null ? null : (page: row.readNullable<int>('serialNo') == null ? null : db.image.map(row.data));
  }

  /// Returns cover images (serialNo == 0) for all galleries, keyed by gid.
  /// Used at startup to populate [GalleryDownloadInfo.coverImage] without
  /// loading every image into memory.
  static Future<Map<int, GalleryImage>> selectCoverImages() async {
    final List<ImageData> rows = await (appDb.select(appDb.image)
          ..where((tbl) => tbl.serialNo.equals(0) & (tbl.url.equals('').not() | tbl.originalImageUrl.isNotNull())))
        .get();
    return {for (final d in rows) d.gid: GalleryImage.fromImageData(d)};
  }

  /// Returns downloaded-image counts per gid, **only for galleries whose own
  /// status is not `downloaded`**. Fully-downloaded galleries are skipped
  /// because [_instantiateFromDB] uses [GalleryDownloadedData.pageCount]
  /// directly for them — counting their image rows would be wasted work.
  /// For a library where most galleries are downloaded, this can cut the
  /// scanned row count by an order of magnitude at startup.
  static Future<Map<int, int>> selectDownloadedCountsByGid() async {
    final Expression<int> countExp = appDb.image.serialNo.count();
    final query = appDb.selectOnly(appDb.image)
      ..join([
        innerJoin(appDb.galleryDownloaded, appDb.galleryDownloaded.gid.equalsExp(appDb.image.gid)),
      ])
      ..addColumns([appDb.image.gid, countExp])
      ..where(
        appDb.image.downloadStatusIndex.equals(4) & appDb.galleryDownloaded.downloadStatusIndex.isNotIn([4]),
      )
      ..groupBy([appDb.image.gid]);
    final List<TypedResult> rows = await query.get();
    return {
      for (final row in rows) row.read(appDb.image.gid)!: row.read(countExp)!,
    };
  }

  static Future<int> insertImage(ImageData image) {
    return appDb.into(appDb.image).insert(image);
  }

  static Future<int> upsertImage(ImageData image) {
    return appDb.into(appDb.image).insertOnConflictUpdate(image);
  }

  /// Batch-insert all images for a gallery in a single transaction. Used by
  /// `restoreTasks` to persist hundreds of image rows without N round-trips.
  static Future<void> batchInsertImages(List<ImageData> images) async {
    if (images.isEmpty) {
      return;
    }
    await appDb.batch((b) => b.insertAll(appDb.image, images));
  }

  static Future<int> updateImage(ImageCompanion image) {
    return (appDb.update(appDb.image)..where((tbl) => tbl.gid.equals(image.gid.value) & tbl.serialNo.equals(image.serialNo.value))).write(image);
  }

  static Future<int> saveImageForTask(
    ImageData image,
    ImageData? expected,
    GalleryDownloadRun run, {
    required int activeStatus,
    required int completedStatus,
  }) {
    final db = appDb;
    final task = _taskValues(image.gid, run, activeStatus);
    final key = [Variable<int>(image.gid), Variable<int>(image.serialNo)];
    final values = [..._sourceValues(image), Variable<int>(image.downloadStatusIndex)];
    if (expected == null) {
      return db.customUpdate('''
        INSERT INTO image (gid, serialNo, url, originalImageUrl, path, imageHash, source_revision, downloadStatusIndex)
        SELECT ?, ?, ?, ?, ?, ?, ?, ? WHERE $_activeQueueTask
        ON CONFLICT(gid, serialNo) DO NOTHING
      ''', variables: [...key, ...values, ...task], updates: {db.image});
    }
    return db.customUpdate('''
      UPDATE image SET url = ?, originalImageUrl = ?, path = ?, imageHash = ?, source_revision = ?, downloadStatusIndex = ?
      WHERE gid = ? AND serialNo = ? AND downloadStatusIndex != ? AND $_sameSource AND $_activeQueueTask
    ''', variables: [...values, ...key, Variable<int>(completedStatus), ..._sourceValues(expected), ...task], updates: {db.image});
  }

  static Future<int> updateImageStatusForTask(
    ImageData page,
    GalleryDownloadRun run,
    int status, {
    required int activeStatus,
    required int completedStatus,
  }) {
    final db = appDb;
    return db.customUpdate('''
      UPDATE image SET downloadStatusIndex = ?
      WHERE gid = ? AND serialNo = ? AND downloadStatusIndex != ? AND $_sameSource AND $_activeQueueTask
    ''', variables: [
      Variable<int>(status),
      Variable<int>(page.gid),
      Variable<int>(page.serialNo),
      Variable<int>(completedStatus),
      ..._sourceValues(page),
      ..._taskValues(page.gid, run, activeStatus),
    ], updates: {db.image});
  }

  /// Retain the row while the source is refreshed so an older parser that
  /// observed an absent page cannot insert into the gap.
  static Future<ImageData?> invalidateImageForTask(ImageData page, GalleryDownloadRun run, {required int activeStatus, required int pageStatus}) async {
    final db = appDb;
    final rows = await db.customWriteReturning('''
      UPDATE image SET url = '', originalImageUrl = NULL, imageHash = '', downloadStatusIndex = ?,
        source_revision = coalesce(source_revision, 0) + 1
      WHERE gid = ? AND serialNo = ? AND downloadStatusIndex = ? AND $_sameSource AND $_activeQueueTask
      RETURNING *
    ''', variables: [
      Variable<int>(pageStatus),
      Variable<int>(page.gid),
      Variable<int>(page.serialNo),
      Variable<int>(page.downloadStatusIndex),
      ..._sourceValues(page),
      ..._taskValues(page.gid, run, activeStatus),
    ], updates: {db.image});
    return rows.isEmpty ? null : db.image.map(rows.single.data);
  }

  /// Batch-update image status for a gallery: all images whose status matches
  /// [from] are updated to [to]. Used by pause/resume to persist per-image
  /// status so a restart doesn't leave stale `downloading` rows on a paused
  /// gallery.
  static Future<int> updateImageStatusByGallery(int gid, int fromStatusIndex, int toStatusIndex) {
    return (appDb.update(appDb.image)..where((tbl) => tbl.gid.equals(gid) & tbl.downloadStatusIndex.equals(fromStatusIndex)))
        .write(ImageCompanion(downloadStatusIndex: Value(toStatusIndex)));
  }

  /// Batch-update image status across multiple galleries: all images whose
  /// status matches [from] AND whose gid is in [gids] are updated to [to].
  /// Used by pauseAll/resumeAll to avoid N per-gallery DB round-trips.
  static Future<int> updateImageStatusByGids(Iterable<int> gids, int fromStatusIndex, int toStatusIndex) {
    final List<int> gidList = gids.toList();
    if (gidList.isEmpty) return Future.value(0);
    return (appDb.update(appDb.image)..where((tbl) => tbl.downloadStatusIndex.equals(fromStatusIndex) & tbl.gid.isIn(gidList)))
        .write(ImageCompanion(downloadStatusIndex: Value(toStatusIndex)));
  }

  static Future<int> resetImageUrl(int gid, int imageIndex) {
    return (appDb.update(appDb.image)..where((tbl) => tbl.gid.equals(gid) & tbl.serialNo.equals(imageIndex)))
        .write(const ImageCompanion(url: Value.absent()));
  }

  static Future<int> deleteImage(int gid, int serialNo) {
    return (appDb.delete(appDb.image)..where((tbl) => tbl.gid.equals(gid) & tbl.serialNo.equals(serialNo))).go();
  }

  static Future<int> deleteImagesWithGid(int gid) {
    return (appDb.delete(appDb.image)..where((tbl) => tbl.gid.equals(gid))).go();
  }
}
