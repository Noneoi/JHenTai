import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale, instantiateImageCodec;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:extended_image/extended_image.dart' show cacheImageFolderName, getCachedImageFile, keyToMd5;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Value;
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_download_batch_dao.dart';
import 'package:jhentai/src/database/dao/gallery_image_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/gallery_download/mac_download_notification_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:path/path.dart' as path;
// The path provider package delegates to this interface.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'fixtures/gallery_selection.dart' show selectionGallery, selectionMetadata;
import 'fixtures/linked_gallery_pages.dart';

final _pagePng = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGOY/B8AAigBk9fAOzkAAAAASUVORK5CYII=');
final _bluePng = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQ8r34HwAENQJI6uOmaAAAAABJRU5ErkJggg==');
const _wait = Duration(seconds: 8);
const _quotaExceeded = 'You have reached the image limit, and do not have sufficient GP to buy a download quota.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late _DownloadFixture fixture;
  setUp(() async {
    fixture = await _DownloadFixture.create();
    addTearDown(fixture.close);
  });

  for (final limit in [1, 2]) {
    test('gallery limit $limit leaves image concurrency independent and admits the next gallery on completion', () async {
      downloadSetting.activeGalleryLimit.value = limit;
      downloadSetting.downloadTaskConcurrency.value = 4;
      final holds = <int, List<_HeldResponse>>{};
      for (final gid in [10, 20, 30, 40]) {
        holds[gid] = await fixture.holdGallery(gid, 2, status: gid == 40 ? DownloadStatus.paused : DownloadStatus.downloading);
      }
      final outcomes = <GalleryDownloadTerminalEvent>[];
      addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);

      await fixture.start();
      await Future.wait([
        for (final hold in holds[10]!) hold.arrived.future,
        if (limit == 2)
          for (final hold in holds[20]!) hold.arrived.future
      ]).timeout(_wait);
      expect(fixture.activity(10), GalleryDownloadActivity.active);
      expect(fixture.activity(20), limit == 2 ? GalleryDownloadActivity.active : GalleryDownloadActivity.waiting);
      expect(fixture.activity(30), GalleryDownloadActivity.waiting);
      expect(fixture.activity(40), GalleryDownloadActivity.paused);
      expect(fixture.network.activeGalleryTransfers, limit == 1 ? {10: 2} : {10: 2, 20: 2});

      for (final hold in holds[10]!) {
        hold.finish();
      }
      await Future.wait(holds[limit == 1 ? 20 : 30]!.map((hold) => hold.arrived.future)).timeout(_wait);
      expect(fixture.activity(10), GalleryDownloadActivity.completed);
      expect(fixture.activity(40), GalleryDownloadActivity.paused);
      expect((await GalleryDao.selectGallery(10))!.downloadStatusIndex, DownloadStatus.downloaded.index);
      expect(outcomes, [(gid: 10, taskId: fixture.service.galleryDownloadInfos[10]!.taskId, attempt: 0, result: GalleryDownloadTerminalResult.completed)]);
      expect(fixture.network.maxActiveGalleryTransfers, limit);
    });
  }

  test('a lower limit drains running transfers, then uses the saved order and priority for admission', () async {
    downloadSetting.activeGalleryLimit.value = 2;
    downloadSetting.downloadTaskConcurrency.value = 3;
    final first = await fixture.holdGallery(10, 2, priority: 2);
    final draining = await fixture.holdGallery(20, 2, sortOrder: 1);
    final reprioritized = await fixture.holdGallery(30, 2, sortOrder: 2);
    final reordered = await fixture.holdGallery(40, 2, sortOrder: 3);
    final last = await fixture.holdGallery(50, 2, sortOrder: 4);
    await fixture.start();
    await Future.wait([for (final hold in first) hold.arrived.future, draining.first.arrived.future]).timeout(_wait);
    expect(fixture.network.activeGalleryTransfers, {10: 2, 20: 1});

    await downloadSetting.saveActiveGalleryLimit(1);
    expect(fixture.activity(20), GalleryDownloadActivity.active);
    draining.first.finish();
    await _until(() => fixture.activity(20) == GalleryDownloadActivity.waiting);
    expect((await GalleryImageDao.selectImagesByGalleryId(20)).first.downloadStatusIndex, DownloadStatus.downloaded.index);
    expect(draining.last.arrived.isCompleted, isFalse);
    expect(fixture.network.activeGalleryTransfers, {10: 2});

    final gallery20 = fixture.service.galleryDownloadInfos[20]!;
    expect(await fixture.service.retryIncompletePage(gallery20, 1), DownloadPageRetryResult.queued);
    expect(await fixture.service.retryIncompletePage(gallery20, 1), DownloadPageRetryResult.alreadyQueued);
    expect(fixture.service.isPageRetryInProgress(gallery20, 1), isTrue);
    final gallery40 = fixture.service.galleryDownloadInfos[40]!..sortOrder = 0;
    await fixture.service.updateGalleryOrder([gallery40]);
    for (final hold in first) {
      hold.finish();
    }
    await Future.wait(reordered.map((hold) => hold.arrived.future)).timeout(_wait);
    expect(fixture.activity(20), GalleryDownloadActivity.waiting);
    expect(fixture.network.activeGalleryTransfers, {40: 2});

    await fixture.service.assignPriority(fixture.service.galleryDownloadInfos[30]!, 1);
    await downloadSetting.saveActiveGalleryLimit(2);
    await reprioritized.first.arrived.future.timeout(_wait);
    expect(fixture.activity(20), GalleryDownloadActivity.waiting);
    expect(fixture.network.activeGalleryTransfers, {40: 2, 30: 1});
    expect(last.first.arrived.isCompleted, isFalse);

    await fixture.service.pauseDownloadGalleryByGid(40);
    await draining.last.arrived.future.timeout(_wait);
    expect(fixture.activity(50), GalleryDownloadActivity.waiting);
    await downloadSetting.saveActiveGalleryLimit(null);
    expect(fixture.activity(50), GalleryDownloadActivity.active);
    draining.last.finish();
    await _until(() => fixture.activity(20) == GalleryDownloadActivity.completed);
    expect(fixture.service.isPageRetryInProgress(gallery20, 1), isFalse);
    expect(fixture.network.requests.where((request) => request.startsWith('/queue/20/')), ['/queue/20/0.jpg', '/queue/20/1.jpg']);
    await last.first.arrived.future.timeout(_wait);
  });

  test('a draining gallery defers a fresh transfer attempt after a partial timeout', () async {
    await downloadSetting.saveActiveGalleryLimit(1);
    final first = await fixture.holdGallery(10, 1, priority: 2);
    final second = await fixture.insertGallery(20, 1);
    await fixture.addImage(second, 0, '/queue/20/0.jpg');
    final partial = fixture.network.hold('/queue/20/0.jpg', [1, 2, 3], sendFirstByte: true, ignoreCancellation: true);
    final recovered = fixture.network.hold('/queue/20/0.jpg', _pagePng);
    await fixture.start();
    await first.single.arrived.future.timeout(_wait);
    fixture.network._client.options.receiveTimeout = const Duration(milliseconds: 500);
    await downloadSetting.saveActiveGalleryLimit(2);
    await partial.writing.future.timeout(_wait);
    await downloadSetting.saveActiveGalleryLimit(1);
    expect(partial.token?.isCancelled, isFalse);
    await _until(() => fixture.activity(20) == GalleryDownloadActivity.waiting);
    expect(recovered.arrived.isCompleted, isFalse);
    expect(fixture.page(second, 0).existsSync(), isFalse);
    first.single.finish();
    await recovered.arrived.future.timeout(_wait);
    recovered.finish();
    await _until(() => fixture.activity(20) == GalleryDownloadActivity.completed);
    expect(await fixture.page(second, 0).readAsBytes(), _pagePng);
  });

  test('lowering the limit parks admitted galleries with no started work until transfers drain', () async {
    downloadSetting.activeGalleryLimit.value = 2;
    downloadSetting.downloadTaskConcurrency.value = 2;
    final first = await fixture.holdGallery(10, 3);
    await fixture.start();
    await Future.wait([first[0].arrived.future, first[1].arrived.future]).timeout(_wait);
    final higher = await fixture.enqueueWithHeldPages(20, priority: 1);
    expect(fixture.activity(20), GalleryDownloadActivity.active);

    await downloadSetting.saveActiveGalleryLimit(1);
    expect(fixture.activity(20), GalleryDownloadActivity.waiting);
    first[0].finish();
    await _until(() => fixture.service.galleryDownloadInfos[10]!.downloadProgress.curCount == 1);
    expect(fixture.network.comicRequests, isNot(contains(20)));
    expect(fixture.network.activeGalleryTransfers, {10: 1});

    first[1].finish();
    await Future.wait(higher.map((hold) => hold.arrived.future)).timeout(_wait);
    expect(fixture.activity(10), GalleryDownloadActivity.waiting);
    expect(first[2].arrived.isCompleted, isFalse);
    expect(fixture.network.maxActiveGalleryTransfers, 1);
  });

  test('ordinary enqueues wait before requesting details and rebuild behind eligible galleries', () async {
    downloadSetting.activeGalleryLimit.value = 1;
    final first = await fixture.holdGallery(10, 2, priority: 2);
    final followUp = await fixture.holdGallery(20, 2, priority: 3);
    await fixture.start();
    await first.first.arrived.future.timeout(_wait);
    final pending = await fixture.enqueueWithHeldPages(30);
    expect(fixture.activity(30), GalleryDownloadActivity.waiting);
    expect(fixture.service.executor.waitingCount, 0);
    expect(fixture.network.comicRequests, isNot(contains(30)));
    final before = (await GalleryDao.selectQueueEntries(appDb, gids: [10])).single;

    await fixture.service.reDownloadGalleryByGid(10);
    final after = (await GalleryDao.selectQueueEntries(appDb, gids: [10])).single;
    expect(after.taskId, isNot(before.taskId));
    // The new task keeps its priority. It is not an old task that reappeared.
    expect(after.gallery.priority, 2);
    await Future.wait(followUp.map((hold) => hold.arrived.future)).timeout(_wait);
    expect(fixture.activity(10), GalleryDownloadActivity.waiting);
    await fixture.service.deleteGalleryByGid(10);
    expect(fixture.activity(10), isNull);
    expect(fixture.activity(30), GalleryDownloadActivity.waiting);
    expect(fixture.network.comicRequests, isNot(contains(30)));
    await fixture.service.deleteGalleryByGid(20);
    await Future.wait(pending.map((hold) => hold.arrived.future)).timeout(_wait);
    expect(fixture.network.comicRequests, contains(30));
  });

  test('restart restores the saved limit and task identity, and bulk pause includes waiting galleries', () async {
    downloadSetting.downloadTaskConcurrency.value = 4;
    await downloadSetting.saveActiveGalleryLimit(1);
    final first = await fixture.holdGallery(10, 2);
    final second = await fixture.holdGallery(20, 2);
    await fixture.holdGallery(30, 2, status: DownloadStatus.paused);
    await fixture.start();
    await Future.wait(first.map((hold) => hold.arrived.future)).timeout(_wait);
    final identities = {for (final entry in await GalleryDao.selectQueueEntries(appDb)) entry.gallery.gid: entry.taskId};
    final firstRun = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(firstRun.add).cancel);
    final restartedFirst = [for (var i = 0; i < 2; i++) fixture.network.hold('/queue/10/$i.jpg', _pagePng)];
    await fixture.restart();
    await Future.wait(restartedFirst.map((hold) => hold.arrived.future)).timeout(_wait);
    expect(firstRun, isEmpty);
    expect(downloadSetting.activeGalleryLimit.value, 1);
    expect(fixture.activity(20), GalleryDownloadActivity.waiting);
    expect(fixture.activity(30), GalleryDownloadActivity.paused);
    expect({for (final entry in await GalleryDao.selectQueueEntries(appDb)) entry.gallery.gid: entry.taskId}, identities);

    final outcomes = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);
    await fixture.service.pauseAllDownloadGallery();
    expect([for (final gid in identities.keys) fixture.activity(gid)], everyElement(GalleryDownloadActivity.paused));
    expect((await GalleryDao.selectGalleries()).map((row) => row.downloadStatusIndex), everyElement(DownloadStatus.paused.index));
    expect(second.first.arrived.isCompleted, isFalse);

    await fixture.service.assignPriority(fixture.service.galleryDownloadInfos[20]!, 1);
    await fixture.service.resumeAllDownloadGallery();
    await Future.wait(second.map((hold) => hold.arrived.future)).timeout(_wait);
    expect(fixture.activity(10), GalleryDownloadActivity.waiting);
    expect(fixture.activity(30), GalleryDownloadActivity.waiting);
    expect(outcomes, isEmpty);
  });

  test('an empty download queue still restores the saved groups in order', () async {
    await appDb.customStatement("INSERT INTO gallery_group (groupName, sortOrder) VALUES ('B', 2), ('A', 1)");
    await fixture.start();
    expect(fixture.service.allGroups, ['A', 'B']);
    expect(fixture.service.galleries, isEmpty);
    expect(fixture.network.requests, isEmpty);
  });

  test('startup appends missing groups on first publication and sorts tasks using the current default group', () async {
    final previousLocale = Get.locale;
    addTearDown(() => Get.locale = previousLocale);
    Get.addTranslations({
      'en_US': {'default': 'Default'},
      'de_DE': {'default': 'Standard'},
    });
    Get.locale = const Locale('en', 'US');
    await appDb.customStatement("INSERT INTO gallery_group (groupName, sortOrder) VALUES ('Unused', 2), ('Z', 1), ('Default', 3)");
    for (final (gid, group, order, day) in [
      (10, 'Z', 0, 1),
      (20, 'B', 2, 1),
      (30, 'Default', 0, 1),
      (40, 'Standard', 0, 1),
      (50, 'B', 2, 2),
      (60, 'B', 1, 1),
    ]) {
      await fixture.insertGallery(gid, 1, status: DownloadStatus.downloaded, sortOrder: order);
      await appDb.customStatement('UPDATE gallery_downloaded_v2 SET group_name = ?, insert_time = ? WHERE gid = ?', [group, '2026-01-0$day 00:00:00', gid]);
    }
    final service = fixture.service;
    final published = <(int, List<String>)>[];
    addTearDown(service.completedGalleryChanges.listen((gid) => published.add((gid, service.allGroups.toList()))).cancel);
    await fixture.start();

    final groups = {'Z', 'Unused', 'Default'};
    expect(published.map((entry) => entry.$1), orderedEquals(service.galleryDownloadInfos.keys));
    for (final (gid, observed) in published) {
      groups.add(service.galleryDownloadInfos[gid]!.group);
      expect(observed, orderedEquals(groups));
    }
    expect(service.allGroups, orderedEquals(groups));
    expect(service.galleries.map((gallery) => gallery.gid), [60, 50, 20, 40, 10, 30]);
    expect(service.galleries, orderedEquals(service.galleryDownloadInfos.values.toList()..sort()));

    Get.locale = const Locale('de', 'DE');
    final moved = service.galleryDownloadInfos[20]!..sortOrder = 0;
    await service.updateGalleryOrder([moved]);
    expect(service.galleries.map((gallery) => gallery.gid), [20, 60, 50, 30, 10, 40]);
    expect(service.galleries, orderedEquals(service.galleryDownloadInfos.values.toList()..sort()));
    expect(fixture.network.requests, isEmpty);
  });

  test('sparse failed downloads keep their run, legacy cover path and reader progress without starting work', () async {
    const pages = 8192;
    const taskId = '0123456789abcdef0123456789abcdef';
    final row = await fixture.insertGallery(10, pages, status: DownloadStatus.downloadFailed, oldGalleryUrl: '${fixture.network.origin}/gallery/9');
    await fixture.insertGallery(20, pages, status: DownloadStatus.paused);
    await appDb.customStatement('UPDATE gallery_downloaded_v2 SET download_original_image = 1, sanitized_title = NULL WHERE gid = 10');
    await appDb.customStatement('''
      UPDATE gallery_queue_identity SET task_id = ?, scope_revision = 7, download_attempt = 3, ever_downloaded = 1 WHERE gid = 10
    ''', [taskId]);
    final cover = ImageData(
      gid: 10,
      serialNo: 0,
      url: '${fixture.network.origin}/original.jpg',
      path: 'legacy/0.jpg',
      imageHash: '',
      downloadStatusIndex: DownloadStatus.downloaded.index,
    );
    final last = cover.copyWith(serialNo: pages - 1, url: '${fixture.network.origin}/last.jpg', path: 'legacy/last.jpg');
    await appDb.batch((batch) => batch.insertAll(appDb.image, [
          cover,
          last,
          last.copyWith(serialNo: 1, url: ''),
          last.copyWith(gid: 20),
        ]));
    final task = (await GalleryDao.selectStartupQueue(appDb, DownloadStatus.downloaded.index)).singleWhere((task) => task.entry.gallery.gid == 10);
    expect(task.entry, (
      gallery: row.copyWith(downloadOriginalImage: true, sanitizedTitle: const Value(null)),
      taskId: taskId,
      revision: 7,
      attempt: 3,
      everDownloaded: true,
    ));
    expect(task.cover, cover);
    expect(task.downloadedCount, 2);

    await fixture.start();
    final failed = fixture.service.galleryDownloadInfos[10]!;
    final paused = fixture.service.galleryDownloadInfos[20]!;
    expect(fixture.activity(10), GalleryDownloadActivity.idle);
    expect(failed.taskId, taskId);
    expect(failed.toGalleryDownloadedData(), task.entry.gallery);
    expect(failed.coverImage?.toJson(), GalleryImage.fromImageData(cover).toJson());
    expect(paused.coverImage, isNull);
    expect(failed.downloadProgress.curCount, 2);
    expect(paused.downloadProgress.curCount, 1);
    for (final gallery in [failed, paused]) {
      expect(gallery.images, isNull);
      expect(gallery.retainedTransferSlots, 0);
      final count = gallery.downloadProgress.curCount;
      await gallery.prepareForReader();
      expect(gallery.downloadProgress.curCount, count);
      expect(gallery.downloadProgress.hasDownloaded.last, isTrue);
      expect(gallery.imageAtSync(0)?.path, gallery == failed ? cover.path : null);
      expect(gallery.imageAtSync(1), isNull);
    }
    expect(fixture.network.requests, isEmpty);
  });

  test('an unknown persisted status fails startup without admitting the task', () async {
    await fixture.insertGallery(10, 1, status: DownloadStatus.paused);
    await appDb.customStatement('UPDATE gallery_downloaded_v2 SET download_status_index = ? WHERE gid = 10', [DownloadStatus.values.length]);
    addTearDown(fixture.service.shutdown);
    await expectLater(fixture.start(), throwsRangeError);
    expect(await fixture.service.completed, isFalse);
    expect(fixture.service.galleries, isEmpty);
    expect(fixture.network.requests, isEmpty);
  });

  test('startup consumes a sealed notification even when the queue and groups are empty', () async {
    const run = (taskId: '0123456789abcdef0123456789abcdef', attempt: 2);
    await GalleryDownloadBatchDao.addMembers(appDb, 'finished', [run]);
    await GalleryDownloadBatchDao.settleMembers(appDb, [run], GalleryDownloadBatchOutcome.failed);
    final summaries = <GalleryDownloadNotificationSummary>[];
    addTearDown(fixture.service.notificationSummaries.listen(summaries.add).cancel);
    await fixture.start();
    await _until(() => summaries.isNotEmpty);
    expect(summaries.single, (id: 'batch-finished', completed: 0, failed: 1));
    expect(await GalleryDownloadBatchDao.readyBatchIds(appDb), isEmpty);
    expect(fixture.service.galleries, isEmpty);
    expect(fixture.service.allGroups, isEmpty);
    expect(fixture.network.requests, isEmpty);
  }, skip: !Platform.isMacOS);

  test('startup publishes only current tasks and their covers and counts from one SQLite snapshot', () async {
    await appDb.close();
    final file = File(path.join(fixture.root.path, 'startup.sqlite'));
    final reads = _StartupReads();
    appDb = AppDb.forTesting(NativeDatabase(file).interceptWith(reads));
    final complete = await fixture.insertGallery(10, 7, status: DownloadStatus.downloaded);
    final partial = await fixture.insertGallery(20, 4, status: DownloadStatus.paused);
    await fixture.insertGallery(30, 1, status: DownloadStatus.paused);
    await fixture.insertGallery(40, 2, status: DownloadStatus.paused);
    await fixture.insertGallery(50, 1, status: DownloadStatus.downloaded);
    await fixture.insertGallery(60, 1, status: DownloadStatus.paused);
    await appDb.customStatement('DELETE FROM gallery_queue_identity WHERE gid = 60');
    final cover = await fixture.addImage(complete, 0, '/cover.jpg', complete: true, hash: 'cover-hash');
    final original = cover.copyWith(gid: 20, url: '', originalImageUrl: const Value('original.jpg'), sourceRevision: const Value(9));
    final images = [
      original,
      cover.copyWith(gid: 20, serialNo: 1, downloadStatusIndex: DownloadStatus.paused.index),
      cover.copyWith(gid: 20, serialNo: 3),
      cover.copyWith(gid: 30, url: '', downloadStatusIndex: DownloadStatus.paused.index),
      cover.copyWith(gid: 40, serialNo: 1),
      cover.copyWith(gid: 60),
    ];
    await appDb.batch((batch) => batch.insertAll(appDb.image, images));
    final previous = (await GalleryDao.selectQueueEntries(appDb, gids: [20])).single;
    final peer = AppDb.forTesting(NativeDatabase(file));
    addTearDown(peer.close);
    reads.afterQueueRead = () => peer.transaction(() async {
          await peer.customStatement('DELETE FROM image WHERE gid = 20');
          await peer.customStatement('DELETE FROM gallery_downloaded_v2 WHERE gid = 20');
          await peer.into(peer.galleryDownloaded).insert(partial);
          await peer.into(peer.image).insert(cover.copyWith(gid: 20, url: 'replacement.jpg'));
        });
    final published = <int, (int, String?)>{};
    addTearDown(fixture.service.completedGalleryChanges.listen((gid) {
      final task = fixture.service.galleryDownloadInfos[gid]!;
      published[gid] = (task.downloadProgress.curCount, task.coverImage?.url);
    }).cancel);

    await fixture.start();
    reads.afterQueueRead = null;
    expect(reads.statements, hasLength(1));
    expect(published, {10: (7, cover.url), 50: (1, null)});
    final tasks = fixture.service.galleryDownloadInfos;
    expect(tasks.keys, unorderedEquals([10, 20, 30, 40, 50]));
    expect(tasks.values.every((task) => task.images == null), isTrue);
    expect(tasks[20]!.taskId, previous.taskId);
    expect(tasks[20]!.coverImage?.toJson(), GalleryImage.fromImageData(original).toJson());
    expect(tasks[20]!.downloadProgress.curCount, 2);
    expect(tasks[30]!.coverImage, isNull);
    expect(tasks[30]!.downloadProgress.curCount, 0);
    expect(tasks[40]!.coverImage, isNull);
    expect(tasks[40]!.downloadProgress.curCount, 1);
    expect((await GalleryDao.selectQueueEntries(peer, gids: [20])).single.taskId, isNot(previous.taskId));
    await tasks[20]!.prepareForReader();
    expect(tasks.containsKey(20), isFalse);
    expect(fixture.network.requests, isEmpty);
  });

  test('paused progress agrees with the reader when persisted page indices or sources are invalid', () async {
    final row = await fixture.insertGallery(10, 2, status: DownloadStatus.paused);
    await fixture.insertGallery(20, 0, status: DownloadStatus.paused);
    final valid = await fixture.addImage(row, 1, '/valid.jpg', complete: true);
    final images = [
      valid.copyWith(serialNo: -1),
      valid.copyWith(serialNo: 0, url: ''),
      valid.copyWith(serialNo: row.pageCount),
      valid.copyWith(gid: 20, serialNo: 0),
    ];
    await appDb.batch((batch) => batch.insertAll(appDb.image, images));
    await fixture.start();
    final empty = fixture.service.galleryDownloadInfos[20]!;
    expect(empty.coverImage, isNull);
    expect(empty.downloadProgress.curCount, 0);
    expect(empty.imageHrefs, isEmpty);
    final gallery = fixture.service.galleryDownloadInfos[10]!;
    final initialCount = gallery.downloadProgress.curCount;
    expect(gallery.coverImage, isNull);
    await gallery.prepareForReader();
    expect(gallery.downloadProgress.hasDownloaded, [false, true]);
    expect(gallery.downloadProgress.curCount, 1);
    expect(initialCount, gallery.downloadProgress.curCount);
  });

  test('reading empty transfer lists keeps their page indices without allocating backing arrays', () async {
    const pages = 2000;
    await fixture.insertGallery(10, pages, status: DownloadStatus.downloaded);
    await fixture.insertGallery(20, pages, status: DownloadStatus.paused);
    await fixture.start();
    for (final gallery in fixture.service.galleries) {
      expect(gallery.retainedTransferSlots, 0);
      final thumbnails = gallery.imageHrefs;
      expect(thumbnails, hasLength(pages));
      expect(thumbnails.elementAtOrNull(pages - 1), isNull);
      expect(() => thumbnails[-1], throwsRangeError);
      expect(() => thumbnails[pages] = null, throwsRangeError);
      thumbnails[0] = null;
      expect(gallery.downloadProgress.hasDownloaded.last, gallery.gid == 10);
      final speed = gallery.speedComputer;
      expect(() => speed.updateProgress(2, 5, pages), throwsRangeError);
      expect(() => speed.resetProgress(-1), throwsRangeError);
      expect(() => gallery.downloadProgress.hasDownloaded[pages], throwsRangeError);
      expect(speed.imageDownloadedBytes.last, 0);
      expect(speed.imageTotalBytes.last, 1);
      speed.resetProgress(0);
      expect(gallery.retainedTransferSlots, 0);

      final thumbnail = GalleryThumbnail(href: 'page', isLarge: true, thumbUrl: '');
      thumbnails[pages - 1] = thumbnail;
      expect(gallery.imageHrefs.last, same(thumbnail));
      expect(thumbnails.first, isNull);
      expect(gallery.retainedTransferSlots, pages);
      thumbnails.fillRange(0, pages, null);
      expect(thumbnails.last, isNull);
      expect(gallery.retainedTransferSlots, 0);
    }
  });

  test('startup completes a gallery whose pages were committed before its final status', () async {
    downloadSetting.activeGalleryLimit.value = 1;
    final row = await fixture.insertGallery(10, 2);
    for (var i = 0; i < row.pageCount; i++) {
      await fixture.addImage(row, i, '/queue/10/$i.jpg', complete: true);
    }
    final next = await fixture.holdGallery(20, 1);
    final outcomes = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);
    await fixture.start();
    await next.single.arrived.future.timeout(_wait);
    expect(fixture.activity(10), GalleryDownloadActivity.completed);
    expect((await GalleryDao.selectGallery(10))!.downloadStatusIndex, DownloadStatus.downloaded.index);
    expect(fixture.network.requests, ['/queue/20/0.jpg']);
    expect(outcomes, [(gid: 10, taskId: fixture.service.galleryDownloadInfos[10]!.taskId, attempt: 0, result: GalleryDownloadTerminalResult.completed)]);
  });

  test('stopping on an explicit page error releases the slot and emits one durable failure', () async {
    downloadSetting.activeGalleryLimit.value = 1;
    final failed = await fixture.insertGallery(10, 2);
    await fixture.addImage(failed, 0, '/queue/10/0.jpg', complete: true);
    await fixture.addImage(failed, 1, '/queue/10/1.jpg');
    final error = fixture.network.hold('/queue/10/1.jpg', utf8.encode('<html>invalid image response</html>'), type: ContentType.html);
    final next = await fixture.holdGallery(20, 2);
    await fixture.holdGallery(30, 2);
    final outcomes = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);
    await fixture.start();
    await error.arrived.future.timeout(_wait);
    await fixture.service.pauseDownloadGalleryByGid(30);
    expect(fixture.activity(30), GalleryDownloadActivity.paused);
    expect(outcomes, isEmpty);

    error.finish();
    await Future.wait(next.map((hold) => hold.arrived.future)).timeout(_wait);
    await _until(() => outcomes.isNotEmpty);
    expect(outcomes, [(gid: 10, taskId: fixture.service.galleryDownloadInfos[10]!.taskId, attempt: 0, result: GalleryDownloadTerminalResult.failed)]);
    expect(fixture.activity(10), GalleryDownloadActivity.paused);
    expect((await GalleryDao.selectGallery(10))!.downloadStatusIndex, DownloadStatus.paused.index);
    expect(fixture.page(failed, 1).existsSync(), isFalse);
  });

  test('work that runs out of pages releases the slot and remains available for targeted retry', () async {
    downloadSetting.activeGalleryLimit.value = 1;
    final row = await fixture.insertGallery(10, 2);
    await fixture.addImage(row, 0, '/queue/10/0.jpg', complete: true);
    await fixture.addImage(row, 1, '/queue/10/1.jpg');
    fixture.network.reply('/queue/10/1.jpg', []);
    final next = await fixture.holdGallery(20, 1);
    final retry = fixture.network.hold('/queue/10/1.jpg', _pagePng);
    final outcomes = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);
    await fixture.start();
    await next.single.arrived.future.timeout(_wait);
    expect(fixture.activity(10), GalleryDownloadActivity.idle);
    expect((await GalleryDao.selectGallery(10))!.downloadStatusIndex, DownloadStatus.downloading.index);
    expect(outcomes, isEmpty);
    expect(await fixture.service.retryIncompletePage(fixture.service.galleryDownloadInfos[10]!, 1), DownloadPageRetryResult.queued);
    expect(fixture.activity(10), GalleryDownloadActivity.waiting);
    expect(retry.arrived.isCompleted, isFalse);

    next.single.finish();
    await retry.arrived.future.timeout(_wait);
    retry.finish();
    await _until(() => fixture.activity(10) == GalleryDownloadActivity.completed);
    expect(await fixture.page(row, 0).readAsBytes(), [30]);
    expect(await fixture.page(row, 1).readAsBytes(), _pagePng);
  });

  for (final manual in [true, false]) {
    test(manual ? 'an empty page retry preserves an existing fragment' : 'an empty queued transfer leaves a missing page missing', () async {
      final row = await fixture.insertGallery(10, 2);
      final firstPage = await fixture.addImage(row, 0, '/healthy.jpg', complete: true);
      final secondPage = await fixture.addImage(row, 1, '/target.jpg');
      final neighbor = fixture.page(row, 0);
      final target = fixture.page(row, 1);
      await neighbor.writeAsBytes(_pagePng);
      final neighborModified = await neighbor.lastModified();
      const fragment = [6, 1];
      if (manual) {
        await target.writeAsBytes(fragment);
      }
      final fragmentModified = manual ? await target.lastModified() : null;

      final old = manual ? fixture.network.hold('/target.jpg', [8, 8], ignoreCancellation: true) : null;
      final empty = fixture.network.hold('/target.jpg', [], contentLength: manual ? 0 : -1);
      await fixture.start();
      await (old ?? empty).arrived.future.timeout(_wait);
      final gallery = fixture.service.galleryDownloadInfos[row.gid]!;
      expect(await fixture.service.updateGroup(gallery, 'Before transfer'), isTrue);
      await _until(() => fixture.metadata(row)?['groupName'] == 'Before transfer');
      final metadata = fixture.metadataFile(row);
      final before = await metadata.readAsBytes();

      if (manual) {
        expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.queued);
        expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.alreadyQueued);
        await empty.arrived.future.timeout(_wait);
        expect(old!.token?.isCancelled, isTrue);
      }
      empty.finish();
      old?.finish();
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);

      expect(gallery.downloadProgress.curCount, 1);
      expect(gallery.downloadProgress.hasDownloaded, [true, false]);
      expect(gallery.downloadProgress.downloadStatus, DownloadStatus.downloading);
      expect(gallery.speedComputer.getImageDownloadedBytes(1), 0);
      expect((await GalleryDao.selectGallery(row.gid))!.downloadStatusIndex, DownloadStatus.downloading.index);
      expect(await GalleryImageDao.selectImagesByGalleryId(row.gid), [firstPage, secondPage]);
      expect(await metadata.readAsBytes(), before);
      if (manual) {
        expect(await target.readAsBytes(), fragment);
        expect(await target.lastModified(), fragmentModified);
      } else {
        expect(await target.exists(), isFalse);
      }
      expect(fixture.stagingFiles, isEmpty);

      fixture.network.reply('/target.jpg', _pagePng, type: ContentType('image', 'png'));
      expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.queued);
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);
      expect(await target.readAsBytes(), _pagePng);
      expect(await neighbor.readAsBytes(), _pagePng);
      expect(await neighbor.lastModified(), neighborModified);
      expect(gallery.downloadProgress.curCount, 2);
      expect(gallery.downloadProgress.downloadStatus, DownloadStatus.downloaded);
      expect((await GalleryDao.selectGallery(row.gid))!.downloadStatusIndex, DownloadStatus.downloaded.index);
      expect(await GalleryImageDao.selectImagesByGalleryId(row.gid), [
        firstPage,
        secondPage.copyWith(downloadStatusIndex: DownloadStatus.downloaded.index),
      ]);
      await _until(() => fixture.metadata(row)?['downloadStatusIndex'] == DownloadStatus.downloaded.index);
      expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.completed);
      expect(fixture.network.requests, [if (manual) '/target.jpg', '/target.jpg', '/target.jpg']);
      expect(fixture.stagingFiles, isEmpty);
    });
  }

  test('a partial body that times out is retried without publishing its bytes', () async {
    fixture.network._client.options.receiveTimeout = const Duration(milliseconds: 500);
    final row = await fixture.insertGallery(10, 2);
    await fixture.addImage(row, 0, '/healthy.jpg', complete: true);
    final initialPage = await fixture.addImage(row, 1, '/retry.jpg');
    final target = fixture.page(row, 1);
    await target.writeAsBytes([6, 1]);
    final stalled = fixture.network.hold('/retry.jpg', [9, 8, 7], sendFirstByte: true);
    final recovered = fixture.network.hold('/retry.jpg', _pagePng);

    await fixture.start();
    await stalled.arrived.future.timeout(_wait);
    await recovered.arrived.future.timeout(_wait);
    final gallery = fixture.service.galleryDownloadInfos[row.gid]!;
    expect(await target.readAsBytes(), [6, 1]);
    expect(gallery.downloadProgress.curCount, 1);
    expect((await GalleryImageDao.selectImagesByGalleryId(row.gid)).last, initialPage);
    recovered.finish();
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    expect(await target.readAsBytes(), _pagePng);
    expect(gallery.downloadProgress.curCount, 2);
    expect(fixture.network.requests, ['/retry.jpg', '/retry.jpg']);
    expect(fixture.stagingFiles, isEmpty);
  });

  for (final (name, bytes) in [('empty', <int>[]), ('HTML', utf8.encode('<html>Image unavailable</html>'))]) {
    test('an $name cached file falls back to HTTP without replacing the target', () async {
      final row = await fixture.insertGallery(10, 2);
      await fixture.addImage(row, 0, '/healthy.jpg', complete: true);
      final second = await fixture.addImage(row, 1, '/target.jpg');
      final target = fixture.page(row, 1);
      await target.writeAsBytes([6, 1]);
      final cached = File(path.join(fixture.root.path, cacheImageFolderName, keyToMd5(second.url)));
      await cached.create(recursive: true);
      await cached.writeAsBytes(bytes);
      final transfer = fixture.network.hold('/target.jpg', _pagePng);

      await fixture.start();
      await transfer.arrived.future.timeout(_wait);
      final gallery = fixture.service.galleryDownloadInfos[row.gid]!;
      expect(await target.readAsBytes(), [6, 1]);
      expect(gallery.downloadProgress.curCount, 1);
      expect((await GalleryImageDao.selectImagesByGalleryId(row.gid)).last, second);
      transfer.finish();
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);
      expect(await target.readAsBytes(), _pagePng);
      expect(gallery.downloadProgress.curCount, 2);
      expect(fixture.network.requests, ['/target.jpg']);
      expect(fixture.stagingFiles, isEmpty);
    });
  }

  test('a readable cached image can still complete the current page without HTTP', () async {
    final row = await fixture.insertGallery(10, 1);
    final page = await fixture.addImage(row, 0, '/cached.jpg');
    final cache = File(path.join(fixture.root.path, cacheImageFolderName, keyToMd5(page.url)));
    await cache.create(recursive: true);
    await cache.writeAsBytes(_bluePng);
    expect((await getCachedImageFile(page.url))?.path, cache.path);
    await fixture.start();
    await _until(() => fixture.service.galleryDownloadInfos[row.gid]!.downloadProgress.downloadStatus == DownloadStatus.downloaded);
    expect(fixture.network.requests, isEmpty);
    expect(await fixture.page(row, 0).readAsBytes(), _bluePng);
    expect(await GalleryImageDao.selectImage(row.gid, 0), page.copyWith(downloadStatusIndex: DownloadStatus.downloaded.index));
    expect((await GalleryDao.selectGallery(row.gid))!.downloadStatusIndex, DownloadStatus.downloaded.index);
  });

  test('writes to a writable album under a read-only download root', () async {
    final row = await fixture.insertGallery(10, 2);
    final neighbor = await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    await fixture.addImage(row, 1, '/target.jpg');
    final transfer = fixture.network.hold('/target.jpg', [4, 5, 6]);

    Future<void> chmod(String mode, Directory directory) async {
      final result = await Process.run('/bin/chmod', [mode, directory.path]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }

    addTearDown(() => chmod('0755', fixture.downloads));
    await chmod('0755', fixture.page(row, 1).parent);
    await chmod('0555', fixture.downloads);
    expect(() => File(path.join(fixture.downloads.path, 'permission-check')).createSync(), throwsA(isA<FileSystemException>()));
    await fixture.start();
    await transfer.arrived.future;
    transfer.finish();
    await fixture.service.executor.join(withWaiting: true);

    expect(fixture.service.galleryDownloadInfos[10]!.downloadProgress.curCount, 2);
    expect(await fixture.page(row, 1).readAsBytes(), [4, 5, 6]);
    expect(await fixture.page(row, 0).readAsBytes(), [30]);
    expect((await GalleryImageDao.selectImagesByGalleryId(10)).first, neighbor);
    expect(fixture.network.requests, ['/target.jpg']);
    expect(fixture.stagingFiles, isEmpty);
  }, skip: !Platform.isMacOS || Platform.environment['USER'] == 'root');

  test('does not publish through an album path replaced during transfer', () async {
    final row = await fixture.insertGallery(10, 2);
    final neighbor = await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    await fixture.addImage(row, 1, '/target.jpg');
    final target = fixture.page(row, 1);
    await target.writeAsBytes([7]);
    final transfer = fixture.network.hold('/target.jpg', [1, 2, 3], sendFirstByte: true, ignoreCancellation: true);

    await fixture.start();
    await transfer.writing.future;
    final album = target.parent;
    final original = await album.rename('${album.path}-original');
    await album.create();
    await target.writeAsBytes([8]);
    transfer.finish();
    await fixture.service.executor.join(withWaiting: true);

    expect(await target.readAsBytes(), [8]);
    expect(await File(path.join(original.path, '1.jpg')).readAsBytes(), [7]);
    expect(await File(path.join(original.path, '0.jpg')).readAsBytes(), [30]);
    final images = await GalleryImageDao.selectImagesByGalleryId(10);
    expect(images.first, neighbor);
    expect(images.last.downloadStatusIndex, DownloadStatus.downloading.index);
    expect(fixture.service.galleryDownloadInfos[10]!.downloadProgress.curCount, 1);
    expect(fixture.stagingFiles, isEmpty);
  }, skip: !Platform.isMacOS);

  test('keeps a page and staging path replaced by another writer', () async {
    final row = await fixture.insertGallery(10, 2);
    await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    await fixture.addImage(row, 1, '/target.jpg');
    final target = fixture.page(row, 1);
    await target.writeAsBytes([7]);
    final transfer = fixture.network.hold('/target.jpg', [1, 2, 3], sendFirstByte: true, ignoreCancellation: true);

    await fixture.start();
    await transfer.writing.future;
    final stagingPath = fixture.stagingFiles.single.path;
    final oldStage = await File(stagingPath).rename('$stagingPath-moved');
    final newStage = await File(stagingPath).writeAsBytes([9]);
    final oldTarget = await target.rename('${target.path}-saved');
    await target.writeAsBytes([8]);
    transfer.finish();
    await fixture.service.executor.join(withWaiting: true);

    expect(await target.readAsBytes(), [8]);
    expect(await oldTarget.readAsBytes(), [7]);
    expect(await newStage.readAsBytes(), [9]);
    expect(await oldStage.readAsBytes(), [1, 2, 3]);
    expect(FileUtil.isJHenTaiFile(newStage), isFalse);
    expect(FileUtil.isJHenTaiFile(File(path.join(newStage.parent.path, '._${path.basename(newStage.path)}'))), isFalse);
    expect(FileUtil.isJHenTaiFile(target), isTrue);
    expect((await GalleryImageDao.selectImagesByGalleryId(10)).last.downloadStatusIndex, DownloadStatus.downloading.index);
    expect(fixture.service.galleryDownloadInfos[10]!.downloadProgress.curCount, 1);
  }, skip: !Platform.isMacOS);

  test('settles the final metadata before download resources are released', () async {
    final row = await fixture.insertGallery(10, 2);
    await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    await fixture.addImage(row, 1, '/target.jpg');
    final transfer = fixture.network.hold('/target.jpg', [4, 5, 6]);

    await fixture.start();
    await transfer.arrived.future;
    final gallery = fixture.service.galleryDownloadInfos[10]!;
    expect(await fixture.service.updateGroup(gallery, 'other group'), isTrue);
    transfer.finish();
    await fixture.service.executor.join(withWaiting: true);
    await Get.delete<GalleryDownloadService>(force: true);
    await fixture.service.shutdown();

    final metadata = File(path.join(fixture.page(row, 0).parent.path, GalleryDownloadService.metadataFileName));
    final saved = jsonDecode(await metadata.readAsString()) as Map<String, dynamic>;
    expect(saved['gallery']['groupName'], 'other group');
    expect(saved['gallery']['downloadStatusIndex'], DownloadStatus.downloaded.index);
    final images = jsonDecode(saved['images'] as String) as List;
    expect(images.map((image) => image['downloadStatus']), everyElement(DownloadStatus.downloaded.index));
  });

  test('deleting a completed task with images kept preserves its last restore snapshot', () async {
    final row = await fixture.insertGallery(10, 2);
    await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    await fixture.addImage(row, 1, '/target.jpg');
    final transfer = fixture.network.hold('/target.jpg', [4, 5, 6]);

    await fixture.start();
    await transfer.arrived.future;
    final original = fixture.service.galleryDownloadInfos[10]!;
    transfer.finish();
    await fixture.service.executor.join(withWaiting: true);
    await fixture.service.deleteGallery(original, deleteImages: false);

    expect(await fixture.service.restoreTasks(), 1);
    final restored = fixture.service.galleryDownloadInfos[10]!;
    expect(restored, isNot(same(original)));
    expect(restored.downloadProgress.downloadStatus, DownloadStatus.downloaded);
    expect(restored.downloadProgress.curCount, 2);
    expect(
        (await GalleryImageDao.selectImagesByGalleryId(10)).map((image) => image.downloadStatusIndex), everyElement(DownloadStatus.downloaded.index));
    expect(await fixture.page(row, 1).readAsBytes(), [4, 5, 6]);
  });

  test('a removed transfer cannot publish speed or retain late bytes after a paused task is restored', () async {
    final row = await fixture.insertGallery(10, 2, status: DownloadStatus.paused);
    await fixture.addImage(row, 0, '/saved.jpg', complete: true);
    await fixture.start();
    final service = fixture.service;
    final original = service.galleryDownloadInfos[10]!;
    var updates = 0;
    addTearDown(service.addListenerId('${service.galleryDownloadSpeedComputerId}::10', () => updates++));
    final speed = original.speedComputer;
    speed.updateProgress(3, 8, 1);
    speed.computeAndUpdateSpeed();
    expect(updates, 1);
    expect(original.retainedTransferSlots, 4);
    await service.deleteGallery(original, deleteImages: false);
    expect(speed.isActive(), isFalse);
    expect(speed.downloadedBytes, 0);
    expect(original.retainedTransferSlots, 0);
    expect(await service.restoreTasks(), 1);
    final restored = service.galleryDownloadInfos[10]!;
    expect(restored.taskId, isNot(original.taskId));
    expect(restored.downloadProgress.downloadStatus, DownloadStatus.paused);
    expect(restored.downloadProgress.hasDownloaded, [true, false]);
    speed.updateProgress(6, 8, 1);
    speed.computeAndUpdateSpeed();
    original.speedComputer.computeAndUpdateSpeed();
    expect(updates, 1);
    expect(speed.getImageDownloadedBytes(1), 0);
    expect(restored.speedComputer.getImageDownloadedBytes(1), 0);
    restored.speedComputer.computeAndUpdateSpeed();
    expect(updates, 2);
  });

  test('a new single pause follows the same task after another window resumes it', () async {
    const gid = 71;
    final row = await fixture.insertGallery(gid, 1);
    await fixture.addImage(row, 0, '/two-windows.jpg');
    final first = fixture.network.hold('/two-windows.jpg', _pagePng, ignoreCancellation: true);
    final otherInitial = fixture.network.hold('/two-windows.jpg', _pagePng);
    final resumed = fixture.network.hold('/two-windows.jpg', _bluePng, ignoreCancellation: true);
    final events = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(events.add).cancel);
    await fixture.start();
    await first.arrived.future.timeout(_wait);
    final gallery = fixture.service.galleryDownloadInfos[gid]!;
    final thumbnails = gallery.imageHrefs;
    thumbnails[0] = GalleryThumbnail(href: 'previous', isLarge: true, thumbUrl: '');
    final before = (await GalleryDao.selectQueueEntries(appDb, gids: [gid])).single;
    final targets = [GalleryBatchTarget(gallery)];
    final diskScope = GalleryBatchDiskScope.capture(fixture.downloads.path, fixture.service.downloadPathRevision, targets);
    expect(diskScope, isNotNull);

    await _withSecondDownloadService(fixture, (firstDb, secondDb, other) async {
      await otherInitial.arrived.future.timeout(_wait);
      await other.pauseDownloadGalleryByGid(gid);
      await other.resumeDownloadGalleryByGid(gid);
      await resumed.arrived.future.timeout(_wait);
      final active = (await GalleryDao.selectQueueEntries(secondDb, gids: [gid])).single;
      expect(active.taskId, before.taskId);
      expect(active.attempt, before.attempt + 1);
      expect(active.revision, before.revision + 2);

      appDb = firstDb;
      expect(await fixture.service.applyGalleryBatch(
        GalleryBatchAction.delete,
        targets,
        diskScope: diskScope,
        hasUpdatingDependent: false,
        selectionIsCurrent: () => true,
        onCommitted: () => fail('An earlier confirmation cannot delete the resumed task'),
      ), isFalse);
      await Future.wait([
        fixture.service.pauseDownloadGalleryByGid(gid),
        fixture.service.pauseDownloadGallery(gallery),
      ]);
      final after = (await GalleryDao.selectQueueEntries(firstDb, gids: [gid])).single;
      expect(after.taskId, before.taskId);
      expect(after.attempt, active.attempt);
      expect(after.revision, active.revision + 1);
      expect(after.gallery.downloadStatusIndex, DownloadStatus.paused.index);
      expect(gallery.downloadProgress.downloadStatus, DownloadStatus.paused);
      expect(thumbnails.single, isNull);
      expect(gallery.retainedTransferSlots, 0);
      expect(first.token?.isCancelled, isTrue);
      expect(resumed.token?.isCancelled, isFalse);

      first.finish();
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);
      appDb = secondDb;
      resumed.finish();
      await other.executor.join(withWaiting: true).timeout(_wait);
      expect((await GalleryImageDao.selectImagesByGalleryId(gid)).single.downloadStatusIndex, DownloadStatus.paused.index);
      expect(fixture.page(row, 0).existsSync(), isFalse);
      expect(events, isEmpty);
    });
  });

  test('a peer finishing the same attempt releases transfer storage while the reader keeps its pages', () async {
    final row = await fixture.insertGallery(10, 2);
    await fixture.addImage(row, 0, '/cover.jpg', complete: true);
    await fixture.addImage(row, 1, '/page.jpg');
    final local = fixture.network.hold('/page.jpg', [1, 2, 3], sendFirstByte: true, ignoreCancellation: true);
    final remote = fixture.network.hold('/page.jpg', [4, 5, 6]);
    await fixture.start();
    await local.writing.future.timeout(_wait);
    final gallery = fixture.service.galleryDownloadInfos[10]!;
    await gallery.retainImages(owner: 'reader');
    final thumbnail = GalleryThumbnail(href: imageLink(2, gid: 10).url, isLarge: true, thumbUrl: '');
    gallery.imageHrefs[1] = thumbnail;
    final speed = gallery.speedComputer;
    expect(gallery.downloadProgress.hasDownloaded, [true, false]);
    expect(speed.getImageDownloadedBytes(1), 1);
    expect(gallery.retainedTransferSlots, 4 * gallery.pageCount);

    await _withSecondDownloadService(fixture, (firstDb, secondDb, other) async {
      await remote.arrived.future.timeout(_wait);
      remote.finish();
      await other.executor.join(withWaiting: true).timeout(_wait);
      await other.shutdown();
      appDb = firstDb;
      await gallery.prepareForReader();
      expect(local.token?.isCancelled, isTrue);
      expect(gallery.downloadProgress.hasDownloaded, [true, true]);
      expect(gallery.imageAtSync(1)?.downloadStatus, DownloadStatus.downloaded);
      expect(gallery.imageHrefs[1], same(thumbnail));
      expect(speed.isActive(), isFalse);
      expect(speed.imageDownloadedBytes, [0, 0]);
      expect(speed.imageTotalBytes, [1, 1]);
      expect(gallery.retainedTransferSlots, gallery.pageCount);
      gallery.releaseImages(owner: 'reader');
      expect(gallery.images, isNull);
      local.finish();
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);
      expect(await fixture.page(row, 1).readAsBytes(), [4, 5, 6]);
      expect(gallery.retainedTransferSlots, gallery.pageCount);
    });
  });

  for (final status in [HttpStatus.ok, HttpStatus.forbidden]) {
    test('a late HTTP $status cannot write into the next attempt of the same task', () async {
      const gid = 72;
      final row = await fixture.insertGallery(gid, 2);
      final neighbor = await fixture.addImage(row, 0, '/healthy.jpg', complete: true);
      final page = await fixture.addImage(row, 1, '/old-attempt.jpg');
      final target = await fixture.page(row, 1).writeAsBytes([9]);
      final first = fixture.network.hold('/old-attempt.jpg', _pagePng, status: status, ignoreCancellation: true);
      final otherInitial = fixture.network.hold('/old-attempt.jpg', _pagePng);
      final resumed = fixture.network.hold('/current-attempt.jpg', _bluePng);
      final events = <GalleryDownloadTerminalEvent>[];
      final summaries = <GalleryDownloadNotificationSummary>[];
      addTearDown(fixture.service.terminalEvents.listen(events.add).cancel);
      addTearDown(fixture.service.notificationSummaries.listen(summaries.add).cancel);
      await fixture.start();
      await first.arrived.future.timeout(_wait);
      final gallery = fixture.service.galleryDownloadInfos[gid]!;

      await _withSecondDownloadService(fixture, (firstDb, secondDb, other) async {
        addTearDown(other.terminalEvents.listen(events.add).cancel);
        addTearDown(other.notificationSummaries.listen(summaries.add).cancel);
        await otherInitial.arrived.future.timeout(_wait);
        await other.pauseDownloadGalleryByGid(gid);
        final currentPage = page.copyWith(url: '${fixture.network.origin}/current-attempt.jpg', imageHash: 'current-attempt');
        await GalleryImageDao.updateImage(currentPage.copyWith(downloadStatusIndex: DownloadStatus.paused.index).toCompanion(true));
        await other.resumeDownloadGalleryByGid(gid);
        await resumed.arrived.future.timeout(_wait);
        final active = (await GalleryDao.selectQueueEntries(secondDb, gids: [gid])).single;
        expect(active.taskId, gallery.taskId);
        expect(active.attempt, 1);

        appDb = firstDb;
        first.finish();
        await fixture.service.executor.join(withWaiting: true).timeout(_wait);
        expect(await target.readAsBytes(), [9]);
        expect(await GalleryImageDao.selectImagesByGalleryId(gid), [neighbor, currentPage]);
        expect(gallery.downloadProgress.curCount, 1);
        expect(events, isEmpty);
        expect(summaries, isEmpty);

        // The reader can refresh a page during a peer's run without borrowing it.
        expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.unavailable);
        await _until(() => !fixture.service.isPageRetryInProgress(gallery, 1));
        await fixture.service.reDownloadImage(gid, 1);
        expect(await GalleryImageDao.selectImagesByGalleryId(gid), [neighbor, currentPage]);
        expect(fixture.network.requests, ['/old-attempt.jpg', '/old-attempt.jpg', '/current-attempt.jpg']);

        appDb = secondDb;
        resumed.finish();
        await other.executor.join(withWaiting: true).timeout(_wait);
        await other.shutdown();
        expect(await target.readAsBytes(), _bluePng);
        expect(await fixture.page(row, 0).readAsBytes(), [30]);
        expect(await GalleryImageDao.selectImagesByGalleryId(gid), [neighbor, currentPage.copyWith(downloadStatusIndex: DownloadStatus.downloaded.index)]);
        expect((await GalleryDao.selectGallery(gid))!.downloadStatusIndex, DownloadStatus.downloaded.index);
        expect(other.galleryDownloadInfos[gid]!.downloadProgress.curCount, 2);
        expect(events, [(gid: gid, taskId: gallery.taskId, attempt: 1, result: GalleryDownloadTerminalResult.completed)]);
        if (Platform.isMacOS) {
          expect(summaries.map((summary) => (summary.completed, summary.failed)), [(1, 0)]);
        }

        final metadata = await fixture.metadataFile(row).readAsString();
        final savedPages = jsonDecode((jsonDecode(metadata) as Map)['images'] as String) as List;
        expect(savedPages.last['url'], currentPage.url);
        expect(savedPages.last['downloadStatus'], DownloadStatus.downloaded.index);
        appDb = firstDb;
        // A new user edit follows the task, while the old run's callbacks do not.
        final newPriority = gallery.priority + 1;
        expect(await fixture.service.assignPriority(gallery, newPriority), isTrue);
        await fixture.service.shutdown();
        final edited = jsonDecode(await fixture.metadataFile(row).readAsString()) as Map;
        final original = jsonDecode(metadata) as Map;
        expect(edited['gallery'], {...original['gallery'] as Map, 'priority': newPriority});
        expect(jsonDecode(edited['images'] as String), savedPages);
        expect(fixture.stagingFiles, isEmpty);
      });
    });
  }

  for (final acrossAttempts in [false, true]) {
    test('a late image URL cannot replace a newer page row, after resume: $acrossAttempts', () async {
      const gid = 73;
      final row = await fixture.insertGallery(gid, 1);
      final imagePage = imagePagePath(1, gid: gid);
      final detail = fixture.network.detailHtml([imageLink(1, gid: gid).url]);
      for (var request = 0; request < 2; request++) {
        fixture.network.replyHtml('/gallery/$gid?p=0', detail);
      }
      final staleUrl = fixture.network.hold(imagePage, utf8.encode(fixture.network.imageHtml('/stale.jpg')), type: ContentType.html);
      fixture.network.replyHtml(imagePage, fixture.network.imageHtml('/current.jpg'));
      final otherInitial = acrossAttempts ? fixture.network.hold('/current.jpg', _pagePng) : null;
      final current = fixture.network.hold('/current.jpg', _bluePng);
      await fixture.start();
      await staleUrl.arrived.future.timeout(_wait);

      await _withSecondDownloadService(fixture, (firstDb, secondDb, other) async {
        if (otherInitial != null) {
          await otherInitial.arrived.future.timeout(_wait);
          await other.pauseDownloadGalleryByGid(gid);
          await other.resumeDownloadGalleryByGid(gid);
        }
        await current.arrived.future.timeout(_wait);
        final page = (await GalleryImageDao.selectImagesByGalleryId(gid)).single;

        appDb = firstDb;
        staleUrl.finish();
        await fixture.service.executor.join(withWaiting: true).timeout(_wait);
        expect((await GalleryImageDao.selectImagesByGalleryId(gid)).single, page);
        expect(fixture.network.requests, isNot(contains('/stale.jpg')));
        expect(fixture.page(row, 0).existsSync(), isFalse);

        appDb = secondDb;
        current.finish();
        await other.executor.join(withWaiting: true).timeout(_wait);
        expect(await fixture.page(row, 0).readAsBytes(), _bluePng);
        expect((await GalleryDao.selectGallery(gid))!.downloadStatusIndex, DownloadStatus.downloaded.index);
      });
    });
  }

  for (final (newUrl, freshFirst) in [
    ('/renewed.png', false),
    ('/renewed.png', true),
    ('/renewed.jpg', false),
    ('/expired.jpg', false),
  ]) {
    test('403 renews $newUrl within the same attempt, fresh response first: $freshFirst', () async {
      const gid = 94;
      final row = await fixture.insertGallery(gid, 1);
      final original = await fixture.addImage(row, 0, '/expired.jpg', hash: 'deadbeef');
      final stale = fixture.network.hold('/expired.jpg', _pagePng);
      final forbidden = fixture.network.hold('/expired.jpg', [], status: HttpStatus.forbidden);
      final href = imagePagePath(1, gid: gid);
      fixture.network.replyHtml('/gallery/$gid?p=0', fixture.network.detailHtml([href]));
      fixture.network.replyHtml(href, fixture.network.imageHtml(newUrl, hash: original.imageHash));
      final fresh = fixture.network.hold(newUrl, _bluePng);
      final events = <GalleryDownloadTerminalEvent>[];
      final notices = <GalleryDownloadNotificationSummary>[];
      addTearDown(fixture.service.terminalEvents.listen(events.add).cancel);
      addTearDown(fixture.service.notificationSummaries.listen(notices.add).cancel);
      await fixture.start();
      await stale.arrived.future.timeout(_wait);
      final taskId = fixture.service.galleryDownloadInfos[gid]!.taskId;
      await _withSecondDownloadService(fixture, (firstDb, secondDb, other) async {
        addTearDown(other.terminalEvents.listen(events.add).cancel);
        addTearDown(other.notificationSummaries.listen(notices.add).cancel);
        await forbidden.arrived.future.timeout(_wait);
        forbidden.finish();
        await fresh.arrived.future.timeout(_wait);
        final parsed = (await GalleryImageDao.selectImage(gid, 0))!;
        expect(parsed.url, '${fixture.network.origin}$newUrl');
        expect(parsed.imageHash, original.imageHash);
        expect(parsed.sourceRevision, isNot(original.sourceRevision));
        expect(path.extension(parsed.path), path.extension(newUrl));
        final readerFile = File(DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(parsed.path));
        Future<void> finishStale() async {
          appDb = firstDb;
          stale.finish();
          await fixture.service.executor.join(withWaiting: true).timeout(_wait);
        }

        Future<void> finishFresh() async {
          appDb = secondDb;
          fresh.finish();
          await other.executor.join(withWaiting: true).timeout(_wait);
          await other.shutdown();
        }

        if (freshFirst) {
          await finishFresh();
          expect(await readerFile.readAsBytes(), _bluePng);
          await finishStale();
        } else {
          await finishStale();
          expect(await readerFile.exists(), isFalse);
          expect(await GalleryImageDao.selectImage(gid, 0), parsed);
          expect((await GalleryDao.selectGallery(gid))!.downloadStatusIndex, DownloadStatus.downloading.index);
          expect(events, isEmpty);
          expect(notices, isEmpty);
          await finishFresh();
        }
        final bytes = await readerFile.readAsBytes();
        expect(bytes, _bluePng);
        final codec = await instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        expect((frame.image.width, frame.image.height), (1, 1));
        frame.image.dispose();
        codec.dispose();
        if (!path.equals(parsed.path, original.path)) {
          expect(await fixture.page(row, 0).exists(), isFalse);
        }
        await fixture.service.shutdown();
        final saved = jsonDecode(await fixture.metadataFile(row).readAsString()) as Map;
        final savedPage = (jsonDecode(saved['images'] as String) as List).single as Map;
        final finished = (await GalleryDao.selectQueueEntries(appDb, gids: [gid])).single;
        expect((finished.taskId, finished.attempt, finished.gallery.downloadStatusIndex), (taskId, 0, DownloadStatus.downloaded.index));
        expect(await GalleryImageDao.selectImage(gid, 0), parsed.copyWith(downloadStatusIndex: DownloadStatus.downloaded.index));
        expect(saved['gallery'], finished.gallery.toJson());
        expect((savedPage['url'], savedPage['path'], savedPage['downloadStatus']), (parsed.url, parsed.path, DownloadStatus.downloaded.index));
        expect(events, [(gid: gid, taskId: taskId, attempt: 0, result: GalleryDownloadTerminalResult.completed)]);
        if (Platform.isMacOS) {
          expect(notices, [(id: 'gallery-$taskId-0', completed: 1, failed: 0)]);
        }
        expect(fixture.stagingFiles, isEmpty);
      });
    });
  }

  for (final (restore, beforeParse) in [(false, false), (true, false), (true, true)]) {
    test('same-address renewal survives pause and restore: restore=$restore beforeParse=$beforeParse', () async {
      const gid = 96;
      const url = '/same.jpg';
      final row = await fixture.insertGallery(gid, 2, priority: 2);
      await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
      await fixture.page(row, 0).writeAsBytes(_pagePng);
      final original = await fixture.addImage(row, 1, url, hash: 'deadbeef');
      final href = imagePagePath(2, gid: gid);
      const group = '/gallery/$gid?p=0';
      final detail = fixture.network.detailHtml([imagePagePath(1, gid: gid), href]);
      fixture.network.reply(url, [], status: HttpStatus.forbidden);
      final held = beforeParse ? fixture.network.hold(group, utf8.encode(detail), type: ContentType.html) : fixture.network.hold(url, _bluePng);
      fixture.network.replyHtml(group, detail);
      fixture.network.replyHtml(href, fixture.network.imageHtml(url, hash: original.imageHash));
      fixture.network.reply(url, _bluePng);

      await fixture.start();
      await held.arrived.future.timeout(_wait);
      final gallery = fixture.service.galleryDownloadInfos[gid]!;
      final cache = File(path.join(fixture.root.path, cacheImageFolderName, keyToMd5(original.url)));
      await cache.create(recursive: true);
      await cache.writeAsBytes(_pagePng);
      expect((await getCachedImageFile(original.url))?.path, cache.path);
      await fixture.service.pauseDownloadGallery(gallery);
      held.finish();
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);

      final paused = (await GalleryImageDao.selectImage(gid, 1))!;
      expect(paused.url, beforeParse ? '' : original.url);
      expect(paused.sourceRevision, beforeParse ? 1 : 2);
      final metadata = jsonDecode(await fixture.metadataFile(row).readAsString()) as Map;
      final savedPage = (jsonDecode(metadata['images'] as String) as List)[1] as Map;
      expect(savedPage['downloadSourceRevision'], paused.sourceRevision);
      expect(await fixture.page(row, 1).exists(), isFalse);

      if (restore) {
        await fixture.service.deleteGallery(gallery, deleteImages: false);
        final directory = fixture.page(row, 0).parent;
        await directory.rename(path.join(directory.parent.path, '$gid - Moved backup'));
        expect(await fixture.service.restoreTasks(), 1);
      }
      final current = fixture.service.galleryDownloadInfos[gid]!;
      expect(current.taskId == gallery.taskId, !restore);
      expect((current.group, current.priority), (row.groupName, row.priority));
      expect(current.downloadProgress.hasDownloaded, [true, false]);
      final restored = (await GalleryImageDao.selectImage(gid, 1))!;
      expect((restored.url, restored.sourceRevision), (paused.url, paused.sourceRevision));
      if (restore) {
        expect(restored.path, contains('$gid - Moved backup'));
      }
      final beforeHttp = fixture.network.requests.length;
      await fixture.service.resumeDownloadGallery(current);
      await _until(() => current.downloadProgress.downloadStatus == DownloadStatus.downloaded);
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);
      expect(current.downloadProgress.downloadStatus, DownloadStatus.downloaded);
      expect(fixture.network.requests.skip(beforeHttp), beforeParse ? [group, href, url] : [url]);
      final downloaded = (await GalleryImageDao.selectImage(gid, 1))!;
      expect(downloaded.downloadStatusIndex, DownloadStatus.downloaded.index);
      final readerFile = File(DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(downloaded.path));
      expect(await readerFile.readAsBytes(), _bluePng);
      expect(await File(path.join(readerFile.parent.path, '0.jpg')).readAsBytes(), _pagePng);
      expect(await cache.readAsBytes(), _pagePng);
    });
  }

  test('old restore metadata ignores a malformed source revision without dropping its completed page', () async {
    final row = await fixture.insertGallery(96, 1, status: DownloadStatus.downloaded);
    final page = await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    await fixture.page(row, 0).writeAsBytes(_bluePng);
    await fixture.start();
    await fixture.service.deleteGallery(fixture.service.galleryDownloadInfos[row.gid]!, deleteImages: false);
    final metadata = fixture.metadataFile(row);
    final saved = jsonDecode(await metadata.readAsString()) as Map;
    final images = jsonDecode(saved['images'] as String) as List;
    images.single['downloadSourceRevision'] = 'invalid';
    await metadata.writeAsString(jsonEncode({...saved, 'images': jsonEncode(images)}));
    expect(await fixture.service.restoreTasks(), 1);
    expect(await GalleryImageDao.selectImage(row.gid, 0), page);
    expect(await fixture.page(row, 0).readAsBytes(), _bluePng);
    expect(fixture.network.requests, isEmpty);
  });

  test('keep-files deletion saves the latest peer rows before their metadata flush', () async {
    final row = await fixture.insertGallery(96, 2, status: DownloadStatus.paused);
    final neighbor = await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    await fixture.page(row, 0).writeAsBytes(_pagePng);
    final old = await fixture.addImage(row, 1, '/same.jpg');
    final unrelated = await fixture.insertGallery(97, 1, status: DownloadStatus.downloaded);
    await fixture.addImage(unrelated, 0, '/unrelated.jpg', complete: true);
    final otherMetadata = fixture.metadataFile(unrelated);
    await otherMetadata.writeAsString(jsonEncode({'gallery': unrelated.toJson(), 'images': '[null]'}));
    final otherBytes = await otherMetadata.readAsBytes();

    await fixture.start();
    final gallery = fixture.service.galleryDownloadInfos[row.gid]!;
    await fixture.service.assignPriority(gallery, 3);
    final metadata = fixture.metadataFile(row);
    final oldMetadata = await metadata.readAsBytes();
    final newPage = old.copyWith(sourceRevision: const Value(2), downloadStatusIndex: DownloadStatus.paused.index);
    await _withSecondDownloadService(fixture, (firstDb, secondDb, other) async {
      await GalleryImageDao.updateImage(newPage.toCompanion(true));
      await GalleryDao.updateGallery(row.copyWith(groupName: 'Peer group', priority: 2).toCompanion(true));
    });
    expect(await metadata.readAsBytes(), oldMetadata);

    await fixture.service.deleteGallery(gallery, deleteImages: false);
    expect(await fixture.service.restoreTasks(), 1);
    final restored = fixture.service.galleryDownloadInfos[row.gid]!;
    expect(restored.taskId, isNot(gallery.taskId));
    expect((restored.group, restored.priority), ('Peer group', 2));
    expect(await GalleryImageDao.selectImagesByGalleryId(row.gid), [neighbor, newPage]);
    expect(await fixture.page(row, 0).readAsBytes(), _pagePng);
    expect(await otherMetadata.readAsBytes(), otherBytes);
    expect(fixture.network.requests, isEmpty);
  });

  test('new settings from an older window save the current task for keep-files restore', () async {
    const gid = 95;
    final row = await fixture.insertGallery(gid, 1, status: DownloadStatus.paused);
    final page = await fixture.addImage(row, 0, '/stored.jpg', complete: true);
    final readerFile = fixture.page(row, 0);
    await readerFile.writeAsBytes(_bluePng);
    await fixture.start();
    final older = fixture.service.galleryDownloadInfos[gid]!;
    await _withSecondDownloadService(fixture, (firstDb, secondDb, other) async {
      await other.resumeDownloadGalleryByGid(gid);
      await other.executor.join(withWaiting: true).timeout(_wait);
      await other.shutdown();
    });
    final finished = (await GalleryDao.selectQueueEntries(appDb, gids: [gid])).single;
    expect((finished.taskId, finished.attempt, finished.gallery.downloadStatusIndex), (older.taskId, 1, DownloadStatus.downloaded.index));

    // An unavailable folder cannot receive a restore copy of either edit.
    final offline = await fixture.downloads.rename('${fixture.downloads.path}-offline');
    try {
      expect(await fixture.service.updateGroup(older, 'New group'), isFalse);
      expect(await fixture.service.assignPriority(older, 2), isFalse);
      expect(await GalleryDao.selectGallery(gid), finished.gallery);
      expect((older.group, older.priority), (row.groupName, row.priority));
    } finally {
      await offline.rename(fixture.downloads.path);
    }
    expect(await fixture.service.updateGroup(older, 'New group'), isTrue);
    expect(await fixture.service.assignPriority(older, 2), isTrue);
    final changed = finished.gallery.copyWith(groupName: 'New group', priority: 2);
    expect(await GalleryDao.selectGallery(gid), changed);
    expect(fixture.metadataFile(row).existsSync(), isTrue);
    expect(fixture.metadata(row), changed.toJson());

    await fixture.restart();
    final reopened = fixture.service.galleryDownloadInfos[gid]!;
    expect((reopened.group, reopened.priority), ('New group', 2));
    await fixture.service.deleteGallery(reopened, deleteImages: false);
    expect(await GalleryDao.selectGallery(gid), isNull);
    expect(await fixture.service.restoreTasks(), 1);
    final restored = (await GalleryDao.selectQueueEntries(appDb, gids: [gid])).single;
    expect(restored.taskId, isNot(finished.taskId));
    expect((restored.gallery.groupName, restored.gallery.priority), ('New group', 2));
    expect(restored.gallery.downloadStatusIndex, DownloadStatus.downloaded.index);
    expect(await GalleryImageDao.selectImage(gid, 0), page);
    expect(await readerFile.readAsBytes(), _bluePng);
    expect(fixture.network.requests, isEmpty);
  });

  test('metadata and image bytes survive a failed commit of user settings', () async {
    const gid = 95;
    final row = await fixture.insertGallery(gid, 1, status: DownloadStatus.paused);
    await fixture.addImage(row, 0, '/stored.jpg', complete: true);
    await fixture.start();
    final gallery = fixture.service.galleryDownloadInfos[gid]!;
    expect(await fixture.service.assignPriority(gallery, 3), isTrue);
    final metadata = fixture.metadataFile(row);
    final previous = await metadata.readAsBytes();
    await appDb.customStatement('PRAGMA foreign_keys = ON');
    await appDb.customStatement('''
      CREATE TABLE reject_gallery_edit (
        gid INTEGER REFERENCES gallery_downloaded_v2(gid) DEFERRABLE INITIALLY DEFERRED
      )
    ''');
    await appDb.customStatement('''
      CREATE TRIGGER reject_gallery_group AFTER UPDATE OF group_name ON gallery_downloaded_v2
      BEGIN INSERT INTO reject_gallery_edit VALUES (-1); END
    ''');
    expect(await fixture.service.updateGroup(gallery, 'Other group'), isFalse);
    expect(await GalleryDao.selectGallery(gid), row.copyWith(priority: 3));
    expect(await metadata.readAsBytes(), previous);
    expect(await fixture.page(row, 0).readAsBytes(), [30]);
    await appDb.customStatement('DROP TRIGGER reject_gallery_group');
    expect(await fixture.service.updateGroup(gallery, 'Other group'), isTrue);
    expect(fixture.metadata(row)!['groupName'], 'Other group');
    expect(fixture.network.requests, isEmpty);
    expect(fixture.stagingFiles, isEmpty);
  });

  test('relocating downloads uses the current row and the file that was actually stored', () async {
    const gid = 95;
    final row = await fixture.insertGallery(gid, 1, status: DownloadStatus.paused);
    final oldPage = await fixture.addImage(row, 0, '/old.jpg');
    await fixture.start();
    final gallery = fixture.service.galleryDownloadInfos[gid]!;
    await gallery.ensureImagesLoaded();
    final current = oldPage.copyWith(url: '${fixture.network.origin}/new.jpg', path: path.setExtension(oldPage.path, '.png'));
    await fixture.page(row, 0).parent.create(recursive: true);
    final currentFile = File(DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(current.path));
    await currentFile.writeAsBytes(_bluePng);
    await _withSecondDownloadService(fixture, (firstDb, secondDb, other) => GalleryImageDao.updateImage(current.toCompanion(true)));

    final moved = Directory(path.join(fixture.root.path, 'moved'));
    await fixture.service.runWithGalleryDownloadPathChange(() async {
      await fixture.downloads.rename(moved.path);
      await downloadSetting.saveDownloadPath(moved.path);
      await fixture.service.updateImagePathAfterDownloadPathChanged();
    });
    final latest = (await GalleryImageDao.selectImage(gid, 0))!;
    expect(latest.url, current.url);
    expect(path.extension(latest.path), '.png');
    final readerFile = File(DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(latest.path));
    expect(path.isWithin(moved.path, readerFile.path), isTrue);
    expect(await readerFile.readAsBytes(), _bluePng);
    expect(gallery.imageAtSync(0)!.path, latest.path);
    await moved.rename(fixture.downloads.path);
  });

  test('two windows that publish different pages of the same attempt complete once', () async {
    const gid = 74;
    final row = await fixture.insertGallery(gid, 2);
    await fixture.addImage(row, 0, '/split-0.jpg');
    await fixture.addImage(row, 1, '/split-1.jpg');
    final firstWins = fixture.network.hold('/split-0.jpg', _pagePng);
    final firstLoses = fixture.network.hold('/split-1.jpg', _pagePng);
    final otherLoses = fixture.network.hold('/split-0.jpg', _bluePng);
    final otherWins = fixture.network.hold('/split-1.jpg', _bluePng);
    final events = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(events.add).cancel);
    await fixture.start();
    await Future.wait([firstWins.arrived.future, firstLoses.arrived.future]).timeout(_wait);
    final gallery = fixture.service.galleryDownloadInfos[gid]!;

    await _withSecondDownloadService(fixture, (firstDb, secondDb, other) async {
      addTearDown(other.terminalEvents.listen(events.add).cancel);
      await Future.wait([otherLoses.arrived.future, otherWins.arrived.future]).timeout(_wait);
      final otherGallery = other.galleryDownloadInfos[gid]!;
      expect(otherGallery.taskId, gallery.taskId);
      appDb = firstDb;
      firstWins.finish();
      await _until(() => gallery.downloadProgress.curCount == 1);
      appDb = secondDb;
      otherWins.finish();
      await _until(() => otherGallery.downloadProgress.curCount == 1);
      expect((await GalleryDao.selectGallery(gid))!.downloadStatusIndex, DownloadStatus.downloading.index);

      otherLoses.finish();
      await _until(() => events.isNotEmpty);
      appDb = firstDb;
      firstLoses.finish();
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);
      expect(events, [(gid: gid, taskId: gallery.taskId, attempt: 0, result: GalleryDownloadTerminalResult.completed)]);
      expect((await GalleryDao.selectGallery(gid))!.downloadStatusIndex, DownloadStatus.downloaded.index);
      expect(otherGallery.downloadProgress.curCount, 2);
      expect(await fixture.page(row, 0).readAsBytes(), _pagePng);
      expect(await fixture.page(row, 1).readAsBytes(), _bluePng);
    });
  });

  test('a failed page-row update cannot publish bytes and the same attempt can retry', () async {
    const gid = 75;
    final row = await fixture.insertGallery(gid, 2);
    final neighbor = await fixture.addImage(row, 0, '/healthy.jpg', complete: true);
    final page = await fixture.addImage(row, 1, '/after-rollback.jpg');
    final target = await fixture.page(row, 1).writeAsBytes([9]);
    final failed = fixture.network.hold('/after-rollback.jpg', _pagePng);
    final retried = fixture.network.hold('/after-rollback.jpg', _bluePng);
    await appDb.customStatement('''
      CREATE TRIGGER reject_completed_page BEFORE UPDATE ON image
      WHEN new.gid = $gid AND new.serialNo = 1 AND new.downloadStatusIndex = ${DownloadStatus.downloaded.index}
      BEGIN SELECT RAISE(ABORT, 'synthetic page write failure'); END
    ''');
    final events = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(events.add).cancel);
    await fixture.start();
    await failed.arrived.future.timeout(_wait);
    final gallery = fixture.service.galleryDownloadInfos[gid]!;
    failed.finish();
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    expect(await target.readAsBytes(), [9]);
    expect(await GalleryImageDao.selectImagesByGalleryId(gid), [neighbor, page]);
    expect(gallery.downloadProgress.curCount, 1);
    expect(events, isEmpty);
    expect(fixture.stagingFiles, isEmpty);

    await appDb.customStatement('DROP TRIGGER reject_completed_page');
    expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.queued);
    await retried.arrived.future.timeout(_wait);
    retried.finish();
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    expect(await target.readAsBytes(), _bluePng);
    expect(await fixture.page(row, 0).readAsBytes(), [30]);
    expect(events, [(gid: gid, taskId: gallery.taskId, attempt: 0, result: GalleryDownloadTerminalResult.completed)]);
  });

  test('a short SQLite writer conflict does not strand a ready page', () async {
    const gid = 76;
    final row = await fixture.insertGallery(gid, 1);
    await fixture.addImage(row, 0, '/contended.jpg');
    final transfer = fixture.network.hold('/contended.jpg', _bluePng);
    await fixture.start();
    await transfer.arrived.future.timeout(_wait);
    final other = AppDb();
    try {
      await other.customStatement('BEGIN IMMEDIATE');
      final unlocked = Future<void>.delayed(const Duration(milliseconds: 80), () => other.customStatement('ROLLBACK'));
      transfer.finish();
      await unlocked;
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);
      expect(await fixture.page(row, 0).readAsBytes(), _bluePng);
      expect((await GalleryDao.selectGallery(gid))!.downloadStatusIndex, DownloadStatus.downloaded.index);
    } finally {
      await other.close();
    }
  });

  for (final (label, status, type) in [
    ('HTTP 200', HttpStatus.ok, null),
    ('HTTP 403', HttpStatus.forbidden, null),
    ('site quota response', HttpStatus.ok, ContentType.html),
  ]) {
    test('a late $label cannot modify a replacement task from another SQLite connection', () async {
      downloadSetting.activeGalleryLimit.value = 1;
      final row = await fixture.insertGallery(10, 2);
      await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
      await fixture.addImage(row, 1, '/old.jpg');
      final bytes = type == null ? [4, 5, 6] : utf8.encode(_quotaExceeded);
      final transfer = fixture.network.hold('/old.jpg', bytes, status: status, type: type, ignoreCancellation: true);
      final outcomes = <GalleryDownloadTerminalEvent>[];
      addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);

      await fixture.start();
      await transfer.arrived.future;
      final gallery = fixture.service.galleryDownloadInfos[10]!;
      expect(await fixture.service.updateGroup(gallery, 'old task group'), isTrue);
      final db = appDb;
      final before = (await GalleryDao.selectQueueEntries(db, gids: [row.gid])).single;
      final other = AppDb();
      late final ImageData newImage;
      try {
        appDb = other;
        await other.transaction(() async {
          await GalleryImageDao.deleteImagesWithGid(row.gid);
          await GalleryDao.deleteGallery(row.gid);
          await GalleryDao.insertGalleryIfAbsent(row.copyWith(token: '9876543210'));
          await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
          newImage = await fixture.addImage(row, 1, '/new.jpg');
        });
        expect((await GalleryDao.selectQueueEntries(other, gids: [row.gid])).single.taskId, isNot(before.taskId));
      } finally {
        appDb = db;
        await other.close();
      }
      final metadata = File(path.join(fixture.page(row, 0).parent.path, GalleryDownloadService.metadataFileName));
      const replacementMetadata = '{"owner":"replacement task"}';
      await metadata.writeAsString(replacementMetadata);

      if (status == HttpStatus.ok && type == null) {
        final replacement = (await GalleryDao.selectQueueEntries(db, gids: [row.gid])).single;
        await fixture.service.pauseDownloadGallery(gallery);
        await fixture.service.resumeDownloadGallery(gallery);
        await fixture.service.reDownloadImage(row.gid, 1);
        expect(await fixture.service.updateGroup(gallery, 'stale group'), isFalse);
        expect(await fixture.service.assignPriority(gallery, 2), isFalse);
        await fixture.service.deleteGallery(gallery);
        await fixture.service.reDownloadGallery(gallery);
        expect((await GalleryDao.selectQueueEntries(db, gids: [row.gid])).single, replacement);
        expect(await fixture.page(row, 0).readAsBytes(), [30]);
      }

      transfer.finish();
      await fixture.service.executor.join(withWaiting: true);
      await fixture.service.shutdown();

      expect(await metadata.readAsString(), replacementMetadata);
      expect((await GalleryImageDao.selectImagesByGalleryId(10)).last, newImage);
      expect(await fixture.page(row, 1).exists(), isFalse);
      expect(gallery.downloadProgress.curCount, 1);
      expect(outcomes, isEmpty);
      expect(fixture.stagingFiles, isEmpty);
      expect(fixture.network.requests, ['/old.jpg']);
    });
  }

  test('replaces only the original page while late bytes keep writing to the old attempt', () async {
    final first = await fixture.insertGallery(10, 3);
    final second = await fixture.insertGallery(20, 1);
    final preceding = await fixture.addImage(first, 0, '/neighbor.jpg', complete: true);
    await fixture.addImage(first, 1, '/target.jpg');
    await fixture.addImage(first, 2, '/after.jpg');
    await fixture.addImage(second, 0, '/other.jpg');
    final old = fixture.network.hold('/target.jpg', [1, 2, 3], sendFirstByte: true, ignoreCancellation: true);
    final replacement = fixture.network.hold('/target.jpg', [5, 6, 7]);
    final after = fixture.network.hold('/after.jpg', [8]);
    final other = fixture.network.hold('/other.jpg', [9]);

    await fixture.start();
    await Future.wait([old.writing.future, after.arrived.future, other.arrived.future]);
    final oldStagePath = Platform.isMacOS
        ? fixture.page(first, 1).parent.listSync().whereType<File>().singleWhere((file) => file.path.endsWith('.part') && file.lengthSync() == 1).path
        : old.destination!;
    final gallery = fixture.service.galleryDownloadInfos[10]!;
    await gallery.retainImages(owner: 'test reader');

    expect(await fixture.service.retryIncompletePage(gallery, 0), DownloadPageRetryResult.completed);
    expect(await fixture.service.retryIncompletePage(gallery, -1), DownloadPageRetryResult.unavailable);
    expect(await fixture.service.retryIncompletePage(gallery, 3), DownloadPageRetryResult.unavailable);
    expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.queued);
    expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.alreadyQueued);
    expect(fixture.service.isPageRetryInProgress(gallery, 1), isTrue);
    expect(old.token?.isCancelled, isTrue);
    await replacement.arrived.future;

    expect(await fixture.service.updateGroup(gallery, 'other group'), isTrue);
    gallery.releaseImages(owner: 'test reader');
    replacement.finish();
    await _until(() => gallery.downloadProgress.curCount == 2);
    final finalPage = fixture.page(first, 1);
    expect(await finalPage.readAsBytes(), [5, 6, 7]);
    expect(gallery.downloadProgress.downloadStatus, DownloadStatus.downloading);
    expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.completed);
    expect(await fixture.page(first, 0).readAsBytes(), [30]);
    expect((await GalleryImageDao.selectImagesByGalleryId(10)).first, preceding);

    old.finish();
    await _until(() => !File(oldStagePath).existsSync());
    expect(await finalPage.readAsBytes(), [5, 6, 7]);
    expect(gallery.downloadProgress.curCount, 2);
    expect(gallery.speedComputer.getImageDownloadedBytes(1), 3);
    final transfer = gallery.speedComputer;
    after.finish();
    other.finish();
    await fixture.service.executor.join(withWaiting: true);
    expect(gallery.downloadProgress.curCount, 3);
    expect(gallery.downloadProgress.downloadStatus, DownloadStatus.downloaded);
    expect(gallery.downloadProgress.hasDownloaded, [true, true, true]);
    expect(gallery.retainedTransferSlots, 0);
    expect(transfer.isActive(), isFalse);
    expect(transfer.downloadedBytes, 0);
    expect(gallery.speedComputer.getImageDownloadedBytes(1), 0);
    expect(gallery.retainedTransferSlots, 0);
    expect(fixture.service.isPageRetryInProgress(gallery, 1), isFalse);
    expect(await finalPage.readAsBytes(), [5, 6, 7]);
    expect(await fixture.page(first, 2).readAsBytes(), [8]);
    expect(await fixture.page(second, 0).readAsBytes(), [9]);
    expect(fixture.network.requests, unorderedEquals(['/target.jpg', '/target.jpg', '/after.jpg', '/other.jpg']));
    expect(fixture.stagingFiles, isEmpty);

    final galleryRows = await GalleryDao.selectGalleries();
    expect(galleryRows.map((row) => row.downloadStatusIndex), everyElement(DownloadStatus.downloaded.index));
    await _until(() => fixture.metadata(first)?['downloadStatusIndex'] == DownloadStatus.downloaded.index);
    expect(fixture.metadata(first)?['groupName'], 'other group');
    expect((await GalleryImageDao.selectImagesByGalleryId(10)).map((row) => row.downloadStatusIndex), everyElement(DownloadStatus.downloaded.index));
  });

  test('retries missing href, invalidates a 403 URL and ignores the old parser response', () async {
    final row = await fixture.insertGallery(10, 2);
    await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    final page = imagePagePath(2, gid: row.gid);
    final stale = fixture.network.hold(
      '/gallery/10?p=0',
      utf8.encode(fixture.network.detailHtml([imageLink(1, gid: row.gid).url, imageLink(2, gid: row.gid).url])),
      type: ContentType.html,
      ignoreCancellation: true,
    );
    fixture.network.replyHtml('/gallery/10?p=0', fixture.network.detailHtml(['/unexpected/0', imageLink(2, gid: row.gid).url]));
    fixture.network.replyHtml(page, fixture.network.imageHtml('/expired.jpg'));
    fixture.network.reply('/expired.jpg', [], status: HttpStatus.forbidden);
    fixture.network.replyHtml('$page?nl=reload', fixture.network.imageHtml('/valid.jpg'));
    final transfer = fixture.network.hold('/valid.jpg', [42]);

    await fixture.start();
    await stale.arrived.future;
    final gallery = fixture.service.galleryDownloadInfos[10]!;
    expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.queued);
    await transfer.arrived.future;
    stale.finish();
    await stale.received.future;
    expect(stale.token?.isCancelled, isTrue);
    transfer.finish();
    await _until(() => gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded);
    await fixture.service.executor.join(withWaiting: true);

    expect(fixture.network.requests, ['/gallery/10?p=0', '/gallery/10?p=0', page, '/expired.jpg', '$page?nl=reload', '/valid.jpg']);
    expect(gallery.imageHrefs[0], isNull);
    expect(gallery.imageHrefs[1]?.href, imageLink(2, gid: row.gid).url);
    expect(gallery.downloadProgress.curCount, 2);
    expect(await fixture.page(row, 1).readAsBytes(), [42]);
    expect((await GalleryImageDao.selectImagesByGalleryId(10))[1].url, endsWith('/valid.jpg'));
  });

  test('ordinary sparse downloads leave a missing original untouched and fetch the known original once', () async {
    downloadSetting.downloadTaskConcurrency.value = 1;
    final row = await fixture.insertGallery(10, 12);
    final completed = [
      for (var page = 1; page <= row.pageCount; page++)
        if (page != 3 && page != 9) await fixture.addImage(row, page - 1, '/body-$page.jpg', complete: true, hash: imageHash(page)),
    ];
    await fixture.page(row, 2).writeAsBytes([6, 1]);
    final modified = await fixture.page(row, 2).lastModified();
    const group = '/gallery/10?p=0';
    final page9 = imagePagePath(9, gid: row.gid);
    fixture.network.replyHtml(
      group,
      fixture.network.detailHtml([
        imageLink(1, gid: row.gid).url,
        imageLink(2, gid: row.gid).url,
        imageLink(3, gid: 99).url,
        page9,
        imageLink(12, gid: row.gid).url,
      ], count: row.pageCount),
    );
    fixture.network.replyHtml(page9, fixture.network.imageHtml('/body-9.jpg', hash: imageHash(9)));
    fixture.network.reply('/body-9.jpg', _bluePng);

    await fixture.start();
    await _until(() => fixture.service.galleryDownloadInfos[row.gid]?.downloadProgress.curCount == 11);
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    final gallery = fixture.service.galleryDownloadInfos[row.gid]!;
    expect(fixture.network.requests, [group, page9, '/body-9.jpg']);
    expect(fixture.network.detailCacheReads, [true]);
    expect(await fixture.page(row, 2).readAsBytes(), [6, 1]);
    expect(await fixture.page(row, 2).lastModified(), modified);
    expect(await fixture.page(row, 8).readAsBytes(), _bluePng);
    expect(gallery.imageHrefs[2], isNull);
    expect(gallery.imageHrefs[8]?.href, page9);
    expect(gallery.downloadProgress.hasDownloaded[2], isFalse);
    expect(gallery.downloadProgress.curCount, 11);
    expect(gallery.downloadProgress.downloadStatus, DownloadStatus.downloading);
    final rows = await GalleryImageDao.selectImagesByGalleryId(row.gid);
    expect(rows.where((image) => image.serialNo != 8), completed);
    expect(rows.singleWhere((image) => image.serialNo == 8).imageHash, imageHash(9));
    expect((await GalleryDao.selectGallery(row.gid))?.downloadStatusIndex, DownloadStatus.downloading.index);
    await _until(() => fixture.metadata(row)?['downloadStatusIndex'] == DownloadStatus.downloading.index);
    expect(fixture.stagingFiles, isEmpty);
  });

  test('a prioritized missing original stays retryable after a superseded group response', () async {
    final row = await fixture.insertGallery(10, 12);
    final completed = [
      for (var page = 1; page <= row.pageCount; page++)
        if (page != 3) await fixture.addImage(row, page - 1, '/body-$page.jpg', complete: true, hash: imageHash(page)),
    ];
    final target = fixture.page(row, 2);
    final neighbor = fixture.page(row, 8);
    await target.writeAsBytes([6, 1]);
    await neighbor.writeAsBytes(_bluePng);
    final targetTime = await target.lastModified();
    final neighborTime = await neighbor.lastModified();
    const group = '/gallery/10?p=0';
    String html(List<int> pages) =>
        fixture.network.detailHtml(pages.map((page) => imageLink(page, gid: row.gid).url), count: row.pageCount);
    final stale = fixture.network.hold(group, utf8.encode(html([1, 2, 3, 9, 12])), type: ContentType.html, ignoreCancellation: true);
    fixture.network.replyHtml(group, html([1, 2, 9, 12]));

    await fixture.start();
    await stale.arrived.future.timeout(_wait);
    final gallery = fixture.service.galleryDownloadInfos[row.gid]!;
    expect(await fixture.service.updateGroup(gallery, 'Before sparse retry'), isTrue);
    await _until(() => fixture.metadata(row)?['groupName'] == 'Before sparse retry');
    final before = await fixture.metadataFile(row).readAsBytes();
    expect(await fixture.service.retryIncompletePage(gallery, 2), DownloadPageRetryResult.queued);
    expect(await fixture.service.retryIncompletePage(gallery, 2), DownloadPageRetryResult.alreadyQueued);
    await _until(() => fixture.network.requests.length == 2 && !fixture.service.isPageRetryInProgress(gallery, 2));
    expect(stale.token?.isCancelled, isTrue);
    stale.finish();
    await stale.received.future.timeout(_wait);
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);

    expect(fixture.network.requests, [group, group]);
    expect(gallery.imageHrefs[2], isNull);
    expect(gallery.imageHrefs[8], isNull);
    expect(await target.readAsBytes(), [6, 1]);
    expect(await target.lastModified(), targetTime);
    expect(await neighbor.readAsBytes(), _bluePng);
    expect(await neighbor.lastModified(), neighborTime);
    expect(await GalleryImageDao.selectImagesByGalleryId(row.gid), completed);
    expect(await fixture.metadataFile(row).readAsBytes(), before);
    expect(gallery.downloadProgress.curCount, 11);
    expect(gallery.downloadProgress.hasDownloaded[2], isFalse);
    expect(gallery.downloadProgress.downloadStatus, DownloadStatus.downloading);
    expect(fixture.stagingFiles, isEmpty);

    final page3 = imagePagePath(3, gid: row.gid);
    fixture.network.replyHtml(group, html([1, 2, 3, 9, 12]));
    fixture.network.replyHtml(page3, fixture.network.imageHtml('/body-3.jpg', hash: imageHash(3)));
    fixture.network.reply('/body-3.jpg', _pagePng);
    expect(await fixture.service.retryIncompletePage(gallery, 2), DownloadPageRetryResult.queued);
    await _until(() => gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded);
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    expect(fixture.network.requests, [group, group, group, page3, '/body-3.jpg']);
    expect(fixture.network.detailCacheReads, [true, false, false]);
    expect(await target.readAsBytes(), _pagePng);
    expect(await neighbor.readAsBytes(), _bluePng);
    expect(await neighbor.lastModified(), neighborTime);
    expect(gallery.downloadProgress.curCount, 12);
    expect((await GalleryDao.selectGallery(row.gid))?.downloadStatusIndex, DownloadStatus.downloaded.index);
    final repaired = (await GalleryImageDao.selectImagesByGalleryId(row.gid)).singleWhere((image) => image.serialNo == 2);
    expect(repaired.imageHash, imageHash(3));
    expect(repaired.downloadStatusIndex, DownloadStatus.downloaded.index);
    await _until(() => fixture.metadata(row)?['downloadStatusIndex'] == DownloadStatus.downloaded.index);
    expect(await fixture.service.retryIncompletePage(gallery, 2), DownloadPageRetryResult.completed);
    expect(fixture.stagingFiles, isEmpty);
  });

  test('prioritized retry can use a known original while thumbnail discovery is superseded', () async {
    final row = await fixture.insertGallery(10, 12);
    for (var page = 1; page <= row.pageCount; page++) {
      if (page != 3) {
        await fixture.addImage(row, page - 1, '/body-$page.jpg', complete: true);
      }
    }
    const group = '/gallery/10?p=0';
    final old = fixture.network.hold(
      group,
      utf8.encode(fixture.network.detailHtml([imageLink(9, gid: row.gid).url], count: row.pageCount)),
      type: ContentType.html,
      ignoreCancellation: true,
    );
    final page3 = imagePagePath(3, gid: row.gid);
    fixture.network.replyHtml(page3, fixture.network.imageHtml('/body-3.jpg', hash: imageHash(3)));
    fixture.network.reply('/body-3.jpg', _pagePng);
    await fixture.start();
    await old.arrived.future.timeout(_wait);
    final gallery = fixture.service.galleryDownloadInfos[row.gid]!;
    gallery.imageHrefs[2] = GalleryThumbnail(href: imageLink(3, gid: row.gid).url, isLarge: true, thumbUrl: '');
    expect(await fixture.service.retryIncompletePage(gallery, 2), DownloadPageRetryResult.queued);
    await _until(() => gallery.downloadProgress.curCount == 12);
    old.finish();
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    expect(fixture.network.requests, [group, page3, '/body-3.jpg']);
    expect(await fixture.page(row, 2).readAsBytes(), _pagePng);
    expect(await fixture.page(row, 8).readAsBytes(), [30]);
    expect(gallery.imageHrefs[8], isNull);
    expect(fixture.stagingFiles, isEmpty);
  });

  test('moves one waiting page ahead without exceeding the queue concurrency', () async {
    downloadSetting.downloadTaskConcurrency.value = 1;
    final row = await fixture.insertGallery(10, 3);
    for (var serial = 0; serial < 3; serial++) {
      await fixture.addImage(row, serial, '/page-$serial.jpg');
    }
    final first = fixture.network.hold('/page-0.jpg', [10]);
    fixture.network.reply('/page-1.jpg', [11]);
    fixture.network.reply('/page-2.jpg', [12]);

    await fixture.start();
    await first.arrived.future;
    final gallery = fixture.service.galleryDownloadInfos[10]!;
    expect(await fixture.service.retryIncompletePage(gallery, 2), DownloadPageRetryResult.queued);
    expect(fixture.service.executor.runningCount, 1);
    expect(fixture.network.requests, ['/page-0.jpg']);
    first.finish();
    await _until(() => gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded);

    expect(fixture.network.requests, ['/page-0.jpg', '/page-2.jpg', '/page-1.jpg']);
    expect(gallery.downloadProgress.curCount, 3);
    expect(await fixture.page(row, 2).readAsBytes(), [12]);
  });

  test('pause invalidates a retry and an earlier attempt cannot touch a recreated GID', () async {
    final row = await fixture.insertGallery(10, 1);
    await fixture.addImage(row, 0, '/old.jpg');
    final old = fixture.network.hold('/old.jpg', [1, 2], sendFirstByte: true, ignoreCancellation: true);
    final replacement = fixture.network.hold('/old.jpg', [3, 4], sendFirstByte: true, ignoreCancellation: true);
    fixture.network.replyHtml('/gallery/10?p=0', fixture.network.detailHtml([imageLink(1, gid: row.gid).url]));
    fixture.network.replyHtml(imagePagePath(1, gid: row.gid), fixture.network.imageHtml('/recreated.jpg'));
    fixture.network.reply('/recreated.jpg', [90]);

    await fixture.start();
    await old.writing.future;
    final gallery = fixture.service.galleryDownloadInfos[10]!;
    expect(await fixture.service.retryIncompletePage(gallery, 0), DownloadPageRetryResult.queued);
    await replacement.writing.future;
    await fixture.service.pauseDownloadGallery(gallery);
    expect(await fixture.service.retryIncompletePage(gallery, 0), DownloadPageRetryResult.paused);
    expect(fixture.service.isPageRetryInProgress(gallery, 0), isFalse);
    expect((await GalleryImageDao.selectImagesByGalleryId(10)).single.downloadStatusIndex, DownloadStatus.paused.index);
    expect(fixture.page(row, 0).existsSync(), isFalse);
    expect(gallery.downloadProgress.curCount, 0);

    await fixture.service.reDownloadGallery(gallery);
    final recreated = fixture.service.galleryDownloadInfos[10]!;
    expect(recreated, isNot(same(gallery)));
    expect(await fixture.service.retryIncompletePage(gallery, 0), DownloadPageRetryResult.unavailable);
    await _until(() => recreated.downloadProgress.downloadStatus == DownloadStatus.downloaded);

    replacement.finish();
    old.finish();
    await fixture.service.executor.join(withWaiting: true);
    expect(await fixture.page(row, 0).readAsBytes(), [90]);
    expect(recreated.downloadProgress.curCount, 1);
    expect((await GalleryImageDao.selectImagesByGalleryId(10)).single.url, endsWith('/recreated.jpg'));
    expect(fixture.stagingFiles, isEmpty);
  });

  test('site quota still pauses the queue and there are no more writes after close', () async {
    downloadSetting.activeGalleryLimit.value = 2;
    final limited = await fixture.insertGallery(10, 1);
    final other = await fixture.insertGallery(20, 1);
    final waiting = await fixture.holdGallery(30, 2);
    await fixture.addImage(limited, 0, '/limited.jpg');
    await fixture.addImage(other, 0, '/other.jpg');
    final pending = fixture.network.hold('/limited.jpg', [1], ignoreCancellation: true);
    final unaffected = fixture.network.hold('/other.jpg', [8], ignoreCancellation: true);
    fixture.network.replyHtml('/limited.jpg', _quotaExceeded);
    final outcomes = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);

    await fixture.start();
    await Future.wait([pending.arrived.future, unaffected.arrived.future]);
    final gallery = fixture.service.galleryDownloadInfos[10]!;
    final otherGallery = fixture.service.galleryDownloadInfos[20]!;
    expect(await fixture.service.retryIncompletePage(gallery, 0), DownloadPageRetryResult.queued);
    await _until(
      () => gallery.downloadProgress.downloadStatus == DownloadStatus.paused && otherGallery.downloadProgress.downloadStatus == DownloadStatus.paused,
    );
    expect(await fixture.service.retryIncompletePage(otherGallery, 0), DownloadPageRetryResult.paused);
    expect((await GalleryDao.selectGalleries()).map((row) => row.downloadStatusIndex), everyElement(DownloadStatus.paused.index));
    expect(fixture.page(limited, 0).existsSync(), isFalse);
    expect(fixture.activity(30), GalleryDownloadActivity.paused);
    expect(waiting.first.arrived.isCompleted, isFalse);
    await _until(() => outcomes.isNotEmpty);
    expect(outcomes, [(gid: 10, taskId: fixture.service.galleryDownloadInfos[10]!.taskId, attempt: 0, result: GalleryDownloadTerminalResult.failed)]);

    final resumed = fixture.network.hold('/limited.jpg', [2], ignoreCancellation: true);
    final closing = fixture.network.hold('/limited.jpg', [3], ignoreCancellation: true);
    await fixture.service.resumeDownloadGallery(gallery);
    await resumed.arrived.future;
    expect(await fixture.service.retryIncompletePage(gallery, 0), DownloadPageRetryResult.queued);
    await closing.arrived.future;
    await Get.delete<GalleryDownloadService>(force: true);
    expect(await fixture.service.retryIncompletePage(gallery, 0), DownloadPageRetryResult.unavailable);
    pending.finish();
    unaffected.finish();
    resumed.finish();
    closing.finish();
    await fixture.service.shutdown();

    expect(gallery.downloadProgress.curCount, 0);
    expect(fixture.page(limited, 0).existsSync(), isFalse);
    expect(fixture.page(other, 0).existsSync(), isFalse);
    expect((await GalleryImageDao.selectImagesByGalleryId(10)).single.downloadStatusIndex, DownloadStatus.downloading.index);
    expect(outcomes, [(gid: 10, taskId: fixture.service.galleryDownloadInfos[10]!.taskId, attempt: 0, result: GalleryDownloadTerminalResult.failed)]);
    expect(fixture.stagingFiles, isEmpty);
  });

  test('the existing re-download action can replace a completed page', () async {
    final row = await fixture.insertGallery(10, 2, status: DownloadStatus.downloaded);
    final neighbor = await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    await fixture.addImage(row, 1, '/old.jpg', complete: true);
    final page = imagePagePath(2, gid: row.gid);
    fixture.network.replyHtml('/gallery/10?p=0', fixture.network.detailHtml([imageLink(1, gid: row.gid).url, imageLink(2, gid: row.gid).url]));
    fixture.network.replyHtml(page, fixture.network.imageHtml('/new.jpg'));
    final transfer = fixture.network.hold('/new.jpg', [31]);

    final outcomes = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);
    await fixture.start();
    final gallery = fixture.service.galleryDownloadInfos[10]!;
    final previous = gallery.downloadProgress.hasDownloaded;
    previous[0] = false;
    expect(gallery.downloadProgress.hasDownloaded, [true, true]);
    await fixture.service.reDownloadImage(10, 1);
    await transfer.arrived.future.timeout(_wait);
    expect(gallery.downloadProgress.curCount, 1);
    expect(gallery.downloadProgress.hasDownloaded, [true, false]);
    transfer.finish();
    await _until(() => gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded);
    expect(gallery.downloadProgress.curCount, 2);
    expect(GalleryDownloadProgress.fromJson(gallery.downloadProgress.toJson()).hasDownloaded, [true, true]);
    expect(gallery.imageHrefs[1]?.href, imageLink(2, gid: row.gid).url);
    expect(gallery.retainedTransferSlots, gallery.pageCount);
    expect(fixture.network.requests, ['/gallery/10?p=0', page, '/new.jpg']);
    expect(await fixture.page(row, 0).readAsBytes(), [30]);
    expect(await fixture.page(row, 1).readAsBytes(), [31]);
    expect((await GalleryImageDao.selectImagesByGalleryId(10)).first, neighbor);
    expect(outcomes, isEmpty);
  });

  for (final fromOldGallery in [false, true]) {
    for (final readable in [false, true]) {
      test('publishes a readable reused page: oldGallery=$fromOldGallery readable=$readable', () async {
        final old = fromOldGallery ? await fixture.insertGallery(10, 1, status: DownloadStatus.downloaded) : null;
        final next = await fixture.insertGallery(20, 1, oldGalleryUrl: old?.galleryUrl);
        final page = await fixture.addImage(next, 0, '/new.jpg', hash: 'matching-page');
        final File candidate;
        if (old != null) {
          await fixture.addImage(old, 0, '/old.jpg', complete: true, hash: page.imageHash);
          candidate = fixture.page(old, 0);
        } else {
          candidate = File(path.join(fixture.root.path, cacheImageFolderName, keyToMd5(page.url)));
          await candidate.create(recursive: true);
        }
        final candidateBytes = readable ? _pagePng : _pagePng.sublist(0, 33);
        await candidate.writeAsBytes(candidateBytes);
        final network = fixture.network.hold('/new.jpg', _bluePng);
        final terminal = <GalleryDownloadTerminalEvent>[];
        final summaries = <GalleryDownloadNotificationSummary>[];
        addTearDown(fixture.service.terminalEvents.listen(terminal.add).cancel);
        addTearDown(fixture.service.notificationSummaries.listen(summaries.add).cancel);

        await fixture.start();
        if (!readable) {
          await network.arrived.future.timeout(_wait);
          if (old != null) {
            final source = fixture.service.galleryDownloadInfos[old.gid]!;
            await source.retainImages(owner: 'detail');
            source.releaseImages(owner: 'detail');
            expect(source.imageAtSync(0)?.imageHash, page.imageHash);
          }
          expect(await fixture.page(next, 0).exists(), isFalse);
          expect(await GalleryImageDao.selectImage(next.gid, 0), page);
          expect(terminal, isEmpty);
          expect(summaries, isEmpty);
          network.finish();
        }
        await _until(() => fixture.service.galleryDownloadInfos[next.gid]?.downloadProgress.downloadStatus == DownloadStatus.downloaded);
        await fixture.service.executor.join(withWaiting: true).timeout(_wait);
        expect(fixture.network.requests, readable ? isEmpty : ['/new.jpg']);
        expect(await candidate.readAsBytes(), candidateBytes);
        expect(await fixture.page(next, 0).readAsBytes(), readable ? _pagePng : _bluePng);
        if (old != null) {
          final source = fixture.service.galleryDownloadInfos[old.gid]!;
          expect(source.imagesRetained, isFalse);
          expect(source.images, isNull);
          expect(source.coverImage?.imageHash, page.imageHash);
        }
        expect(await GalleryImageDao.selectImage(next.gid, 0), page.copyWith(downloadStatusIndex: DownloadStatus.downloaded.index));
        expect(terminal.single.result, GalleryDownloadTerminalResult.completed);
        if (Platform.isMacOS) {
          expect(summaries.map((summary) => (summary.completed, summary.failed)), [(1, 0)]);
        }
        expect(fixture.stagingFiles, isEmpty);
      });
    }
  }

  test('a truncated cache stays incomplete after a disconnected transfer and can retry the original page', () async {
    final row = await fixture.insertGallery(20, 2);
    final neighbor = await fixture.addImage(row, 0, '/neighbor.jpg', complete: true);
    await fixture.page(row, 0).writeAsBytes(_pagePng);
    final target = await fixture.addImage(row, 1, '/target.jpg');
    final cache = File(path.join(fixture.root.path, cacheImageFolderName, keyToMd5(target.url)));
    await cache.create(recursive: true);
    final truncated = _pagePng.sublist(0, 33);
    await cache.writeAsBytes(truncated);
    final manualFile = File(path.setExtension(fixture.page(row, 1).path, '.png'));
    await manualFile.writeAsBytes(_pagePng);

    final detail = '/gallery/${row.gid}?p=0';
    final neighborHref = imagePagePath(1, gid: row.gid);
    final targetHref = imagePagePath(2, gid: row.gid);
    fixture.network.disconnect('/target.jpg');
    fixture.network.replyHtml(detail, fixture.network.detailHtml([neighborHref], count: 2));
    final terminals = <GalleryDownloadTerminalEvent>[];
    final summaries = <GalleryDownloadNotificationSummary>[];
    addTearDown(fixture.service.terminalEvents.listen(terminals.add).cancel);
    addTearDown(fixture.service.notificationSummaries.listen(summaries.add).cancel);

    await fixture.start();
    await _until(() => fixture.network.requests.contains(detail));
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    final gallery = fixture.service.galleryDownloadInfos[row.gid]!;
    expect(gallery.downloadProgress.hasDownloaded, [true, false]);
    expect((await GalleryImageDao.selectImage(row.gid, 1))?.downloadStatusIndex, DownloadStatus.downloading.index);
    expect(fixture.page(row, 1).existsSync(), isFalse);
    expect(terminals, isEmpty);
    expect(summaries, isEmpty);
    expect(fixture.network.requests, ['/target.jpg', detail]);

    fixture.network.replyHtml(detail, fixture.network.detailHtml([neighborHref, targetHref]));
    fixture.network.replyHtml(targetHref, fixture.network.imageHtml('/target.jpg'));
    fixture.network.reply('/target.jpg', _bluePng);
    expect(await fixture.service.retryIncompletePage(gallery, 1), DownloadPageRetryResult.queued);
    await _until(() => gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded);
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    expect(fixture.network.requests, ['/target.jpg', detail, detail, targetHref, '/target.jpg']);
    expect(gallery.downloadProgress.downloadStatus, DownloadStatus.downloaded);
    expect(await fixture.page(row, 1).readAsBytes(), _bluePng);
    expect(await fixture.page(row, 0).readAsBytes(), _pagePng);
    expect(await GalleryImageDao.selectImage(row.gid, 0), neighbor);
    expect(await manualFile.readAsBytes(), _pagePng);
    expect(await cache.readAsBytes(), truncated);
    expect(terminals.single.result, GalleryDownloadTerminalResult.completed);
    if (Platform.isMacOS) {
      expect(summaries.map((summary) => (summary.completed, summary.failed)), [(1, 0)]);
    }
  });

  test('creation is reported before a fast terminal event and same GID replacement has a different identity', () async {
    const gid = 51;
    final url = imageLink(1, gid: gid);
    const detailPath = '/gallery/$gid?p=0';
    final request = GalleryDownloadRequest(
      gid: gid,
      token: '0123456789',
      title: 'Synthetic identity check',
      category: 'Non-H',
      pageCount: 1,
      galleryUrl: '${fixture.network.origin}/gallery/$gid',
      publishTime: '2026-01-01 00:00:00',
      downloadOriginalImage: false,
      group: 'Test group',
      tags: '',
    );
    await fixture.start();
    final creations = <GalleryDownloadTaskIdentity>[];
    final terminal = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen((event) {
      expect(creations, contains((gid: event.gid, taskId: event.taskId)));
      terminal.add(event);
    }).cancel);

    fixture.network.replyHtml(detailPath, fixture.network.detailHtml([url.url]));
    fixture.network.replyHtml(imagePagePath(1, gid: gid), fixture.network.imageHtml('/first.jpg'));
    fixture.network.reply('/first.jpg', _pagePng);
    final first = await fixture.service.downloadGallery(request, onCreated: creations.add);
    await _until(() => terminal.length == 1);
    expect(first.task, creations.single);
    expect(terminal.single, (gid: gid, taskId: first.task!.taskId, attempt: 0, result: GalleryDownloadTerminalResult.completed));
    expect((await GalleryDao.selectGallery(gid, taskId: first.task!.taskId))!.downloadStatusIndex, DownloadStatus.downloaded.index);

    await fixture.service.deleteGalleryByGid(gid);
    fixture.network.replyHtml(detailPath, fixture.network.detailHtml([url.url]));
    fixture.network.replyHtml(imagePagePath(1, gid: gid), fixture.network.imageHtml('/second.jpg'));
    fixture.network.replyHtml('/second.jpg', _quotaExceeded);
    final replacement = await fixture.service.downloadGallery(request, onCreated: creations.add);
    await _until(() => terminal.length == 2);
    expect(replacement.task, creations.last);
    expect(replacement.task!.taskId, isNot(first.task!.taskId));
    expect(terminal.last, (gid: gid, taskId: replacement.task!.taskId, attempt: 0, result: GalleryDownloadTerminalResult.failed));
    expect(await GalleryDao.selectGallery(gid, taskId: first.task!.taskId), isNull);
    expect((await GalleryDao.selectGallery(gid, taskId: replacement.task!.taskId))!.downloadStatusIndex, DownloadStatus.paused.index);
  });

  test('a late site error cannot pause a newer persisted attempt for the same task', () async {
    downloadSetting.activeGalleryLimit.value = 1;
    final row = await fixture.insertGallery(10, 1);
    await fixture.addImage(row, 0, '/late-quota.jpg');
    final error = fixture.network.hold('/late-quota.jpg', utf8.encode(_quotaExceeded), type: ContentType.html);
    await fixture.holdGallery(20, 1);
    final outcomes = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);
    await fixture.start();
    await error.arrived.future.timeout(_wait);

    final db = appDb;
    final entry = (await GalleryDao.selectQueueEntries(db, gids: [row.gid])).single;
    final run = (taskId: entry.taskId, attempt: entry.attempt);
    final other = AppDb();
    try {
      appDb = other;
      await other.transaction(() async {
        expect(await GalleryDao.updateStatusForTask(row.gid, run, DownloadStatus.downloading.index, DownloadStatus.paused.index), 1);
        expect(await GalleryDao.updateStatusForTask(row.gid, run, DownloadStatus.paused.index, DownloadStatus.downloading.index), 1);
      });
    } finally {
      appDb = db;
      await other.close();
    }
    error.finish();
    await _until(() => fixture.activity(10) == GalleryDownloadActivity.idle);
    expect(outcomes, isEmpty);
    final current = (await GalleryDao.selectQueueEntries(db, gids: [row.gid])).single;
    expect((current.taskId, current.attempt), (entry.taskId, entry.attempt + 1));
    expect((await GalleryDao.selectGalleries()).map((gallery) => gallery.downloadStatusIndex), everyElement(DownloadStatus.downloading.index));
  });

  test('selection sends one 2 completed and 1 failed summary and a user retry gets its own run', () async {
    downloadSetting.activeGalleryLimit.value = 1;
    final first = fixture.prepareSelectionItem(51);
    final second = fixture.prepareSelectionItem(52);
    final failing = fixture.prepareSelectionItem(53, failure: _quotaExceeded);
    final summaries = <GalleryDownloadNotificationSummary>[];
    final outcomes = <GalleryDownloadTerminalEvent>[];
    addTearDown(fixture.service.notificationSummaries.listen(summaries.add).cancel);
    addTearDown(fixture.service.terminalEvents.listen(outcomes.add).cancel);
    await fixture.start();

    final batch = await fixture.service.enqueueGallerySelection(
      [first.candidate, second.candidate, failing.candidate, second.candidate],
      group: const GalleryDownloadGroupChoice('Synthetic batch'),
      downloadOriginalImage: false,
    );
    expect(batch.items.map((item) => item.status), [
      GallerySelectionEnqueueStatus.queued,
      GallerySelectionEnqueueStatus.queued,
      GallerySelectionEnqueueStatus.queued,
      GallerySelectionEnqueueStatus.duplicate,
    ]);
    await first.held.arrived.future.timeout(_wait);
    expect(fixture.activity(53), GalleryDownloadActivity.waiting);
    first.held.finish();
    await second.held.arrived.future.timeout(_wait);
    second.held.finish();
    await failing.held.arrived.future.timeout(_wait);
    expect(outcomes.map((event) => event.result), [
      GalleryDownloadTerminalResult.completed,
      GalleryDownloadTerminalResult.completed,
    ]);
    expect(summaries, isEmpty);
    failing.held.finish();
    await _until(() => summaries.isNotEmpty);
    expect(summaries.single.id, startsWith('batch-'));
    expect(summaries.single.completed, 2);
    expect(summaries.single.failed, 1);
    final failedRun = outcomes.last;
    expect(failedRun.taskId, batch.items[2].task!.taskId);
    expect(failedRun.attempt, 0);
    expect((await GalleryDao.selectGallery(53))!.downloadStatusIndex, DownloadStatus.paused.index);

    await fixture.restart(beforeStart: (service) {
      addTearDown(service.notificationSummaries.listen(summaries.add).cancel);
      addTearDown(service.terminalEvents.listen(outcomes.add).cancel);
    });
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    expect(summaries, hasLength(1));
    fixture.network.replyHtml('/queue/53/0.jpg', _quotaExceeded);
    await fixture.service.resumeDownloadGalleryByGid(53);
    await _until(() => summaries.length == 2);
    expect(outcomes.last, (gid: 53, taskId: failedRun.taskId, attempt: 1, result: GalleryDownloadTerminalResult.failed));
    expect(summaries.last, (id: 'gallery-${failedRun.taskId}-1', completed: 0, failed: 1));
  }, skip: !Platform.isMacOS);

  test('a second service settles an independent batch while a selection is open, and shutdown seals only submitted members', () async {
    final first = fixture.prepareSelectionItem(81);
    final firstFromOther = fixture.network.hold('/queue/81/0.jpg', _bluePng);
    final parallel = [fixture.prepareSelectionItem(83), fixture.prepareSelectionItem(84)];
    await fixture.insertGallery(85, 1, status: DownloadStatus.downloaded);
    final waitingForMetadata = fixture.network.hold(
      '/api.php',
      utf8.encode(jsonEncode({'gmetadata': [selectionMetadata(82, pages: '1')]})),
      type: ContentType.json,
    );
    final summaries = <GalleryDownloadNotificationSummary>[];
    addTearDown(fixture.service.notificationSummaries.listen(summaries.add).cancel);
    await fixture.start();

    final selection = fixture.service.enqueueGallerySelection(
      [first.candidate, GalleryDownloadCandidate.snapshot(selectionGallery(82)), GalleryDownloadCandidate.snapshot(selectionGallery(85))],
      group: const GalleryDownloadGroupChoice('First batch'),
      downloadOriginalImage: false,
    );
    await waitingForMetadata.arrived.future.timeout(_wait);
    await first.held.arrived.future.timeout(_wait);
    late final String firstBatch;
    await _withSecondDownloadService(fixture, (firstDb, secondDb, otherService) async {
      addTearDown(otherService.notificationSummaries.listen(summaries.add).cancel);
      firstBatch = (await GalleryDownloadBatchDao.openRegistrations(secondDb)).single;
      await firstFromOther.arrived.future.timeout(_wait);
      firstFromOther.finish();
      await otherService.executor.join(withWaiting: true).timeout(_wait);
      expect((await GalleryDao.selectGallery(81))!.downloadStatusIndex, DownloadStatus.downloaded.index);
      expect(summaries, isEmpty);

      final independent = await otherService.enqueueGallerySelection(
        parallel.map((item) => item.candidate),
        group: const GalleryDownloadGroupChoice('Parallel batch'),
        downloadOriginalImage: false,
      );
      expect(independent.items.map((item) => item.status), everyElement(GallerySelectionEnqueueStatus.queued));
      for (final item in parallel) {
        await item.held.arrived.future.timeout(_wait);
        item.held.finish();
      }
      await _until(() => summaries.isNotEmpty);
      expect(summaries.map((s) => (s.completed, s.failed)), [(2, 0)]);
      expect(summaries.single.id, isNot('batch-$firstBatch'));
      expect(await GalleryDownloadBatchDao.openRegistrations(secondDb), [firstBatch]);

      appDb = firstDb;
      await fixture.service.shutdown().timeout(_wait);
      final cancelled = await selection.timeout(_wait);
      expect(cancelled.cancelled, isTrue);
      expect(cancelled.items.map((item) => item.status), [
        GallerySelectionEnqueueStatus.queued,
        GallerySelectionEnqueueStatus.notSubmitted,
        GallerySelectionEnqueueStatus.alreadyExists,
      ]);
      expect(await GalleryDao.selectGallery(82), isNull);
      expect(await GalleryDownloadBatchDao.openRegistrations(secondDb), isEmpty);
      expect(await GalleryDownloadBatchDao.readyBatchIds(secondDb), {firstBatch});
      expect(summaries, hasLength(1));
    });
    void subscribe(GalleryDownloadService service) => addTearDown(service.notificationSummaries.listen(summaries.add).cancel);
    await fixture.restart(beforeStart: subscribe);
    await _until(() => summaries.length == 2);
    expect(summaries.last, (id: 'batch-$firstBatch', completed: 1, failed: 0));
    expect(await GalleryDownloadBatchDao.readyBatchIds(appDb), isEmpty);
    await fixture.restart(beforeStart: subscribe);
    expect(summaries, hasLength(2));
    expect(fixture.network.requests.where((request) => request == '/api.php'), hasLength(1));
  }, skip: !Platform.isMacOS);

  test('startup seals and consumes a batch left behind by an exited registrar', () async {
    const id = '42558ce8-8d9a-4139-8f13-e46c7477c540';
    final lock = await Directory(path.join(fixture.root.path, '.gallery-download-batch-$id')).create();
    await fixture.insertGallery(86, 1, status: DownloadStatus.downloaded);
    final entry = (await GalleryDao.selectQueueEntries(appDb, gids: [86])).single;
    final run = (taskId: entry.taskId, attempt: entry.attempt);
    await GalleryDownloadBatchDao.openRegistration(appDb, id);
    await GalleryDownloadBatchDao.addMembers(appDb, id, [run]);
    await GalleryDownloadBatchDao.settleMembers(appDb, [run], GalleryDownloadBatchOutcome.completed);
    expect(await GalleryDownloadBatchDao.readyBatchIds(appDb), isEmpty);

    final summaries = <GalleryDownloadNotificationSummary>[];
    void subscribe(GalleryDownloadService service) => addTearDown(service.notificationSummaries.listen(summaries.add).cancel);
    subscribe(fixture.service);
    await fixture.start();
    await _until(() => summaries.isNotEmpty);
    expect(summaries.single, (id: 'batch-$id', completed: 1, failed: 0));
    expect(await GalleryDownloadBatchDao.openRegistrations(appDb), isEmpty);
    expect(await lock.exists(), isFalse);
    await fixture.restart(beforeStart: subscribe);
    expect(summaries, hasLength(1));
    expect(fixture.network.requests, isEmpty);
  }, skip: !Platform.isMacOS);

  test('reopen retains a partial batch and consumes it once after a neutral pause', () async {
    await downloadSetting.saveActiveGalleryLimit(1);
    await fixture.insertGallery(50, 1, status: DownloadStatus.downloaded);
    final first = fixture.prepareSelectionItem(51);
    final second = fixture.prepareSelectionItem(52);
    final third = fixture.prepareSelectionItem(53);
    final cancel = CancelToken();
    final before = <GalleryDownloadNotificationSummary>[];
    addTearDown(fixture.service.notificationSummaries.listen(before.add).cancel);
    await fixture.start();
    final batch = await fixture.service.enqueueGallerySelection(
      [first.candidate, second.candidate, third.candidate],
      group: const GalleryDownloadGroupChoice('Synthetic batch'),
      downloadOriginalImage: false,
      cancelToken: cancel,
      onCreated: (task) {
        if (task.gid == 52) {
          cancel.cancel();
        }
      },
    );
    expect(batch.cancelled, isTrue);
    expect(batch.items.last.status, GallerySelectionEnqueueStatus.notSubmitted);
    await first.held.arrived.future.timeout(_wait);
    first.held.finish();
    await second.held.arrived.future.timeout(_wait);
    expect(before, isEmpty);

    final resumedTransfer = fixture.network.hold('/queue/52/0.jpg', _pagePng);
    final after = <GalleryDownloadNotificationSummary>[];
    await fixture.restart(beforeStart: (service) => addTearDown(service.notificationSummaries.listen(after.add).cancel));
    await resumedTransfer.arrived.future.timeout(_wait);
    expect(after, isEmpty);
    expect(fixture.service.galleryDownloadInfos[52]!.taskId, batch.items[1].task!.taskId);
    await fixture.service.pauseAllDownloadGallery();
    await _until(() => after.isNotEmpty);
    expect(after.single.completed, 1);
    expect(after.single.failed, 0);
    expect((await GalleryDao.selectGallery(52))!.downloadStatusIndex, DownloadStatus.paused.index);

    await fixture.restart(beforeStart: (service) => addTearDown(service.notificationSummaries.listen(after.add).cancel));
    await fixture.service.executor.join(withWaiting: true).timeout(_wait);
    expect(after, hasLength(1));
    expect(before, isEmpty);
  }, skip: !Platform.isMacOS);

  test('schema 26 upgrades completed rows without changing their persistent task identities', () async {
    await fixture.insertGallery(10, 1, status: DownloadStatus.downloaded);
    await fixture.insertGallery(20, 1, status: DownloadStatus.paused);
    final before = {for (final entry in await GalleryDao.selectQueueEntries(appDb)) entry.gallery.gid: entry.taskId};
    // Reproduce the notification-independent schema from the preceding version.
    await appDb.customStatement('ALTER TABLE image DROP COLUMN source_revision');
    await appDb.customStatement('DROP TABLE gallery_download_batch_registration');
    await appDb.customStatement('DROP TABLE gallery_download_batch_member');
    await appDb.customStatement('DROP TRIGGER gallery_queue_download_run');
    await appDb.customStatement('DROP TRIGGER gallery_queue_insert');
    await appDb.customStatement('ALTER TABLE gallery_queue_identity DROP COLUMN download_attempt');
    await appDb.customStatement('ALTER TABLE gallery_queue_identity DROP COLUMN ever_downloaded');
    await appDb.customStatement('''
      CREATE TRIGGER gallery_queue_insert AFTER INSERT ON gallery_downloaded_v2 BEGIN
        INSERT INTO gallery_queue_identity (gid, task_id) VALUES (new.gid, hex(randomblob(16)))
        ON CONFLICT(gid) DO UPDATE SET task_id = excluded.task_id, scope_revision = 0;
      END
    ''');
    await appDb.customStatement('PRAGMA user_version = 26');

    final outcomes = <GalleryDownloadTerminalEvent>[];
    await fixture.restart(beforeStart: (service) => addTearDown(service.terminalEvents.listen(outcomes.add).cancel));
    final rows = {for (final entry in await GalleryDao.selectQueueEntries(appDb)) entry.gallery.gid: entry};
    expect(rows.map((gid, row) => MapEntry(gid, row.taskId)), before);
    expect(rows[10]!.everDownloaded, isTrue);
    expect(rows[20]!.everDownloaded, isFalse);
    expect(rows.values.map((row) => row.attempt), everyElement(0));
    expect(outcomes, isEmpty);
  });

  test('schema 28 retains stored page identity and bytes when a source revision is added', () async {
    final old = await fixture.insertGallery(10, 1, status: DownloadStatus.downloaded);
    final page = await fixture.addImage(old, 0, '/legacy.jpg', complete: true, hash: 'legacy-source');
    final entry = (await GalleryDao.selectQueueEntries(appDb, gids: [old.gid])).single;
    await appDb.customStatement('ALTER TABLE image DROP COLUMN source_revision');
    await appDb.customStatement('PRAGMA user_version = 28');
    await fixture.restart();
    expect((await GalleryDao.selectQueueEntries(appDb, gids: [old.gid])).single, entry);
    expect(await GalleryImageDao.selectImage(old.gid, 0), page);
    expect(await fixture.page(old, 0).readAsBytes(), [30]);
    expect((await appDb.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), 29);
    expect(fixture.network.requests, isEmpty);
  });

  test('notification preference and mocked system failures leave real queue commits independent of the channel', () async {
    const channel = MacDownloadNotificationService.channel;
    final calls = <MethodCall>[];
    var nativeStatus = <String, Object?>{'authorization': 'notDetermined'};
    var pendingClick = true;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'requestAuthorization':
          nativeStatus = {'authorization': 'denied'};
          return nativeStatus;
        case 'status':
          return nativeStatus;
        case 'showSummary':
          switch (nativeStatus['authorization']) {
            case 'denied':
              return {'delivery': 'notAuthorized', 'status': nativeStatus};
            case 'authorized':
              if (nativeStatus['alertsEnabled'] != true) {
                return {'delivery': 'systemDisabled', 'status': nativeStatus};
              }
          }
          throw PlatformException(code: 'test_send_error');
        case 'takeOpenRequest':
          final result = pendingClick;
          pendingClick = false;
          return result;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var notifications = MacDownloadNotificationService(downloads: fixture.service);
    await notifications.doInitBean();
    addTearDown(() => notifications.dispose());
    final frames = <int, _HeldResponse>{};
    for (final gid in [61, 62, 63, 64, 65]) {
      frames[gid] = (await fixture.holdGallery(gid, 1, status: DownloadStatus.paused)).single;
    }
    await fixture.start();

    Future<void> finish(int gid) async {
      await fixture.service.resumeDownloadGalleryByGid(gid);
      await frames[gid]!.arrived.future.timeout(_wait);
      frames[gid]!.finish();
      await fixture.service.executor.join(withWaiting: true).timeout(_wait);
      expect((await GalleryDao.selectGallery(gid))!.downloadStatusIndex, DownloadStatus.downloaded.index);
    }

    await finish(61);
    expect(notifications.enabled.value, isFalse);
    expect(calls.where((call) => call.method == 'requestAuthorization' || call.method == 'showSummary'), isEmpty);
    expect((await notifications.setEnabled(true)).authorization, MacDownloadNotificationAuthorization.denied);
    await finish(62);
    await _until(() => notifications.lastDelivery.value == MacDownloadNotificationDelivery.notAuthorized);

    nativeStatus = {'authorization': 'authorized', 'alertsEnabled': false, 'notificationCenterEnabled': false};
    await finish(63);
    await _until(() => notifications.lastDelivery.value == MacDownloadNotificationDelivery.systemDisabled);
    expect(notifications.status.value.canDisplay, isFalse);

    nativeStatus['alertsEnabled'] = true;
    await finish(64);
    await _until(() => notifications.lastDelivery.value == MacDownloadNotificationDelivery.failed);
    expect(calls.where((call) => call.method == 'requestAuthorization'), hasLength(1));
    expect(calls.where((call) => call.method == 'showSummary'), hasLength(3));
    expect(calls.firstWhere((call) => call.method == 'showSummary').arguments.keys, unorderedEquals(['id', 'completed', 'failed', 'language']));

    await notifications.dispose();
    notifications = MacDownloadNotificationService(downloads: fixture.service);
    await notifications.doInitBean();
    expect(notifications.enabled.value, isTrue);
    expect(calls.where((call) => call.method == 'requestAuthorization'), hasLength(1));

    await notifications.setEnabled(false);
    await finish(65);
    expect(await localConfigService.read(configKey: ConfigEnum.macDownloadNotificationsEnabled), 'false');
    expect(calls.where((call) => call.method == 'showSummary'), hasLength(3));
    expect(await notifications.hasPendingOpenRequest(), isTrue);
    expect(await notifications.hasPendingOpenRequest(), isTrue);
    notifications.consumeOpenRequest();
    expect(await notifications.hasPendingOpenRequest(), isFalse);
    expect(calls.where((call) => call.method == 'takeOpenRequest'), hasLength(2));
  }, skip: !Platform.isMacOS);
}

