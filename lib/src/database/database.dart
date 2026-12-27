import 'dart:convert';
import 'dart:io' as io;
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'package:get/get_utils/get_utils.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/dao/super_resolution_info_dao.dart';
import 'package:jhentai/src/database/table/archive_downloaded.dart';
import 'package:jhentai/src/database/table/archive_group.dart';
import 'package:jhentai/src/database/table/block_rule.dart';
import 'package:jhentai/src/database/table/dio_cache.dart';
import 'package:jhentai/src/database/table/gallery_downloaded.dart';
import 'package:jhentai/src/database/table/gallery_group.dart';
import 'package:jhentai/src/database/table/gallery_history.dart';
import 'package:jhentai/src/database/table/image.dart';
import 'package:jhentai/src/database/table/local_config.dart';
import 'package:jhentai/src/database/table/super_resolution_info.dart';
import 'package:jhentai/src/database/table/tag.dart';
import 'package:jhentai/src/database/table/tag_count.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/upload_exception.dart';
import 'package:jhentai/src/extension/directory_extension.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:path/path.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:sqlite3_flutter_libs/sqlite3_flutter_libs.dart';

import '../model/gallery.dart';
import '../model/gallery_history_model.dart';
import '../service/archive_download_service.dart';
import '../service/gallery_download/gallery_download_service.dart' show DownloadStatus;
import '../service/storage_service.dart';
import 'dao/archive_dao.dart';
import 'dao/archive_group_dao.dart';
import 'dao/gallery_dao.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    OldSuperResolutionInfo,
    SuperResolutionInfo,
    Tag,
    ArchiveDownloaded,
    ArchiveDownloadedOld,
    ArchiveGroup,
    GalleryDownloaded,
    GalleryDownloadedOld,
    GalleryGroup,
    Image,
    GalleryHistory,
    GalleryHistoryV2,
    TagCount,
    DioCache,
    BlockRule,
    LocalConfig,
  ],
)
class AppDb extends _$AppDb {
  AppDb() : super(_openConnection());
  AppDb.forTesting(QueryExecutor executor) : super(executor);

  @override
  int get schemaVersion => 29;

