import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:executor/executor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Value;
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/dao/gallery_image_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery_read_progress.dart';
import 'package:jhentai/src/pages/download/grid/gallery/gallery_grid_download_page_logic.dart';
import 'package:jhentai/src/pages/download/list/gallery/gallery_list_download_page_logic.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_selection.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:jhentai/src/utils/read_page_info_util.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late GalleryDownloadService service;
  late Directory root;
  const String groupA = 'Group A';
  const String groupB = 'Group B';

  GalleryDownloadInfo task(int gid) => service.galleryDownloadInfos[gid]!;

  File localPage(int gid) => File(path.join(DownloadPathResolver.computeGalleryDownloadAbsolutePath(task(gid).toGalleryDownloadedData()), '0.jpg'));

  File writePage(int gid, List<int> bytes) => localPage(gid)
    ..createSync(recursive: true)
    ..writeAsBytesSync(bytes);

  Future<void> withSecondQueue(Future<void> Function(GalleryDownloadService) mutate) async {
    await service.pauseDownloadGallery(task(21));
    final firstDb = appDb;
    final secondDb = appDb = AppDb();
    final secondQueue = GalleryDownloadService();
    try {
      await secondQueue.doInitBean();
      secondQueue.executor = _OfflineExecutor();
      await mutate(secondQueue);
    } finally {
      secondQueue.galleryDownloadInfos.clear();
      await secondQueue.shutdown();
      appDb = firstDb;
      await secondDb.close();
    }
  }

  Future<void> withProgressTableUnavailable(Future<void> Function() run) async {
    await appDb.customStatement('ALTER TABLE local_config RENAME TO unavailable_local_config');
    try {
      await run();
    } finally {
      await appDb.customStatement('ALTER TABLE unavailable_local_config RENAME TO local_config');
    }
  }

  setUp(() async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousDb = appDb;
    final previousService = galleryDownloadService;
    final previousPath = pathService;
    final previousSettings = downloadSetting;
    final previousLog = log;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    root = await Directory.systemTemp.createTemp('jhentai-selection-');
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    downloadSetting = DownloadSetting()
      ..defaultDownloadPath = path.join(root.path, 'download')
      ..downloadPath = path.join(root.path, 'download').obs;
    log = _SilentLog();
    appDb = AppDb();
    service = galleryDownloadService = GalleryDownloadService();
    addTearDown(() async {
      for (final gallery in service.galleries.toList()) {
        await service.deleteGallery(gallery, deleteImages: false);
      }
      await service.shutdown();
      Get.reset();
      await appDb.close();
      appDb = previousDb;
      galleryDownloadService = previousService;
      pathService = previousPath;
      downloadSetting = previousSettings;
      log = previousLog;
      debugDefaultTargetPlatformOverride = previousPlatform;
      await root.delete(recursive: true);
    });

    await GalleryGroupDao.insertGalleryGroup(const GalleryGroupData(groupName: groupA, sortOrder: 1));
    await GalleryGroupDao.insertGalleryGroup(const GalleryGroupData(groupName: groupB, sortOrder: 2));
    for (final (gid, group, status) in [
      (11, groupA, DownloadStatus.paused),
      (12, groupA, DownloadStatus.downloaded),
      (21, groupB, DownloadStatus.paused),
      (22, groupB, DownloadStatus.paused),
    ]) {
      await GalleryDao.insertGalleryIfAbsent(_gallery(gid, group, status));
    }
    await localConfigService.write(configKey: ConfigEnum.displayGalleryGroups, value: jsonEncode([groupA, groupB]));
    await service.doInitBean();
    service.executor = _OfflineExecutor();
    await service.resumeDownloadGallery(task(21));
  });

  test('list Select All scopes two expanded groups to the focused group and status', () async {
    final logic = Get.put(GalleryListDownloadPageLogic());
    await logic.state.displayGroupsCompleter.future;
    expect(logic.state.displayGroups, {groupA, groupB});
    logic.setStatusFilter(DownloadStatus.paused);
    expect(logic.filteredGalleries.map((gallery) => gallery.gid), unorderedEquals([11, 22]));
    expect(logic.filteredGalleriesInGroup(groupA).single.gid, 11);

    logic.enterSelectMode();
    expect(logic.batchGroup, isNull);
    expect(logic.canSelectAllGalleries, isFalse);
    await logic.selectAllItem();
    expect(logic.state.selectedGids, isEmpty);

    logic.handleTapItem(task(11));
    expect(logic.batchGroup, groupA);
    await logic.selectAllItem();
    expect(logic.state.selectedGids, {11});
    final original = logic.captureBatchAction(GalleryBatchAction.resume)!;
    expect(original.count, 1);

    logic.setBatchGroup(groupB);
    expect(logic.state.selectedGids, isEmpty);
    await logic.selectAllItem();
    expect(logic.state.selectedGids, {22});
    expect(await logic.applyBatchAction(original), GalleryBatchResult.stale);
    final current = logic.captureBatchAction(GalleryBatchAction.resume)!;
    expect(current.count, 1);
    expect(await logic.applyBatchAction(current), GalleryBatchResult.applied);
    expect(task(11).downloadProgress.downloadStatus, DownloadStatus.paused);
    expect(task(22).downloadProgress.downloadStatus, DownloadStatus.downloading);
  });

  test('list queue changes prune tasks that leave the only open group', () async {
    final logic = Get.put(GalleryListDownloadPageLogic());
    await logic.toggleDisplayGroups(groupB);
    expect(logic.state.focusedBatchGroup, isNull);
    expect(logic.batchGroup, groupA);
    logic.enterSelectMode();
    await logic.selectAllItem();
    expect(logic.state.selectedGids, {11, 12});

    expect(await service.updateGroup(task(11), groupB), isTrue);
    await Future<void>.value();
    expect(task(11).group, groupB);
    expect(logic.state.selectedGids, {12});

    await service.renameGroup(groupA, 'Group C');
    await Future<void>.value();
    expect(logic.batchGroup, isNull);
    expect(logic.state.selectedGids, isEmpty);
  });

  test('grid exposes filtered folder contents and prunes selection on service status changes', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic());
    logic.setStatusFilter(DownloadStatus.downloading);
    expect(logic.batchGroup, isNull);
    expect(logic.state.galleryObjectsWithGroup(groupA), isEmpty);
    expect(logic.state.galleryObjectsWithGroup(groupB).single.gid, 21);
    logic.enterSelectMode();
    logic.selectAllItem();
    expect(logic.state.selectedGids, isEmpty);

    logic.enterGroup(groupB);
    logic.selectAllItem();
    expect(logic.state.selectedGids, {21});
    final oldPause = logic.captureBatchAction(GalleryBatchAction.pause)!;
    int bodyRebuilds = 0;
    final removeListener = logic.addListenerId(logic.bodyId, () => bodyRebuilds++);
    addTearDown(removeListener);
    await service.pauseDownloadGallery(task(21));
    expect(bodyRebuilds, greaterThan(0));
    expect(logic.state.currentGalleryObjects, isEmpty);
    expect(logic.state.selectedGids, isEmpty);
    expect(await logic.applyBatchAction(oldPause), GalleryBatchResult.stale);

    logic.setStatusFilter(DownloadStatus.paused);
    logic.selectAllItem();
    expect(logic.state.selectedGids, {21, 22});
    logic.backGroup();
    expect(logic.state.selectedGids, isEmpty);
    logic.enterGroup(groupA);
    logic.selectAllItem();
    expect(logic.state.selectedGids, {11});
    final scopeRevision = logic.galleryScopeRevision;
    logic.leaveDownloadScope();
    expect(logic.galleryScopeRevision, greaterThan(scopeRevision));
    expect(logic.state.selectedGids, isEmpty);
  });

  test('legacy SQLite rows distinguish physical page zero, absence, and malformed values', () async {
    const stamp = '2023-02-05 03:04:05.123';
    final values = {
      12: '0',
      30: '0',
      31: '9',
      32: '9bad',
      33: 'bad',
      34: '10',
      35: '-1',
      36: '9\n',
      37: '0x9',
      38: '',
      39: '9999999999999999999999999',
    };
    for (final MapEntry(key: gid, value: value) in values.entries) {
      await appDb.customStatement('INSERT INTO local_config VALUES (?, ?, ?, ?)', [ConfigEnum.readIndexRecord.key, '$gid', value, stamp]);
    }
    await appDb.customStatement("INSERT INTO local_config VALUES ('readIndexRecord', '40', x'39', ?)", [stamp]);
    final progress = await readProgressService.getGalleryReadProgress({12: 1, 13: 1, for (var gid = 30; gid <= 40; gid++) gid: 10, 41: 0});
    expect(progress[12], (status: GalleryReadStatus.lastPage, pageIndex: 0));
    expect(progress[13], (status: GalleryReadStatus.noRecord, pageIndex: null));
    expect(progress[30], (status: GalleryReadStatus.inProgress, pageIndex: 0));
    expect(progress[31], (status: GalleryReadStatus.lastPage, pageIndex: 9));
    expect([for (var gid = 32; gid <= 41; gid++) progress[gid]?.status], everyElement(GalleryReadStatus.unknown));
    final unchanged = await localConfigService.readWithAllSubKeys(configKey: ConfigEnum.readIndexRecord);
    expect(unchanged.length, values.length + 1);
    expect(unchanged.map((row) => row.utime), everyElement(stamp));
    expect(unchanged.singleWhere((row) => row.subConfigKey == '32').value, '9bad');
  });

  test('reading filter intersects download status and group, and responds to saved changes and reset', () async {
    final list = Get.put(GalleryListDownloadPageLogic());
    final grid = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    await list.state.displayGroupsCompleter.future;
    for (final gid in [11, 12, 21]) {
      await readProgressService.updateReadProgress('$gid', 0);
    }
    await list.refreshGalleryReadProgress();
    await grid.refreshGalleryReadProgress();
    expect(list.filteredGalleries.map((g) => g.gid), unorderedEquals([11, 12, 21, 22]));
    expect(list.galleryReadProgress(task(11)), isNull);

    list.setReadStatusFilter(GalleryReadStatus.lastPage);
    grid.setReadStatusFilter(GalleryReadStatus.lastPage);
    expect(list.filteredGalleriesInGroup(groupB), isEmpty);
    expect(grid.state.currentGalleryObjects.single.gid, 12);
    expect(grid.state.galleryObjectsWithGroup(groupB), isEmpty);
    list.setStatusFilter(DownloadStatus.paused);
    expect(list.filteredGalleries, isEmpty);
    list.setStatusFilter(DownloadStatus.downloaded);
    expect(list.filteredGalleries.single.gid, 12);

    list.setBatchGroup(groupA);
    list.enterSelectMode();
    await list.selectAllItem();
    expect(list.state.selectedGids, {12});
    final confirmation = list.captureBatchAction(GalleryBatchAction.changeGroup)!;
    await readProgressService.deleteReadProgress('12');
    expect(list.filteredGalleries, isEmpty);
    expect(list.state.selectedGids, isEmpty);
    expect(grid.state.currentGalleryObjects, isEmpty);
    expect(await list.applyBatchAction(confirmation, newGroup: groupB), GalleryBatchResult.stale);
    expect(task(12).group, groupA);

    list.setReadStatusFilter(GalleryReadStatus.noRecord);
    expect(list.filteredGalleries.single.gid, 12);
    await localConfigService.batchWrite([
      LocalConfigCompanion(configKey: Value(ConfigEnum.readIndexRecord.key), subConfigKey: const Value('12'), value: const Value('0bad')),
    ]);
    expect(list.filteredGalleries, isEmpty);
    expect(list.galleryReadProgress(task(12))?.status, GalleryReadStatus.unknown);
  });

  test('a second connection changing progress invalidates the whole confirmation without touching files or timestamps', () async {
    final grid = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    await readProgressService.updateReadProgress('12', 0);
    grid.setReadStatusFilter(GalleryReadStatus.lastPage);
    grid.enterSelectMode();
    grid.selectAllItem();
    final file = writePage(12, [12]);
    final confirmation = grid.captureBatchAction(GalleryBatchAction.delete)!;
    expect(confirmation.count, 1);
    final other = sqlite3.open(path.join(root.path, 'db.sqlite'));
    addTearDown(other.dispose);
    other.execute("UPDATE local_config SET value = '0bad', utime = 'other' WHERE config_key = 'readIndexRecord' AND sub_config_key = '12'");
    expect(grid.state.selectedGids, {12});
    expect(await grid.applyBatchAction(confirmation), GalleryBatchResult.stale);
    expect(grid.galleryReadProgress(task(12))?.status, GalleryReadStatus.unknown);
    expect(grid.state.selectedGids, isEmpty);
    expect((await GalleryDao.selectGallery(12))?.groupName, groupA);
    expect(file.readAsBytesSync(), [12]);
    final saved = other.select("SELECT value, utime FROM local_config WHERE config_key = 'readIndexRecord' AND sub_config_key = '12'").single;
    expect(saved['value'], '0bad');
    expect(saved['utime'], 'other');
  });

  test('a completed book leaves the reading filter when one page is requeued', () async {
    final grid = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    await readProgressService.updateReadProgress('12', 0);
    grid.setReadStatusFilter(GalleryReadStatus.lastPage);
    grid.enterSelectMode();
    grid.selectAllItem();
    expect(grid.state.selectedGids, {12});

    await GalleryImageDao.insertImage(ImageData(
      gid: 12,
      url: 'https://example.invalid/01.jpg',
      serialNo: 0,
      path: writePage(12, [12]).path,
      imageHash: '',
      downloadStatusIndex: DownloadStatus.downloaded.index,
    ));
    await service.reDownloadImage(12, 0);
    expect(task(12).downloadProgress.downloadStatus, DownloadStatus.downloading);
    expect(grid.galleryReadProgress(task(12)), isNull);
    expect(grid.state.currentGalleryObjects, isEmpty);
    expect(grid.state.selectedGids, isEmpty);
    grid.setReadStatusFilter(null);
    expect(grid.state.currentGalleryObjects.map((gallery) => gallery.gid), unorderedEquals([11, 12]));
  });

  test('resume, re-entry and close refresh the same persisted position', () async {
    final grid = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    await grid.refreshGalleryReadProgress();
    final gallery = task(12);
    expect(grid.galleryReadProgress(gallery)?.status, GalleryReadStatus.noRecord);
    final other = sqlite3.open(path.join(root.path, 'db.sqlite'));
    addTearDown(other.dispose);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    other.execute("INSERT INTO local_config VALUES ('readIndexRecord', '12', '0', 'other')");
    final resumed = Completer<void>();
    final stopWatching = grid.addListenerId('${grid.itemCardId}::12', () {
      if (!resumed.isCompleted) {
        resumed.complete();
      }
    });
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await resumed.future.timeout(const Duration(seconds: 5));
    stopWatching();
    expect(grid.galleryReadProgress(gallery)?.status, GalleryReadStatus.lastPage);

    grid.leaveDownloadScope();
    expect(grid.galleryReadProgress(gallery), isNull);
    other.execute("DELETE FROM local_config WHERE config_key = 'readIndexRecord' AND sub_config_key = '12'");
    grid.enterDownloadScope();
    await grid.refreshGalleryReadProgress();
    expect(grid.galleryReadProgress(gallery)?.status, GalleryReadStatus.noRecord);

    final reading = grid.refreshGalleryReadProgress();
    await Future<void>.value();
    await Get.delete<GalleryGridDownloadPageLogic>(force: true);
    await reading;
    expect(grid.galleryReadProgress(gallery), isNull);
  });

  test('a failed SQLite progress refresh logs the error and marks completed books unknown until recovery', () async {
    final grid = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    final gallery = task(12);
    await readProgressService.updateReadProgress('12', 0);
    await grid.refreshGalleryReadProgress();
    grid.setReadStatusFilter(GalleryReadStatus.lastPage);
    grid.enterSelectMode();
    grid.selectAllItem();
    expect(grid.state.selectedGids, {12});

    final previousLog = log;
    final realLog = log = LogService();
    final logged = Completer<LogEvent>();
    void recordLog(LogEvent event) {
      if (event.level == Level.error && event.message == 'Read downloaded gallery progress' && !logged.isCompleted) {
        logged.complete(event);
      }
    }

    Logger.addLogListener(recordLog);
    addTearDown(() async {
      Logger.removeLogListener(recordLog);
      log = previousLog;
      if (realLog.logDirPath != null) {
        await realLog.clear();
      }
    });

    await withProgressTableUnavailable(grid.refreshGalleryReadProgress);
    final event = await logged.future.timeout(const Duration(seconds: 5));
    expect(event.error, isA<SqliteException>().having((error) => error.message, 'message', contains('no such table: local_config')));
    expect(event.stackTrace, isNotNull);
    expect(grid.galleryReadProgress(gallery), (status: GalleryReadStatus.unknown, pageIndex: null));
    expect(grid.galleryReadProgress(task(11)), isNull);
    expect(grid.state.currentGalleryObjects, isEmpty);
    expect(grid.state.selectedGids, isEmpty);
    grid.setReadStatusFilter(GalleryReadStatus.noRecord);
    expect(grid.state.currentGalleryObjects, isEmpty);
    grid.setReadStatusFilter(null);
    expect(grid.state.currentGalleryObjects, contains(gallery));

    await grid.refreshGalleryReadProgress();
    expect(grid.galleryReadProgress(gallery), (status: GalleryReadStatus.lastPage, pageIndex: 0));
  });

  test('a failed progress query from a departed scope is discarded before querying on re-entry', () async {
    final previousConfig = localConfigService;
    final config = _HeldProgressFailureConfig();
    localConfigService = config;
    addTearDown(() => localConfigService = previousConfig);
    final recordingLog = log = _RecordingLog();
    final grid = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    final gallery = task(12);
    await readProgressService.updateReadProgress('12', 0);
    await grid.refreshGalleryReadProgress();

    Future<void>? reading;
    try {
      await withProgressTableUnavailable(() async {
        reading = grid.refreshGalleryReadProgress();
        await config.failureCaught.future;
        grid.leaveDownloadScope();
        expect(grid.galleryReadProgress(gallery), isNull);
      });
      grid.enterDownloadScope();
    } finally {
      config.releaseFailure.complete();
      await reading;
    }

    expect(recordingLog.errors, isEmpty);
    expect(grid.galleryReadProgress(gallery), (status: GalleryReadStatus.lastPage, pageIndex: 0));
  });

  test('ordinary download resumes the last saved original page and then an earlier page', () async {
    final row = _gallery(40, groupA, DownloadStatus.downloaded).copyWith(pageCount: 10);
    await GalleryDao.insertGalleryIfAbsent(row);
    // The selection fixture activates gid 21. Keep the reopened queue from
    // resuming that unrelated download with its real executor.
    await service.pauseDownloadGallery(task(21));
    final restarted = GalleryDownloadService();
    addTearDown(restarted.shutdown);
    await restarted.doInitBean();
    final gallery = restarted.galleryDownloadInfos[40]!;

    await readProgressService.updateReadProgress('40', 9);
    expect((await buildDownloadedGalleryReadPageInfo(gallery)).initialIndex, 9);
    await readProgressService.updateReadProgress('40', 2);
    expect((await buildDownloadedGalleryReadPageInfo(gallery)).initialIndex, 2);
    await readProgressService.deleteReadProgress('40');
    expect((await buildDownloadedGalleryReadPageInfo(gallery)).initialIndex, 0);
    await GalleryDao.deleteGallery(40);
  });

  test('unfiltered status notifications refresh batch actions even when selection stays the same', () async {
    final logic = _BatchGroupTrackingGridLogic();
    Get.put<GalleryGridDownloadPageLogic>(logic).enterGroup(groupB);
    logic.enterSelectMode();
    int refreshes = 0;
    final removeListener = logic.addListenerId(logic.bottomAppbarId, () => refreshes++);
    addTearDown(removeListener);

    await service.pauseDownloadGallery(task(21));
    expect(logic.state.selectedGids, isEmpty);
    expect(logic.batchGroupReads, 0);
    expect(refreshes, 1);

    logic.selectAllItem();
    final selected = logic.state.selectedGids;
    expect(selected, {21, 22});
    expect(logic.canBatchAction(GalleryBatchAction.pause), isFalse);
    refreshes = 0;

    await service.resumeDownloadGallery(task(21));
    expect(logic.state.selectedGids, same(selected));
    expect(logic.canBatchAction(GalleryBatchAction.pause), isTrue);
    expect(refreshes, 1);
  });

  test('confirmed pause only acts on running books in the selected folder', () async {
    await service.resumeDownloadGallery(task(11));
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.selectAllItem();
    final snapshot = logic.captureBatchAction(GalleryBatchAction.pause)!;
    expect(snapshot.count, 1);
    expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.applied);
    expect(task(11).downloadProgress.downloadStatus, DownloadStatus.paused);
    expect(task(12).downloadProgress.downloadStatus, DownloadStatus.downloaded);
    expect(task(21).downloadProgress.downloadStatus, DownloadStatus.downloading);
  });

  test('batch counts follow eligibility and confirmed deletion removes only those local files', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.selectAllItem();
    expect(logic.state.selectedGids, {11, 12});
    expect(logic.captureBatchAction(GalleryBatchAction.resume)?.count, 1);
    expect(logic.captureBatchAction(GalleryBatchAction.pause), isNull);
    expect(logic.captureBatchAction(GalleryBatchAction.delete)?.count, 2);

    logic.setStatusFilter(DownloadStatus.paused);
    expect(logic.state.selectedGids, isEmpty);
    logic.selectAllItem();
    final pages = {
      for (final gid in [11, 12, 22]) gid: localPage(gid)
    };
    for (final file in pages.values) {
      await file.create(recursive: true);
      await file.writeAsBytes([1, 2, 3]);
    }

    // Dismissing the first confirmation leaves the selection and files in place.
    expect(logic.captureBatchAction(GalleryBatchAction.delete)?.count, 1);
    expect(logic.state.selectedGids, {11});
    expect(await pages[11]!.exists(), isTrue);
    final confirmed = logic.captureBatchAction(GalleryBatchAction.delete)!;
    expect(await logic.applyBatchAction(confirmed), GalleryBatchResult.applied);
    expect(await logic.applyBatchAction(confirmed), GalleryBatchResult.stale);
    expect(await pages[11]!.exists(), isFalse);
    expect(await pages[12]!.exists(), isTrue);
    expect(await pages[22]!.exists(), isTrue);
    expect(service.containGallery(11), isFalse);

    await service.deleteGallery(task(12), deleteImages: false);
    expect(await pages[12]!.exists(), isTrue);
  });

  test('a pending move makes the whole batch stale before any item is deleted', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.selectAllItem();
    final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    final moving = service.updateGroup(task(11), groupB);
    expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.stale);
    expect(await moving, isTrue);
    expect(task(11).group, groupB);
    expect(service.containGallery(12), isTrue);
  });

  test('a confirmed group move handles every selected task and leaves the other group in place', () async {
    const String destination = 'Group C';
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.selectAllItem();
    final snapshot = logic.captureBatchAction(GalleryBatchAction.changeGroup)!;
    expect(snapshot.count, 2);
    expect(snapshot.group, groupA);
    expect(await logic.applyBatchAction(snapshot, newGroup: destination), GalleryBatchResult.applied);
    expect(service.galleriesWithGroup(destination).map((gallery) => gallery.gid), unorderedEquals([11, 12]));
    expect(service.galleriesWithGroup(groupB).map((gallery) => gallery.gid), unorderedEquals([21, 22]));
  });

  test('a changed update dependency requires a fresh deletion confirmation', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.selectAllItem();
    final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    expect(snapshot.hasUpdatingDependent, isTrue);
    await service.deleteGallery(task(21), deleteImages: false);
    expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.stale);
    expect(logic.captureBatchAction(GalleryBatchAction.delete)?.hasUpdatingDependent, isFalse);
    expect(logic.state.selectedGids, {11, 12});
  });

  test('a global status change already in progress invalidates the old local batch', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupB);
    logic.enterSelectMode();
    logic.selectAllItem();
    final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    final pausing = service.pauseAllDownloadGallery();
    expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.stale);
    await pausing;
    expect(task(21).downloadProgress.downloadStatus, DownloadStatus.paused);
    expect(task(22).downloadProgress.downloadStatus, DownloadStatus.paused);
  });

  test('a task re-created with the same gid cannot inherit a delete confirmation', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.selectAllItem();
    final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    final GalleryDownloadInfo original = task(11);
    final File file = localPage(11);
    await file.create(recursive: true);
    await file.writeAsBytes([1, 2, 3]);
    final File metadata = File(path.join(file.parent.path, GalleryDownloadService.metadataFileName));
    await metadata.writeAsString(jsonEncode({'gallery': original.toGalleryDownloadedData().toJson(), 'images': '[null]'}));

    await service.deleteGallery(original, deleteImages: false);
    expect(await service.restoreTasks(), 1);
    expect(identical(task(11), original), isFalse);
    expect(task(11).downloadProgress.downloadStatus, DownloadStatus.paused);
    expect(logic.state.selectedGids, {12});
    expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.stale);
    expect(file.existsSync(), isTrue);
    expect(service.containGallery(12), isTrue);
  });

  for (final destination in [groupA, groupB]) {
    test('a second connection restoring gid 11 into $destination invalidates the whole batch', () async {
      final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
      logic.enterSelectMode();
      logic.toggleSelectItem(12); // An unchanged target comes first.
      logic.toggleSelectItem(11);
      final unchanged = writePage(12, [12]);
      final replaced = writePage(11, [11]);
      final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
      expect(snapshot.count, 2);
      final original = await GalleryDao.selectGallery(11);

      await withSecondQueue((queue) async {
        await queue.deleteGallery(queue.galleryDownloadInfos[11]!, deleteImages: false);
        expect(replaced.readAsBytesSync(), [11]);
        final saved = original!.copyWith(groupName: destination);
        File(path.join(replaced.parent.path, GalleryDownloadService.metadataFileName))
            .writeAsStringSync(jsonEncode({'gallery': saved.toJson(), 'images': '[null]', 'tagRefreshTime': saved.tagRefreshTime}));
        expect(await queue.restoreTasks(), 1);
        replaced.writeAsBytesSync([111]);
      });

      expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.stale);
      expect(await GalleryDao.selectGallery(11), original!.copyWith(groupName: destination));
      expect(await GalleryDao.selectGallery(12), isNotNull);
      expect(replaced.readAsBytesSync(), [111]);
      expect(unchanged.readAsBytesSync(), [12]);
      expect(logic.state.selectedGids, {11, 12});
    });
  }

  test('moving a confirmed target on another connection, even back, makes the confirmation stale', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.toggleSelectItem(11);
    final page = writePage(11, [11]);
    final confirmed = logic.captureBatchAction(GalleryBatchAction.delete)!;

    await withSecondQueue((queue) => queue.updateGroup(queue.galleryDownloadInfos[11]!, groupB));
    expect(await logic.applyBatchAction(confirmed), GalleryBatchResult.stale);
    expect((await GalleryDao.selectGallery(11))!.groupName, groupB);
    expect(page.readAsBytesSync(), [11]);
    await withSecondQueue((queue) => queue.updateGroup(queue.galleryDownloadInfos[11]!, groupA));

    expect(await logic.applyBatchAction(confirmed), GalleryBatchResult.stale);
    final fresh = logic.captureBatchAction(GalleryBatchAction.delete)!;
    expect(await logic.applyBatchAction(fresh), GalleryBatchResult.applied);
    expect(await GalleryDao.selectGallery(11), isNull);
    expect(page.existsSync(), isFalse);
  });

  test('page writes on another connection leave a confirmation valid', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.toggleSelectItem(11);
    final page = writePage(11, [11]);
    final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    await withSecondQueue((_) async {
      await GalleryImageDao.insertImage(ImageData(
        gid: 11,
        url: 'https://example.invalid/01.jpg',
        serialNo: 0,
        path: page.path,
        imageHash: 'changed',
        downloadStatusIndex: DownloadStatus.downloaded.index,
      ));
    });
    expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.applied);
    expect(await GalleryImageDao.selectImagesByGalleryId(11), isEmpty);
    expect(page.existsSync(), isFalse);
  });

  test('SQLite commit failure restores the staged gallery directories and every row', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.selectAllItem();
    final first = writePage(11, [11]);
    final second = writePage(12, [12]);
    final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    await appDb.customStatement('PRAGMA foreign_keys = ON');
    await appDb.customStatement('''
      CREATE TABLE late_delete_failure (
        gid INTEGER REFERENCES gallery_downloaded_v2(gid) DEFERRABLE INITIALLY DEFERRED
      )
    ''');
    await appDb.customStatement('INSERT INTO late_delete_failure VALUES (12)');
    addTearDown(() => appDb.customStatement('DROP TABLE IF EXISTS late_delete_failure'));

    await expectLater(logic.applyBatchAction(snapshot), throwsA(isA<SqliteException>()));
    expect(await GalleryDao.selectGallery(11), isNotNull);
    expect(await GalleryDao.selectGallery(12), isNotNull);
    expect(first.readAsBytesSync(), [11]);
    expect(second.readAsBytesSync(), [12]);
    expect(
      first.parent.parent.listSync().whereType<Directory>().map((entry) => path.basename(entry.path)),
      unorderedEquals(['11 - Test gallery 11', '12 - Test gallery 12']),
    );
    expect(logic.state.selectedGids, {11, 12});
  });

  test('successful deletion only cleans the staged path if another connection immediately recreates the original', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.toggleSelectItem(11);
    final page = writePage(11, [11]);
    final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    final otherDb = sqlite3.open(path.join(root.path, 'db.sqlite'));
    addTearDown(otherDb.dispose);
    otherDb.execute('CREATE TEMP TABLE replacement AS SELECT * FROM gallery_downloaded_v2 WHERE gid = 11');
    bool recreated = false;
    final removeListener = service.addListenerId(service.galleryQueueChangedId, () {
      if (service.containGallery(11) || recreated) {
        return;
      }
      expect(page.existsSync(), isFalse);
      otherDb.execute('INSERT INTO gallery_downloaded_v2 SELECT * FROM replacement');
      page.createSync(recursive: true);
      page.writeAsBytesSync([111]);
      recreated = true;
    });
    addTearDown(removeListener);

    expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.applied);
    expect(recreated, isTrue);
    expect(await GalleryDao.selectGallery(11), isNotNull);
    expect(page.readAsBytesSync(), [111]);
    expect(page.parent.parent.listSync().where((entry) => path.basename(entry.path).startsWith('.jhentai-delete-')), isEmpty);
  });

  for (final replaceRoot in [false, true]) {
    test('a replacement ${replaceRoot ? 'download root' : 'gallery directory'} at the confirmed path is stale', () async {
      final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
      logic.enterSelectMode();
      logic.toggleSelectItem(11);
      final oldPage = writePage(11, [11]);
      final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
      final source = replaceRoot ? oldPage.parent.parent : oldPage.parent;
      final moved = await source.rename(path.join(root.path, 'original'));
      final newPage = writePage(11, [111]);

      expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.stale);
      expect(await GalleryDao.selectGallery(11), isNotNull);
      expect(newPage.readAsBytesSync(), [111]);
      expect(moved.listSync(recursive: true).whereType<File>().singleWhere((file) => path.basename(file.path) == '0.jpg').readAsBytesSync(), [11]);
    }, skip: !Platform.isMacOS);
  }

  test('a gallery directory first created during confirmation is stale', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.toggleSelectItem(11);
    writePage(12, [12]); // The root already exists.
    final snapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    final page = writePage(11, [111]);

    expect(await logic.applyBatchAction(snapshot), GalleryBatchResult.stale);
    expect(await GalleryDao.selectGallery(11), isNotNull);
    expect(page.readAsBytesSync(), [111]);
  });

  test('returning to the same status or group still requires fresh confirmation', () async {
    final logic = Get.put(GalleryGridDownloadPageLogic())..enterGroup(groupA);
    logic.enterSelectMode();
    logic.selectAllItem();
    final GalleryDownloadInfo gallery = task(11);
    final statusSnapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    await service.resumeDownloadGallery(gallery);
    await service.pauseDownloadGallery(gallery);
    expect(logic.state.selectedGids, {11, 12});
    expect(await logic.applyBatchAction(statusSnapshot), GalleryBatchResult.stale);

    final groupSnapshot = logic.captureBatchAction(GalleryBatchAction.delete)!;
    gallery.group = groupB;
    gallery.group = groupA;
    expect(await logic.applyBatchAction(groupSnapshot), GalleryBatchResult.stale);
    expect(service.containGallery(11), isTrue);
    expect(service.containGallery(12), isTrue);
  });

  test('the legacy list keeps expanded-group selection on other platforms', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final logic = Get.put(GalleryListDownloadPageLogic());
    await logic.state.displayGroupsCompleter.future;
    logic.setStatusFilter(DownloadStatus.paused);
    expect(logic.statusFilter, isNull);
    logic.enterSelectMode();
    await logic.selectAllItem();
    expect(logic.state.selectedGids, {11, 12, 21, 22});
  });
}