Future<void> _until(bool Function() condition) async {
  final stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > const Duration(seconds: 8)) {
      throw TimeoutException('The download did not settle');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> _withSecondDownloadService(
  _DownloadFixture fixture,
  Future<void> Function(AppDb firstDb, AppDb secondDb, GalleryDownloadService service) check,
) async {
  final firstDb = appDb;
  final secondDb = AppDb();
  final service = GalleryDownloadService();
  try {
    appDb = secondDb;
    await service.doInitBean();
    await check(firstDb, secondDb, service);
  } finally {
    appDb = secondDb;
    fixture.network.releaseAll();
    await service.shutdown();
    appDb = firstDb;
    await secondDb.close();
  }
}

class _StartupReads extends QueryInterceptor {
  final statements = <String>[];
  Future<void> Function()? afterQueueRead;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    final rows = await executor.runSelect(statement, args);
    if (afterQueueRead != null && RegExp(r'\b(image|gallery_queue_identity)\b').hasMatch(statement)) {
      statements.add(statement);
      if (statement.contains('gallery_queue_identity')) {
        await afterQueueRead!();
      }
    }
    return rows;
  }
}

class _DownloadFixture {
  final Directory root;
  final Directory downloads;
  final _LoopbackGallery network;
  GalleryDownloadService service = GalleryDownloadService();
  final previousDb = appDb;
  final previousPathService = pathService;
  final previousSettings = downloadSetting;
  final previousRequest = ehRequest;
  final previousLog = log;
  final previousPathProvider = PathProviderPlatform.instance;
  bool _started = false;