  // PRAGMA user_version can already reflect this build after Drift opens
  // an older (or newer) database. Never inherit a pre-migration partition.
  bool _compatibleImagePages = false;
  bool get compatibleImagePages => _compatibleImagePages;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await _createGalleryQueueIdentity();
        await _createGalleryDownloadNotificationState();
        await _createGalleryDownloadBatchRegistration();
      },
      beforeOpen: (OpeningDetails details) async {
        log.info('Database version before: ${details.versionBefore}, now: ${details.versionNow}');
        // createAll includes the index. Skip repair on a downgrade.
        final from = details.versionBefore;
        _compatibleImagePages = from == null || from == details.versionNow;
        if (from != null && from <= details.versionNow) {
          await _ensureHistoryTimeIndex();
        }
      },
      onUpgrade: (Migrator m, int from, int to) async {
        log.warning('Database version: $from -> $to');
        if (from > to) {
          return;
        }

        try {
          await transaction(() async {
            if (from < 2) {
              await m.alterTable(TableMigration(image));
            }
            if (from < 3) {
              await m.addColumn(galleryDownloadedOld, galleryDownloadedOld.downloadOriginalImage);
            }
            if (from < 4) {
              await m.addColumn(galleryDownloadedOld, galleryDownloadedOld.priority);
            }
            if (from < 5) {
              await m.addColumn(galleryDownloadedOld, galleryDownloadedOld.groupName);
              await m.addColumn(archiveDownloadedOld, archiveDownloadedOld.groupName);
              await _updateArchive(m);
            }
            if (from < 6) {
              await _updateHistory(m);
            }
            if (5 <= from && from < 7) {
              await m.addColumn(galleryDownloadedOld, galleryDownloadedOld.groupName);
              await m.addColumn(archiveDownloadedOld, archiveDownloadedOld.groupName);
            }
            if (from < 8) {
              await _createGroupTable(m);
            }
            if (from < 9) {
              await _updateConfigFileLocation();
            }
            if (from < 10) {
              await _deleteImageSizeColumn(m);
            }
            if (from < 11) {
              await m.addColumn(galleryDownloadedOld, galleryDownloadedOld.sortOrder);
              await m.addColumn(galleryGroup, galleryGroup.sortOrder);
              await m.addColumn(archiveDownloadedOld, archiveDownloadedOld.sortOrder);
              await m.addColumn(archiveGroup, archiveGroup.sortOrder);
            }
            if (from < 13) {
              await m.createTable(superResolutionInfo);
            }
            if (from < 14) {
              await m.createTable(tagCount);
              await m.createTable(dioCache);
              await m.createIndex(idxExpireDate).ignoreDuplicateIndex();
              await m.createIndex(idxUrl).ignoreDuplicateIndex();
            }
            if (from < 15) {
              await _migrateSuperResolutionInfo(m);
            }
            if (from < 16) {
              await m.createIndex(idxKey).ignoreDuplicateIndex();
              await m.createIndex(idxTagName).ignoreDuplicateIndex();
            }
            if (from < 17) {
              await _migrateDownloadedInfo(m);
            }
            if (from < 18) {
              await m.createIndex(idxLastReadTime).ignoreDuplicateIndex();
            }
            if (from < 19) {
              await _migrateArchiveStatus(m);
            }
            if (from < 20) {
              await m.createTable(blockRule);
            }
            if (17 <= from && from < 21) {
              await m.alterTable(TableMigration(galleryDownloaded, newColumns: [galleryDownloaded.tags, galleryDownloaded.tagRefreshTime]));
              await m.alterTable(TableMigration(archiveDownloaded, newColumns: [archiveDownloaded.tags, archiveDownloaded.tagRefreshTime]));
            }
            if (from < 21) {
              await m.createIndex(gIdxTagRefreshTime).ignoreDuplicateIndex();
              await m.createIndex(aIdxTagRefreshTime).ignoreDuplicateIndex();
              await m.createTable(galleryHistoryV2);
            }
            if (from < 22) {
              await m.createTable(localConfig);
            }
            if (17 <= from && from < 23) {
              await m.alterTable(TableMigration(archiveDownloaded, newColumns: [archiveDownloaded.parseSource]));
            }
            if (from < 24) {
              await m.alterTable(TableMigration(archiveDownloaded, newColumns: [archiveDownloaded.sanitizedTitle]));
              await m.alterTable(TableMigration(galleryDownloaded, newColumns: [galleryDownloaded.sanitizedTitle]));
              await _backfillSanitizedTitles();
            }
            if (from < 25) {
              /// Add `originalImageUrl` column to the `image` table. The DB
              /// `url` column previously stored whichever URL was actually
              /// downloaded (regular or original); new rows store the regular
              /// URL in `url` and the original URL here. Old rows keep `url`
              /// as-is (may be original URL for download-original galleries)
              /// and `originalImageUrl` stays null — runtime fallback
              /// (`originalImageUrl ?? url`) handles this transparently.
              try {
                await m.addColumn(image, image.originalImageUrl);
              } on SqliteException catch (e) {
                log.warning('Add originalImageUrl column failed: ${e.message}');
                if (e.extendedResultCode == SqlError.SQLITE_ERROR && e.message.contains('duplicate column name')) {
                  log.warning('Ignore duplicate column name error: ${e.message}');
                } else {
                  rethrow;
                }
              }
            }
            if (from < 26) {
              await _createGalleryQueueIdentity();
            }
            if (from < 27) {
              await _createGalleryDownloadNotificationState();
            }
            if (from < 28) {
              await _createGalleryDownloadBatchRegistration();
            }
            if (from >= 2 && from < 29) {
              await m.addColumn(image, image.sourceRevision);
            }
          });
        } on Exception catch (e) {
          log.error(e);
          log.uploadError(e, extraInfos: {'from': from, 'to': to});
          throw NotUploadException(e);
        }
      },
    );
  }

  // The pre-v21 upgrade created only the table. Repair both that path and
  // already-upgraded libraries outside the required migration transaction.
  Future<void> _ensureHistoryTimeIndex() async {
    final table = galleryHistoryV2.actualTableName;
    final index = idxGh2LastReadTime.entityName;
    final missing = await customSelect('''
      SELECT 1 FROM main.sqlite_master
      WHERE type = 'table' AND name = ?
        AND NOT EXISTS (SELECT 1 FROM main.sqlite_master WHERE name = ? COLLATE NOCASE)
    ''', variables: [Variable(table), Variable(index)]).getSingleOrNull();
    if (missing == null) {
      return;
    }

    // Do not modify a partial or unfamiliar history table.
    final columns = await customSelect('PRAGMA main.table_info($table)').get();
    final types = {for (final row in columns) row.read<String>('name'): row.read<String>('type')};
    if (types.length != 3 || types['gid'] != 'INTEGER' || types['jsonBody'] != 'TEXT' || types['lastReadTime'] != 'TEXT') {
      return;
    }

    try {
      // Another connection can finish the repair after the schema check.
      await customStatement('CREATE INDEX IF NOT EXISTS main.$index ON $table (${galleryHistoryV2.lastReadTime.$name})');
    } on SqliteException catch (e) {
      // A failed optional write must not prevent reads. Retry on the next open.
      if (!const {
        SqlError.SQLITE_READONLY,
        SqlError.SQLITE_PERM,
        SqlError.SQLITE_AUTH,
        SqlError.SQLITE_FULL,
        SqlError.SQLITE_BUSY,
        SqlError.SQLITE_LOCKED,
        SqlError.SQLITE_CANTOPEN,
      }.contains(e.resultCode)) {
        rethrow;
      }
      log.warning('Deferred gallery history index creation (SQLite ${e.extendedResultCode})');
    }
  }

  /// Keep queue identity out of the portable download metadata. A restored
  /// row gets a fresh ID even if its GID and all of its saved fields match.
  Future<void> _createGalleryQueueIdentity() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS gallery_queue_identity (
        gid INTEGER PRIMARY KEY,
        task_id TEXT NOT NULL,
        scope_revision INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await customStatement('''
      INSERT OR IGNORE INTO gallery_queue_identity (gid, task_id)
      SELECT gid, hex(randomblob(16)) FROM gallery_downloaded_v2
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS gallery_queue_insert
      AFTER INSERT ON gallery_downloaded_v2 BEGIN
        INSERT INTO gallery_queue_identity (gid, task_id)
        VALUES (new.gid, hex(randomblob(16)))
        ON CONFLICT(gid) DO UPDATE SET task_id = excluded.task_id, scope_revision = 0;
      END
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS gallery_queue_delete
      AFTER DELETE ON gallery_downloaded_v2 BEGIN
        DELETE FROM gallery_queue_identity WHERE gid = old.gid;
      END
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS gallery_queue_update
      AFTER UPDATE OF group_name, download_status_index ON gallery_downloaded_v2
      WHEN old.group_name IS NOT new.group_name OR old.download_status_index IS NOT new.download_status_index
      BEGIN
        UPDATE gallery_queue_identity SET scope_revision = scope_revision
          + (old.group_name IS NOT new.group_name)
          + (old.download_status_index IS NOT new.download_status_index)
        WHERE gid = new.gid;
      END
    ''');
  }

  Future<void> _createGalleryDownloadNotificationState() async {
    final downloading = DownloadStatus.downloading.index;
    final downloaded = DownloadStatus.downloaded.index;
    await customStatement('ALTER TABLE gallery_queue_identity ADD COLUMN download_attempt INTEGER NOT NULL DEFAULT 0');
    await customStatement('ALTER TABLE gallery_queue_identity ADD COLUMN ever_downloaded INTEGER NOT NULL DEFAULT 0');
    await customStatement('''
      UPDATE gallery_queue_identity SET ever_downloaded = 1
      WHERE gid IN (SELECT gid FROM gallery_downloaded_v2 WHERE download_status_index = $downloaded)
    ''');
    await customStatement('DROP TRIGGER gallery_queue_insert');
    await customStatement('''
      CREATE TRIGGER gallery_queue_insert AFTER INSERT ON gallery_downloaded_v2 BEGIN
        INSERT INTO gallery_queue_identity (gid, task_id, ever_downloaded)
        VALUES (new.gid, hex(randomblob(16)), new.download_status_index = $downloaded)
        ON CONFLICT(gid) DO UPDATE SET task_id = excluded.task_id,
          scope_revision = 0, download_attempt = 0, ever_downloaded = excluded.ever_downloaded;
      END
    ''');
    await customStatement('''
      CREATE TRIGGER gallery_queue_download_run AFTER UPDATE OF download_status_index ON gallery_downloaded_v2
      WHEN old.download_status_index <> new.download_status_index
        AND new.download_status_index IN ($downloading, $downloaded)
      BEGIN
        UPDATE gallery_queue_identity
        SET download_attempt = download_attempt + (new.download_status_index = $downloading),
          ever_downloaded = max(ever_downloaded, new.download_status_index = $downloaded)
        WHERE gid = new.gid;
      END
    ''');
    await customStatement('''
      CREATE TABLE gallery_download_batch_member (
        task_id TEXT NOT NULL,
        attempt INTEGER NOT NULL,
        batch_id TEXT NOT NULL,
        outcome INTEGER,
        PRIMARY KEY (task_id, attempt)
      )
    ''');
    await customStatement('CREATE INDEX gallery_download_batch_outcome ON gallery_download_batch_member (batch_id, outcome)');
  }

  // A row exists only while a selection can enroll more members. Existing
  // v27 batches and ones enrolled in a single transaction are already sealed.
  Future<void> _createGalleryDownloadBatchRegistration() => customStatement('''
      CREATE TABLE IF NOT EXISTS gallery_download_batch_registration (
        batch_id TEXT PRIMARY KEY NOT NULL
      )
    ''');

  Future<void> _updateArchive(Migrator m) async {
    try {
      List<ArchiveDownloadedOldData> archives = await ArchiveDao.selectOldArchives();

      await appDb.transaction(() async {
        for (ArchiveDownloadedOldData a in archives) {
          await ArchiveDao.updateOldArchive(
            ArchiveDownloadedOldCompanion(
              gid: Value(a.gid),
              archiveStatusIndex: Value(a.archiveStatusIndex + 1),
            ),
          );
        }
      });
    } on Exception catch (e) {
      log.error('Update archive failed!', e);
      rethrow;
    }
  }

  Future<void> _updateHistory(Migrator m) async {
    try {
      await m.createTable(galleryHistory);

      if (Get.isRegistered<StorageService>()) {
        List<Gallery>? galleries = storageService.read<List>(ConfigEnum.oldGalleryHistory.key)?.map((e) => Gallery.fromJson(e)).toList();

        List<GalleryHistoryModel>? historyModels = galleries
            ?.map(
              (g) => GalleryHistoryModel(
                galleryUrl: g.galleryUrl,
                title: g.title,
                category: g.category,
                coverUrl: g.cover.url,
                pageCount: g.pageCount ?? 0,
                rating: g.rating,
                language: g.language ?? '',
                uploader: g.uploader ?? '',
                publishTime: g.publishTime,
                isExpunged: g.isExpunged,
                tags: g.tags.values.flattened.map((tag) => '${tag.tagData.namespace}:${tag.tagData.key}').toList(),
              ),
            )
            .toList();

        List<GalleryHistoryV2Data>? historyV2Datas = historyModels
            ?.map(
              (h) => GalleryHistoryV2Data(
                gid: h.galleryUrl.gid,
                jsonBody: jsonEncode(h),
                lastReadTime: DateTime.now().toString(),
              ),
            )
            .toList();

        if (historyV2Datas != null) {
          await GalleryHistoryDao.batchReplaceHistory(historyV2Datas);
        }

        storageService.remove(ConfigEnum.oldGalleryHistory.key);
      }
    } on Exception catch (e) {
      log.error('Update history failed!', e);
      log.uploadError(e);
      rethrow;
    }
  }

  Future<void> _createGroupTable(Migrator m) async {
    try {
      await m.createTable(galleryGroup);
      await m.createTable(archiveGroup);

      Set<String> galleryGroups = (await GalleryDao.selectOldGalleries()).map((g) => g.groupName ?? 'default'.tr).toSet();
      Set<String> archiveGroups = (await ArchiveDao.selectOldArchives()).map((g) => g.groupName ?? 'default'.tr).toSet();

      log.info('Migrate gallery groups: $galleryGroups');
      log.info('Migrate archive groups: $archiveGroups');

      await appDb.transaction(() async {
        for (String groupName in galleryGroups) {
          await GalleryGroupDao.insertGalleryGroup(GalleryGroupData(groupName: groupName, sortOrder: 0));
        }
        for (String groupName in archiveGroups) {
          await ArchiveGroupDao.insertArchiveGroup(ArchiveGroupData(groupName: groupName, sortOrder: 0));
        }
      });
    } on Exception catch (e) {
      log.error('Create Group Table failed!', e);
      log.uploadError(e);
      rethrow;
    }
  }

  /// copy files
  Future<void> _updateConfigFileLocation() async {
    await pathService.appSupportDir?.copy(pathService.getVisibleDir().path);
  }

  Future<void> _deleteImageSizeColumn(Migrator m) async {
    await m.alterTable(TableMigration(archiveDownloaded));
    await m.alterTable(TableMigration(image));
  }

  Future<void> _migrateSuperResolutionInfo(Migrator m) async {
    try {
      await m.createTable(superResolutionInfo);

      List<OldSuperResolutionInfoData> oldSuperResolutionInfo = await SuperResolutionInfoDao.selectAllOldSuperResolutionInfo();

      await appDb.transaction(() async {
        for (OldSuperResolutionInfoData old in oldSuperResolutionInfo) {
          await SuperResolutionInfoDao.insertSuperResolutionInfo(
            SuperResolutionInfoData(
              gid: old.gid,
              type: old.type,
              status: old.status,
              imageStatuses: old.imageStatuses,
            ),
          );
        }
      });
    } on Exception catch (e) {
      log.error('Migrate super resolution info failed!', e);
      log.uploadError(e);
      rethrow;
    }
  }

  Future<void> _migrateDownloadedInfo(Migrator m) async {
    try {
      await m.createTable(galleryDownloaded);
      await m.createTable(archiveDownloaded);

      List<GalleryDownloadedOldData> galleries = await GalleryDao.selectOldGalleries();
      await appDb.transaction(() async {
        for (GalleryDownloadedOldData g in galleries) {
          await GalleryDao.insertGallery(
            GalleryDownloadedCompanion.insert(
              gid: Value(g.gid),
              token: g.token,
              title: g.title,
              category: g.category,
              pageCount: g.pageCount,
              galleryUrl: g.galleryUrl,
              oldVersionGalleryUrl: Value(g.oldVersionGalleryUrl),
              uploader: Value(g.uploader),
              publishTime: g.publishTime,
              downloadStatusIndex: g.downloadStatusIndex,
              insertTime: g.insertTime!,
              downloadOriginalImage: Value(g.downloadOriginalImage),
              priority: g.priority ?? 0,
              sortOrder: Value(g.sortOrder),
              groupName: g.groupName!,
              tagRefreshTime: Value(DateTime.now().toString()),
            ),
          );
        }
      });

      List<ArchiveDownloadedOldData> archives = await ArchiveDao.selectOldArchives();
      await appDb.transaction(() async {
        for (ArchiveDownloadedOldData a in archives) {
          await ArchiveDao.insertArchive(
            ArchiveDownloadedCompanion.insert(
              gid: Value(a.gid),
              token: a.token,
              title: a.title,
              category: a.category,
              pageCount: a.pageCount,
              galleryUrl: a.galleryUrl,
              coverUrl: a.coverUrl,
              uploader: Value(a.uploader),
              size: a.size,
              publishTime: a.publishTime,
              archiveStatusCode: a.archiveStatusIndex,
              archivePageUrl: a.archivePageUrl,
              downloadPageUrl: Value(a.downloadPageUrl),
              downloadUrl: Value(a.downloadUrl),
              isOriginal: a.isOriginal,
              insertTime: a.insertTime!,
              sortOrder: Value(a.sortOrder),
              groupName: a.groupName!,
              tagRefreshTime: Value(DateTime.now().toString()),
              parseSource: Value(ArchiveParseSource.official.code),
            ),
          );
        }
      });
    } catch (e) {
      log.error('Migrate downloaded info failed!', e);
      log.uploadError(e);
      rethrow;
    }
  }

  Future<void> _migrateArchiveStatus(Migrator m) async {
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.none.index, ArchiveStatus.unlocking.code);
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.needReUnlock.index, ArchiveStatus.needReUnlock.code);
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.paused.index, ArchiveStatus.paused.code);
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.unlocking.index, ArchiveStatus.unlocking.code);
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.parsingDownloadPageUrl.index, ArchiveStatus.parsingDownloadPageUrl.code);
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.parsingDownloadUrl.index, ArchiveStatus.parsingDownloadUrl.code);
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.downloading.index, ArchiveStatus.downloading.code);
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.downloaded.index, ArchiveStatus.downloaded.code);
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.unpacking.index, ArchiveStatus.unpacking.code);
    await ArchiveDao.updateArchiveStatus(OldArchiveStatus.completed.index, ArchiveStatus.completed.code);
  }

  /// Back-fill [sanitizedTitle] for existing rows using the old character-count
  /// truncation algorithm so their on-disk paths remain unchanged after the
  /// upgrade to the byte-based algorithm.
  Future<void> _backfillSanitizedTitles() async {
    final RegExp illegalChars = RegExp(r'[/|?,:*"<>\\.]');

    String legacyArchiveTitle(String rawTitle) {
      String title = rawTitle.replaceAll(illegalChars, ' ').trim();
      if (title.length > 80) {
        title = title.substring(0, 80).trim();
      }
      return title;
    }

    String legacyGalleryTitle(String rawTitle) {
      String title = rawTitle.replaceAll(illegalChars, ' ').trim();
      if (title.length > 85) {
        title = title.substring(0, 85).trim();
      }
      return title;
    }

    final List<ArchiveDownloadedData> archives = await ArchiveDao.selectArchives();
    await transaction(() async {
      for (final ArchiveDownloadedData a in archives) {
        await (update(archiveDownloaded)..where((t) => t.gid.equals(a.gid))).write(
          ArchiveDownloadedCompanion(sanitizedTitle: Value(legacyArchiveTitle(a.title))),
        );
      }
    });

    final List<GalleryDownloadedData> galleries = await GalleryDao.selectGalleries();
    await transaction(() async {
      for (final GalleryDownloadedData g in galleries) {
        await (update(galleryDownloaded)..where((t) => t.gid.equals(g.gid))).write(
          GalleryDownloadedCompanion(sanitizedTitle: Value(legacyGalleryTitle(g.title))),
        );
      }
    });
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final file = io.File(join(pathService.getVisibleDir().path, 'db.sqlite'));

    if (Platform.isAndroid) {
      await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
    }

    sqlite3.tempDirectory = pathService.tempDir.path;

    return NativeDatabase(file);
  });
}

AppDb appDb = AppDb();

extension _MigragateDuplicateIndexErrorCache on Future<void> {
  Future<void> ignoreDuplicateIndex() async {
    try {
      await this;
    } on SqliteException catch (e) {
      if (e.resultCode == SqlError.SQLITE_ERROR && RegExp(r'index \S+ already exists').hasMatch(e.message)) {
        log.warning('Ignore duplicate index error: ${e.message}');
      } else {
        rethrow;
      }
    }
  }
}