GalleryDownloadedData _gallery(int gid, String group, DownloadStatus status) => GalleryDownloadedData(
      gid: gid,
      token: '0123456789',
      title: 'Test gallery $gid',
      sanitizedTitle: 'Test gallery $gid',
      category: 'Manga',
      galleryUrl: 'https://e-hentai.org/g/$gid/0123456789/',
      oldVersionGalleryUrl: gid == 21 ? 'https://e-hentai.org/g/12/0123456789/' : null,
      pageCount: 1,
      publishTime: '2026-01-01 10:00',
      downloadStatusIndex: status.index,
      insertTime: '2026-01-01 11:00:00.000',
      downloadOriginalImage: false,
      priority: 4,
      sortOrder: gid,
      groupName: group,
      tags: '',
      tagRefreshTime: '2026-01-01 11:00:00.000',
    );

class _BatchGroupTrackingGridLogic extends GalleryGridDownloadPageLogic {
  int batchGroupReads = 0;

  @override
  String? get batchGroup {
    batchGroupReads++;
    return super.batchGroup;
  }
}

class _OfflineExecutor implements EHExecutor {
  @override
  Future<R> scheduleTask<R>(int priority, AsyncTask<R> task) => Completer<R>().future;

  @override
  void cancelTask(AsyncTask task) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}

class _RecordingLog extends _SilentLog {
  final errors = <Object>[];

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => errors.add(msg);
}

class _HeldProgressFailureConfig extends LocalConfigService {
  final failureCaught = Completer<void>();
  final releaseFailure = Completer<void>();

  @override
  Future<Map<String, String>> readValues(AppDb db, ConfigEnum configKey, Iterable<String> subConfigKeys) async {
    try {
      return await super.readValues(db, configKey, subConfigKeys);
    } on SqliteException {
      if (!failureCaught.isCompleted) {
        failureCaught.complete();
        await releaseFailure.future;
      }
      rethrow;
    }
  }
}