  _DownloadFixture(this.root, this.downloads, this.network) {
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    PathProviderPlatform.instance = _TestPaths(root.path);
    appDb = AppDb();
    downloadSetting = _settings();
    downloadSetting.maximum.value = 100;
    downloadSetting.period.value = const Duration(milliseconds: 1);
    ehRequest = network;
    log = _SilentLog();
  }

  DownloadSetting _settings() => DownloadSetting()
    ..defaultDownloadPath = downloads.path
    ..downloadPath = downloads.path.obs
    ..extraGalleryScanPath = <String>[].obs
    ..singleImageSavePath = path.join(root.path, 'save').obs;

  static Future<_DownloadFixture> create() async {
    final root = await Directory.systemTemp.createTemp('jhentai-page-retry-');
    return _DownloadFixture(root, await Directory(path.join(root.path, 'downloads')).create(), await _LoopbackGallery.start());
  }

  Future<void> start() async {
    await service.doInitBean();
    _started = true;
  }

  Future<void> restart({void Function(GalleryDownloadService)? beforeStart}) async {
    await service.shutdown();
    await Get.delete<GalleryDownloadService>(force: true);
    await appDb.close();
    appDb = AppDb();
    downloadSetting = _settings();
    final config = await localConfigService.read(configKey: ConfigEnum.downloadSetting);
    if (config != null) {
      downloadSetting.applyBeanConfig(config);
    }
    service = GalleryDownloadService();
    beforeStart?.call(service);
    await start();
  }

