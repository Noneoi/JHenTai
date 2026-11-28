import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:executor/executor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/pages/download/grid/gallery/gallery_grid_download_page_logic.dart';
import 'package:jhentai/src/pages/download/list/gallery/gallery_list_download_page_logic.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_selection.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:path/path.dart' as path;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GalleryDownloadService service;
  late Directory root;
  const String groupA = 'Group A';
  const String groupB = 'Group B';

  GalleryDownloadInfo task(int gid) => service.galleryDownloadInfos[gid]!;

  File localPage(int gid) => File(path.join(DownloadPathResolver.computeGalleryDownloadAbsolutePath(task(gid).toGalleryDownloadedData()), '0.jpg'));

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
    );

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