  Future<void> close() async {
    if (_started) {
      await Get.delete<GalleryDownloadService>(force: true);
      network.releaseAll();
      await service.shutdown();
    }
    await network.close();
    await appDb.close();
    Get.reset();
    appDb = previousDb;
    pathService = previousPathService;
    downloadSetting = previousSettings;
    ehRequest = previousRequest;
    log = previousLog;
    PathProviderPlatform.instance = previousPathProvider;
    await root.delete(recursive: true);
  }

  GalleryDownloadActivity? activity(int gid) => service.galleryDownloadActivity(gid);

  Future<List<_HeldResponse>> holdGallery(
    int gid,
    int pages, {
    DownloadStatus status = DownloadStatus.downloading,
    int priority = 4,
    int sortOrder = 0,
  }) async {
    final row = await insertGallery(gid, pages, status: status, priority: priority, sortOrder: sortOrder);
    final holds = <_HeldResponse>[];
    for (var page = 0; page < pages; page++) {
      final request = '/queue/$gid/$page.jpg';
      await addImage(row, page, request);
      holds.add(network.hold(request, _pagePng));
    }
    return holds;
  }

  Future<List<_HeldResponse>> enqueueWithHeldPages(int gid, {int priority = 4}) async {
    final thumbnails = [for (var page = 1; page <= 2; page++) imagePagePath(page, gid: gid)];
    final holds = <_HeldResponse>[];
    for (var page = 0; page < thumbnails.length; page++) {
      final request = '/queue/$gid/$page.jpg';
      network.replyHtml('/gallery/$gid?p=0', network.detailHtml(thumbnails));
      network.replyHtml(thumbnails[page], network.imageHtml(request));
      holds.add(network.hold(request, _pagePng));
    }
    await service.downloadGallery(GalleryDownloadRequest(
      gid: gid,
      token: '0123456789',
      title: 'Synthetic gallery $gid',
      category: 'Manga',
      pageCount: thumbnails.length,
      galleryUrl: '${network.origin}/gallery/$gid',
      publishTime: '2026-01-01 00:00:00',
      downloadOriginalImage: false,
      group: 'Test group',
      tags: '',
      priority: priority,
    ));
    return holds;
  }

  ({GalleryDownloadCandidate candidate, _HeldResponse held}) prepareSelectionItem(int gid, {String? failure}) {
    final href = imageLink(1, gid: gid).url;
    final image = '/queue/$gid/0.jpg';
    network.replyHtml('/gallery/$gid?p=0', network.detailHtml([href]));
    network.replyHtml(imagePagePath(1, gid: gid), network.imageHtml(image));
    return (
      candidate: GalleryDownloadCandidate.snapshot(Gallery(
        galleryUrl: GalleryUrl(isEH: true, gid: gid, token: '0123456789'),
        title: 'Synthetic selection $gid',
        category: 'Manga',
        cover: GalleryImage(url: '${network.origin}/cover.jpg'),
        pageCount: 1,
        rating: 3,
        hasRated: false,
        publishTime: '2026-01-01 00:00:00',
        isExpunged: false,
        tags: LinkedHashMap(),
      )),
      held: network.hold(image, failure == null ? _pagePng : utf8.encode(failure), type: failure == null ? null : ContentType.html),
    );
  }

  Future<GalleryDownloadedData> insertGallery(
    int gid,
    int pages, {
    DownloadStatus status = DownloadStatus.downloading,
    String? oldGalleryUrl,
    int priority = 4,
    int sortOrder = 0,
  }) async {
    final row = GalleryDownloadedData(
      gid: gid,
      token: '0123456789',
      title: 'Synthetic gallery $gid',
      category: 'Manga',
      galleryUrl: '${network.origin}/gallery/$gid',
      oldVersionGalleryUrl: oldGalleryUrl,
      pageCount: pages,
      publishTime: '2026-01-01 00:00:00',
      downloadStatusIndex: status.index,
      insertTime: '2026-01-02 00:00:00',
      downloadOriginalImage: false,
      priority: priority,
      sortOrder: sortOrder,
      groupName: 'Test group',
      tags: '',
      sanitizedTitle: 'Synthetic gallery $gid',
    );
    await GalleryDao.insertGalleryIfAbsent(row);
    return row;
  }

  Future<ImageData> addImage(GalleryDownloadedData row, int serial, String request, {bool complete = false, String hash = ''}) async {
    final file = page(row, serial);
    final image = ImageData(
      gid: row.gid,
      serialNo: serial,
      url: '${network.origin}$request',
      path: path.relative(file.path, from: root.path),
      imageHash: hash,
      downloadStatusIndex: (complete ? DownloadStatus.downloaded : DownloadStatus.downloading).index,
    );
    await GalleryImageDao.insertImage(image);
    if (complete) {
      await file.parent.create(recursive: true);
      await file.writeAsBytes([30]);
    }
    return image;
  }

  File page(GalleryDownloadedData row, int serial) => File(path.join(DownloadPathResolver.computeGalleryDownloadAbsolutePath(row), '$serial.jpg'));

  Iterable<FileSystemEntity> get stagingFiles => downloads.listSync(recursive: true).where((entry) => entry.path.endsWith('.part'));

  File metadataFile(GalleryDownloadedData row) => File(path.join(page(row, 0).parent.path, GalleryDownloadService.metadataFileName));

  Map<String, dynamic>? metadata(GalleryDownloadedData row) {
    try {
      return (jsonDecode(metadataFile(row).readAsStringSync()) as Map)['gallery'] as Map<String, dynamic>;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }
}

class _HeldResponse {
  final arrived = Completer<void>();
  final writing = Completer<void>();
  final received = Completer<void>();
  final _release = Completer<void>();
  CancelToken? token;
  String? destination;

  void finish() {
    if (!_release.isCompleted) {
      _release.complete();
    }
  }
}

class _LoopbackGallery extends EHRequest {
  final HttpServer _server;
  final Dio _client = Dio(BaseOptions(connectTimeout: const Duration(seconds: 3), receiveTimeout: const Duration(seconds: 5)));
  final List<String> requests = [];
  final detailCacheReads = <bool>[];
  final comicRequests = <int>[];
  final activeGalleryTransfers = <int, int>{};
  int maxActiveGalleryTransfers = 0;
  final Map<String, Queue<Future<void> Function(HttpResponse)>> _handlers = {};
  final Map<String, Queue<_HeldResponse?>> _clientHolds = {};
  final List<_HeldResponse> _holds = [];

  static Future<_LoopbackGallery> start() async => _LoopbackGallery(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  _LoopbackGallery(this._server) {
    _client.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () => _TestHttp().createHttpClient(null)..findProxy = (_) => 'DIRECT');
    _server.listen(_respond);
  }

  String get origin => 'http://127.0.0.1:${_server.port}';

  String detailHtml(Iterable<String> pages, {int? count}) => '''
<div class="gtb"><div class="gpc">Showing 1 - ${count ?? pages.length} of ${count ?? pages.length} images</div></div>
<table class="ptt"><tbody><tr><td>prev</td><td class="ptds"><a>1</a></td><td>next</td></tr></tbody></table>
<div id="gdt">
  ${pages.map((href) => '<div class="gdtm"><div><a href="$href"></a></div></div>').join()}
</div>
''';

  String imageHtml(String image, {String hash = 'synthetic'}) => '''
<img id="img" src="$origin$image" style="height:10px;width:10px">
<div id="i6"><div><a href="?f_shash=$hash" id="first"></a></div></div>
<a id="loadfail" onclick="return nl('reload')"></a>
''';

  void replyHtml(String request, String html) => reply(request, utf8.encode(html), type: ContentType.html);

  void reply(String request, List<int> bytes, {ContentType? type, int status = HttpStatus.ok}) {
    _handlers.putIfAbsent(request, Queue.new).add((response) async {
      response.statusCode = status;
      response.headers.contentType = type ?? ContentType('image', 'jpeg');
      response.add(bytes);
    });
    _clientHolds.putIfAbsent(request, Queue.new).add(null);
  }

  void disconnect(String request) {
    _handlers.putIfAbsent(request, Queue.new).add((response) async {
      (await response.detachSocket(writeHeaders: false)).destroy();
      throw const SocketException('Fixture disconnected');
    });
    _clientHolds.putIfAbsent(request, Queue.new).add(null);
  }

  _HeldResponse hold(
    String request,
    List<int> bytes, {
    ContentType? type,
    bool sendFirstByte = false,
    bool ignoreCancellation = false,
    int? contentLength,
    int status = HttpStatus.ok,
  }) {
    final held = _HeldResponse();
    _holds.add(held);
    _clientHolds.putIfAbsent(request, Queue.new).add(ignoreCancellation ? held : null);
    _handlers.putIfAbsent(request, Queue.new).add((response) async {
      held.arrived.complete();
      response.statusCode = status;
      response.headers.contentType = type ?? ContentType('image', 'jpeg');
      response.contentLength = contentLength ?? bytes.length;
      if (sendFirstByte) {
        response.bufferOutput = false;
        response.add(bytes.take(1).toList());
        await response.flush();
      }
      await held._release.future;
      response.add(sendFirstByte ? bytes.skip(1).toList() : bytes);
    });
    return held;
  }

  Future<void> _respond(HttpRequest request) async {
    final key = request.uri.toString();
    final response = request.response;
    requests.add(key);
    try {
      final handlers = _handlers[key];
      if (handlers == null || handlers.isEmpty) {
        response.statusCode = HttpStatus.notFound;
      } else {
        await handlers.removeFirst()(response);
      }
      await response.close();
    } on SocketException {
      // A genuinely cancelled connection can close before the fixture writes.
    }
  }

  _HeldResponse? _takeClientHold(Uri uri) {
    final key = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
    final holds = _clientHolds[key];
    return holds == null || holds.isEmpty ? null : holds.removeFirst();
  }

  void releaseAll() {
    for (final held in _holds) {
      held.finish();
    }
  }

  Future<void> close() async {
    _client.close(force: true);
    await _server.close(force: true);
  }

  @override
  Future<void> removeCacheByGalleryUrlAndPage(String galleryUrl, int pageIndex) async {}

  @override
  Future<T> requestGalleryMetadatas<T>({
    required List<({int gid, String token})> list,
    required HtmlParser<T> parser,
    CancelToken? cancelToken,
  }) async {
    final response = await _client.post<Object?>(
      '$origin/api.php',
      data: {'gidlist': [for (final item in list) [item.gid, item.token]]},
      cancelToken: cancelToken,
    );
    return parser(response.headers, response.data);
  }

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    if (parser == EHSpiderParser.detailPage2GalleryAndDetailAndApikey) {
      comicRequests.add(int.parse(Uri.parse(galleryUrl).pathSegments.last));
      throw UnsupportedError('ComicInfo uses separate network work');
    }
    detailCacheReads.add(useCacheIfAvailable);
    final selected = GalleryUrl.tryParse(galleryUrl);
    final localUrl = selected == null ? galleryUrl : '$origin/gallery/${selected.gid}';
    final uri = Uri.parse(localUrl).replace(queryParameters: {'p': '$thumbnailsPageIndex'});
    final held = _takeClientHold(uri);
    held?.token = cancelToken;
    final response = await _client.getUri<String>(uri, cancelToken: held == null ? cancelToken : null);
    held?.received.complete();
    return parser(response.headers, response.data);
  }

  @override
  Future<T> requestImagePage<T>(
    String href, {
    String? reloadKey,
    CancelToken? cancelToken,
    bool useCacheIfAvailable = true,
    required HtmlParser<T> parser,
  }) async {
    final response = await _client.get<String>('$origin${Uri.parse(href).path}',
        queryParameters: {if (reloadKey != null) 'nl': reloadKey}, cancelToken: cancelToken);
    return parser(response.headers, response.data);
  }

  @override
  Future<T> download<T>({
    required String url,
    required String path,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
    bool appendMode = false,
    bool preserveHeaderCase = true,
    int? receiveTimeout,
    String? range,
    bool deleteOnError = true,
    HtmlParser<T>? parser,
  }) async {
    final held = _takeClientHold(Uri.parse(url));
    held?.token = cancelToken;
    held?.destination = path;
    final segments = Uri.parse(url).pathSegments;
    final gid = segments.firstOrNull == 'queue' ? int.parse(segments[1]) : null;
    if (gid != null) {
      activeGalleryTransfers.update(gid, (pages) => pages + 1, ifAbsent: () => 1);
      if (activeGalleryTransfers.length > maxActiveGalleryTransfers) {
        maxActiveGalleryTransfers = activeGalleryTransfers.length;
      }
    }
    try {
      final response = await _client.download(
        url,
        path,
        cancelToken: held == null ? cancelToken : null,
        deleteOnError: deleteOnError,
        onReceiveProgress: (count, total) {
          if (held != null && count > 0 && !held.writing.isCompleted) {
            held.writing.complete();
          }
          onReceiveProgress?.call(count, total);
        },
      );
      return parser == null ? response as T : parser(response.headers, response.data);
    } finally {
      if (gid != null) {
        final remaining = activeGalleryTransfers[gid]! - 1;
        if (remaining == 0) {
          activeGalleryTransfers.remove(gid);
        } else {
          activeGalleryTransfers[gid] = remaining;
        }
      }
    }
  }
}

class _TestHttp extends HttpOverrides {}

class _TestPaths extends PathProviderPlatform {
  final String temporaryPath;

  _TestPaths(this.temporaryPath);

  @override
  Future<String?> getTemporaryPath() async => temporaryPath;
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {
    if (error != null && error is! UnsupportedError) {
      debugPrint('$msg $error\n$stackTrace');
    }
  }

  @override
  Future<void> uploadError(dynamic throwable, {dynamic stackTrace, Map<String, dynamic>? extraInfos}) async {}

  @override
  void download(Object msg) {}
}
