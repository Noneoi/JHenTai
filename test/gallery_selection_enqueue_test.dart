import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:executor/executor.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart' show createProxyHttpClient;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Value;
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_cache_manager.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/setting/download/setting_download_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart';
import 'package:system_network_proxy_platform_interface/system_network_proxy_platform_interface.dart';

import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

typedef _Status = GallerySelectionEnqueueStatus;
typedef _Lookup = ({List<({int gid, String token})> list, CancelToken? token, Completer<List<Object?>> response});

const _wait = Duration(seconds: 8);
const _published = '2026-01-01 10:00';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Fixture fixture;
  setUp(() async {
    fixture = await _Fixture.create();
    addTearDown(fixture.close);
  });

  test('eight selected snapshots report additions, existing tasks, duplicates, failures and cancellation in selection order', () async {
    final existing = _gallery(90, pages: 8);
    final other = AppDb();
    try {
      await other.into(other.galleryDownloaded).insert(_savedGallery(existing));
    } finally {
      await other.close();
    }

    final stop = CancelToken();
    final created = <GalleryDownloadTaskIdentity>[];
    final first = _gallery(80, pages: 2);
    final pendingMetadata = fixture.network.lookups.stream.first;
    final operation = fixture.enqueue(
      [
        first,
        _gallery(90),
        _gallery(80, pages: 15),
        _gallery(40),
        _gallery(75, isEH: false),
        _gallery(65, pages: 3),
        _gallery(55),
        _gallery(45, pages: 9),
      ],
      token: stop,
      onCreated: (task) {
        created.add(task);
        if (task.gid == 65) {
          stop.cancel();
        }
      },
    );
    first.title = 'Edited after selection';
    first.pageCount = 99;
    final lookup = await pendingMetadata.timeout(_wait);
    expect(await GalleryDao.containsGallery(80), isTrue);
    expect(lookup.list, [
      (gid: 40, token: galleryToken),
      (gid: 75, token: galleryToken),
      (gid: 55, token: galleryToken),
    ]);
    lookup.response.complete([_metadata(55), _metadata(75, pages: '6'), _metadata(40, pages: '0'), _metadata(999)]);

    final result = await operation.timeout(_wait);
    expect(result.cancelled, isTrue);
    expect(result.retryAfter, isNull);
    expect(result.items.map((item) => item.gallery.gid), [80, 90, 80, 40, 75, 65, 55, 45]);
    expect(result.items.map((item) => item.status), [
      _Status.queued,
      _Status.alreadyExists,
      _Status.duplicate,
      _Status.failed,
      _Status.queued,
      _Status.queued,
      _Status.notSubmitted,
      _Status.notSubmitted,
    ]);
    expect(result.items[3].failure, GallerySelectionEnqueueFailure.metadataUnavailable);
    expect(result.items.where((item) => item.canRetry).map((item) => item.gallery.gid), [40, 55, 45]);
    expect(result.items.map((item) => item.task).nonNulls, created);
    expect(created.map((task) => task.gid), [80, 75, 65]);
    final inserted = await GalleryDao.selectQueueEntries(appDb);
    expect(inserted.map((entry) => entry.gallery.gid).toSet(), {80, 90, 75, 65});
    expect(await GalleryDao.selectGallery(90), _savedGallery(existing));
    expect((await GalleryDao.selectGallery(80))!.title, 'List gallery 80');
    expect((await GalleryDao.selectGallery(80))!.pageCount, 2);
    expect((await GalleryDao.selectGallery(75))!.galleryUrl, _gallery(75, isEH: false).galleryUrl.url);
    expect((await GalleryDao.selectGallery(75))!.pageCount, 6);
    expect(fixture.network.detailRequests, isEmpty);
  });

  test('complete list, local archive and cached details enqueue with zero requests for supplementary metadata', () async {
    final archived = _gallery(62, pages: 4);
    await ArchiveDao.insertArchive(ArchiveDownloadedCompanion.insert(
      gid: Value(archived.gid),
      token: archived.token,
      title: 'Local library title',
      category: 'Non-H',
      pageCount: archived.pageCount!,
      galleryUrl: archived.galleryUrl.url,
      coverUrl: archived.cover.url,
      size: 100,
      publishTime: archived.publishTime,
      archiveStatusCode: 0,
      archivePageUrl: '',
      isOriginal: false,
      insertTime: _published,
      groupName: 'Archives',
    ));
    final cached = _gallery(53);
    await fixture.cacheDetail(cached.galleryUrl, detailPageHtml(cached.galleryUrl, pages: 7));

    final result = await fixture.enqueue([_gallery(91, pages: 1), _gallery(62, title: ''), cached]).timeout(_wait);
    expect(result.items.map((item) => item.status), List.filled(3, _Status.queued));
    expect((await GalleryDao.selectGallery(62))!.title, 'Local library title');
    expect((await GalleryDao.selectGallery(62))!.pageCount, 4);
    expect((await GalleryDao.selectGallery(53))!.pageCount, 7);
    expect(fixture.network.requestCount, 0);
    expect(fixture.network.detailRequests, isEmpty);
    expect((await ArchiveDao.selectArchives()).single.groupName, 'Archives');
  });

  test('the same incomplete gallery shares an in-flight selection with another batch and the card action', () async {
    final gallery = _gallery(101);
    final pending = fixture.network.lookups.stream.first;
    final first = fixture.enqueue([gallery]);
    final lookup = await pending.timeout(_wait);
    final second = fixture.enqueue([gallery], group: const GalleryDownloadGroupChoice('Different group'), original: false);
    final card = fixture.service.enqueueGalleryWithDefaults(gallery);
    lookup.response.complete([_metadata(gallery.gid)]);
    expect((await first.timeout(_wait)).items.single.status, _Status.queued);
    expect((await second.timeout(_wait)).items.single.status, _Status.alreadyExists);
    expect(await card.timeout(_wait), GalleryEnqueueResult.alreadyExists);
    expect(fixture.network.requestCount, 1);
    expect(fixture.network.detailRequests, isEmpty);
    final row = (await GalleryDao.selectGalleries()).single;
    expect(row.groupName, 'Selected group');
    expect(row.downloadOriginalImage, isTrue);
  });

  test('a concurrent SQLite writer wins the GID without the selection rewriting its options', () async {
    final gallery = _gallery(115, pages: 2);
    final saved = _savedGallery(gallery);
    final other = AppDb();
    final prepared = Completer<void>();
    final release = Completer<void>();
    final transaction = other.transaction(() async {
      await other.into(other.galleryDownloaded).insert(saved);
      prepared.complete();
      await release.future;
    });
    try {
      await prepared.future.timeout(_wait);
      final creations = <GalleryDownloadTaskIdentity>[];
      final selected = fixture.enqueue([gallery], onCreated: creations.add);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      release.complete();
      await transaction.timeout(_wait);
      expect((await selected.timeout(_wait)).items.single.status, _Status.alreadyExists);
      expect(creations, isEmpty);
      expect((await GalleryDao.selectGalleries()).single, saved);
      expect(await GalleryGroupDao.selectGalleryGroups(), isEmpty);
    } finally {
      if (!release.isCompleted) {
        release.complete();
      }
      await transaction;
      await other.close();
    }
  });

  test('a failed item can be submitted again using its original selection snapshot', () async {
    final gallery = _gallery(122);
    final initialLookup = fixture.network.lookups.stream.first;
    final first = fixture.enqueue([gallery]);
    (await initialLookup.timeout(_wait)).response.complete([
      {'gid': gallery.gid, 'error': 'Invalid gallery key'}
    ]);
    final failed = (await first.timeout(_wait)).items.single;
    expect(failed.status, _Status.failed);
    expect(failed.canRetry, isTrue);
    expect(await GalleryDao.selectGalleries(), isEmpty);
    expect(await GalleryGroupDao.selectGalleryGroups(), isEmpty);

    final nextLookup = fixture.network.lookups.stream.first;
    final retry = fixture.service.enqueueGallerySelection(
      [failed.gallery],
      group: const GalleryDownloadGroupChoice('Retry group'),
      downloadOriginalImage: false,
    );
    (await nextLookup.timeout(_wait)).response.complete([_metadata(gallery.gid)]);
    expect((await retry.timeout(_wait)).items.single.status, _Status.queued);
    expect((await GalleryDao.selectGalleries()).single.groupName, 'Retry group');
  });

  test('a transaction that cannot prepare its download directory creates no task, group or receipt', () async {
    final validPath = downloadSetting.downloadPath.value;
    final file = await File(join(fixture.root.path, 'not-a-directory')).create();
    downloadSetting.downloadPath.value = file.path;
    final creations = <GalleryDownloadTaskIdentity>[];
    final gallery = _gallery(126, pages: 2);
    final result = await fixture.enqueue([gallery], onCreated: creations.add).timeout(_wait);
    expect(result.items.single.failure, GallerySelectionEnqueueFailure.queueWriteFailed);
    expect(result.items.single.task, isNull);
    expect(creations, isEmpty);
    expect(await GalleryDao.selectGalleries(), isEmpty);
    expect(await GalleryGroupDao.selectGalleryGroups(), isEmpty);
    expect(downloadSetting.lastGalleryDownloadGroup, isNull);

    downloadSetting.downloadPath.value = validPath;
    final retry = await fixture.enqueue([gallery], onCreated: creations.add).timeout(_wait);
    expect(retry.items.single.status, _Status.queued);
    expect(creations, [retry.items.single.task]);
  });

  test('cancelling waits for no late metadata and a new selection with the same GID keeps its own task', () async {
    final gallery = _gallery(132);
    final token = CancelToken();
    final firstLookup = fixture.network.lookups.stream.first;
    final first = fixture.enqueue([gallery], token: token);
    final abandoned = await firstLookup.timeout(_wait);
    token.cancel();
    final cancelled = await first.timeout(_wait);
    expect(cancelled.cancelled, isTrue);
    expect(cancelled.items.single.status, _Status.notSubmitted);
    expect(abandoned.token!.isCancelled, isTrue);
    expect(await GalleryDao.selectGalleries(), isEmpty);
    expect(downloadSetting.lastGalleryDownloadGroup, isNull);

    final nextLookup = fixture.network.lookups.stream.first;
    final next = fixture.enqueue([gallery], group: const GalleryDownloadGroupChoice('Second selection'));
    (await nextLookup.timeout(_wait)).response.complete([_metadata(gallery.gid, pages: '3')]);
    final queued = (await next.timeout(_wait)).items.single;
    expect(queued.status, _Status.queued);
    abandoned.response.complete([_metadata(gallery.gid, pages: '123')]);
    await Future<void>.delayed(Duration.zero);
    final entry = (await GalleryDao.selectQueueEntries(appDb)).single;
    expect(entry.taskId, queued.task!.taskId);
    expect(entry.gallery.pageCount, 3);
    expect(entry.gallery.groupName, 'Second selection');
  });

  test('a detail action and deletion supersede a late batch lookup for the same GID', () async {
    final gallery = _gallery(140);
    final pending = fixture.network.lookups.stream.first;
    final batch = fixture.enqueue([gallery]);
    final lookup = await pending.timeout(_wait);
    final created = <GalleryDownloadTaskIdentity>[];
    final detail = await fixture.service.downloadGallery(_details(gallery), onCreated: created.add);
    expect(detail.task, created.single);
    final selectedBeforeDeletion = await fixture.enqueue([_gallery(gallery.gid, pages: 9)]).timeout(_wait);
    expect(selectedBeforeDeletion.items.single.status, _Status.alreadyExists);
    await fixture.service.deleteGalleryByGid(gallery.gid);
    final replacement = await fixture.service.downloadGallery(_details(gallery, pages: 2));
    expect(replacement.task!.taskId, isNot(detail.task!.taskId));
    lookup.response.complete([_metadata(gallery.gid, pages: '123')]);
    expect((await batch.timeout(_wait)).items.single.status, _Status.notSubmitted);
    final entry = (await GalleryDao.selectQueueEntries(appDb)).single;
    expect(entry.taskId, replacement.task!.taskId);
    expect(entry.gallery.pageCount, 2);
    expect(entry.gallery.groupName, 'Details group');
  });

  testWidgets('download settings and successive detail dialogs remember only committed groups and handle a removed choice', (tester) async {
    final savedService = galleryDownloadService;
    final savedLayout = styleSetting.actualLayout;
    final savedUser = userSetting;
    final savedNoImage = advancedSetting.inNoImageMode.value;
    galleryDownloadService = fixture.service;
    Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
    styleSetting.actualLayout = LayoutMode.mobileV2;
    advancedSetting.inNoImageMode.value = true;
    userSetting = UserSetting()..ipbMemberId.value = 1;
    addTearDown(() {
      galleryDownloadService = savedService;
      styleSetting.actualLayout = savedLayout;
      userSetting = savedUser;
      advancedSetting.inNoImageMode.value = savedNoImage;
    });
    Future<void> frames() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }
    Future<void> tap(String text) async {
      final button = find.text(text);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await frames();
    }
    final field = find.byType(TextField);
    String chosen() => tester.widget<TextField>(field).controller!.text;
    Future<void> detail(int gid) async {
      final gallery = _gallery(gid, pages: 2);
      final info = EHSpiderParser.detailPage2GalleryAndDetailAndApikey(Headers(), detailPageHtml(gallery.galleryUrl, pages: 2));
      unawaited(Get.toNamed<void>(Routes.details, arguments: DetailsPageArgument(gallery: gallery, galleryUrl: gallery.galleryUrl, detailsPageInfo: info)));
      await frames();
      await tap('download'.tr);
    }
    Future<void> closeDetail() async {
      Get.back<void>();
      await frames();
    }
    try {
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'), translations: LocaleText(), home: const SettingDownloadPage(),
        getPages: [GetPage(name: Routes.details, page: DetailsPage.new)],
      ));
      await frames();
      await tap('defaultGalleryGroup'.tr);
      await tap('fixedGalleryGroup'.tr);
      await tester.enterText(field, 'Fixed');
      await tap('OK'.tr);
      expect(downloadSetting.galleryDownloadGroupMode, GalleryDownloadGroupMode.fixed);
      await tap('defaultGalleryGroup'.tr);
      await tap('lastUsedGalleryGroup'.tr);
      expect(downloadSetting.galleryDownloadGroupMode, GalleryDownloadGroupMode.lastUsed);
      await detail(151);
      expect(chosen(), 'default'.tr);
      await tester.enterText(field, 'Cancelled');
      await tap('cancel'.tr);
      expect(downloadSetting.lastGalleryDownloadGroup, isNull);
      expect(await pumpOperation(tester, GalleryDao.containsGallery(151)), isFalse);
      await tap('download'.tr);
      await tester.enterText(field, 'First shelf');
      await tester.tap(find.byType(Checkbox));
      await tap('OK'.tr);
      await pumpUntil(tester, () => downloadSetting.lastGalleryDownloadGroup == 'First shelf');
      expect((await pumpOperation(tester, GalleryDao.selectGallery(151)))!.downloadOriginalImage, isTrue);
      await closeDetail();
      await detail(152);
      expect(chosen(), 'First shelf');
      await tester.enterText(field, 'Second shelf');
      await tap('OK'.tr);
      await pumpUntil(tester, () => downloadSetting.lastGalleryDownloadGroup == 'Second shelf');
      await closeDetail();
      await detail(153);
      expect(chosen(), 'Second shelf');
      await pumpOperation(tester, fixture.service.updateGroup(fixture.service.galleryDownloadInfos[152]!, 'First shelf'));
      await pumpOperation(tester, fixture.service.deleteGroup('Second shelf'));
      await tap('OK'.tr);
      await pumpUntil(tester, () => downloadSetting.lastGalleryDownloadGroup == 'default'.tr);
      expect((await pumpOperation(tester, GalleryDao.selectGallery(153)))!.groupName, 'default'.tr);
      expect(fixture.service.allGroups, isNot(contains('Second shelf')));
      expect(downloadSetting.defaultGalleryGroup.value, 'Fixed');
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, fixture.close());
      await tester.pump(const Duration(seconds: 6));
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  test('the last confirmed ordinary group persists independently of sorting and stale choices fall back without recreating a group', () async {
    await downloadSetting.saveDefaultGalleryGroup('Fixed setting');
    expect(downloadSetting.defaultGalleryDownloadGroup([]).name, 'Fixed setting');
    await downloadSetting.savePrioritizeRecentGalleryGroups(false);
    await downloadSetting.saveGalleryDownloadGroupMode(GalleryDownloadGroupMode.lastUsed);
    expect(downloadSetting.captureGalleryDownloadGroups([]).initialGroup, 'default'.tr);

    final opened = downloadSetting.captureGalleryDownloadGroups(fixture.service.allGroups);
    final first = await fixture.service.downloadGallery(_details(_gallery(151)), confirmedGroup: opened.confirm('Confirmed'));
    expect(first.status, GalleryEnqueueResult.queued);
    expect(downloadSetting.preferredGalleryGroups, isEmpty);
    final restored = DownloadSetting();
    await restored.initBean();
    expect(restored.galleryDownloadGroupMode, GalleryDownloadGroupMode.lastUsed);
    expect(restored.lastGalleryDownloadGroup, 'Confirmed');
    expect(restored.defaultGalleryGroup.value, 'Fixed setting');
    expect(restored.captureGalleryDownloadGroups(fixture.service.allGroups).initialGroup, 'Confirmed');
    downloadSetting = restored;

    final beforeRename = restored.captureGalleryDownloadGroups(fixture.service.allGroups);
    final pending = fixture.network.lookups.stream.first;
    final batch = fixture.enqueue([_gallery(152)], group: beforeRename.confirm(beforeRename.initialGroup));
    final lookup = await pending.timeout(_wait);
    await fixture.service.renameGroup('Confirmed', 'Renamed');
    expect(restored.captureGalleryDownloadGroups(fixture.service.allGroups).initialGroup, 'default'.tr);
    expect(restored.lastGalleryDownloadGroup, 'Confirmed');
    lookup.response.complete([_metadata(152)]);
    expect((await batch.timeout(_wait)).items.single.status, _Status.queued);
    expect((await GalleryDao.selectGallery(152))!.groupName, 'default'.tr);
    expect((await GalleryGroupDao.selectGalleryGroups()).map((group) => group.groupName), isNot(contains('Confirmed')));

    final captured = restored.captureGalleryDownloadGroups(fixture.service.allGroups).confirm('Renamed');
    await fixture.service.updateGroup(fixture.service.galleryDownloadInfos[151]!, 'Moved group');
    await fixture.service.deleteGroup('Renamed');
    await fixture.enqueue([_gallery(153, pages: 2)], group: captured).timeout(_wait);
    expect((await GalleryDao.selectGallery(153))!.groupName, 'default'.tr);
    expect((await GalleryGroupDao.selectGalleryGroups()).map((group) => group.groupName), isNot(contains('Renamed')));
    await fixture.service.updateGroup(fixture.service.galleryDownloadInfos[153]!, 'Edited group');
    expect(restored.lastGalleryDownloadGroup, 'default'.tr);

    await fixture.enqueue([_gallery(154, pages: 1)], group: const GalleryDownloadGroupChoice('Manual group')).timeout(_wait);
    expect(restored.lastGalleryDownloadGroup, 'Manual group');
    expect(await fixture.service.enqueueGalleryWithDefaults(_gallery(155, pages: 1)), GalleryEnqueueResult.queued);
    expect((await GalleryDao.selectGallery(155))!.groupName, 'Manual group');
    await restored.saveDefaultGalleryGroup('Fixed setting');
    expect(await fixture.service.enqueueGalleryWithDefaults(_gallery(156, pages: 1)), GalleryEnqueueResult.queued);
    expect((await GalleryDao.selectGallery(156))!.groupName, 'Fixed setting');
    expect(restored.lastGalleryDownloadGroup, 'Manual group');
  });

  test('gdata uses spaced requests of 25 and 3 identities with no account headers and isolates bad rows', () async {
    final gids = List.generate(28, (i) => 220 - i);
    final received = <List<int>>[];
    final arrivals = <Duration>[];
    final clock = Stopwatch()..start();
    await fixture.withLoopback((request, list) async {
      final selected = [for (final item in list) item[0] as int];
      expect(list.map((item) => item[1]), everyElement(galleryToken));
      received.add(selected);
      arrivals.add(clock.elapsed);
      request.response.headers.add(HttpHeaders.setCookieHeader, 'ipb_pass_hash=from-API');
      _jsonResponse(request, [
        for (final gid in selected.reversed)
          if (gid != 219)
            _metadata(
              gid,
              token: gid == 217 ? '0123345678' : galleryToken,
              pages: switch (gid) { 216 => '2001', 215 => '0x20', 214 => 'bad', _ => '2' },
            ),
        if (selected.contains(218)) _metadata(218),
        if (selected.contains(220)) {'gid': 999, 'error': 'Synthetic unrelated row'},
      ]);
    }, () async {
      final result = await fixture.enqueue(gids.map(_gallery)).timeout(_wait);
      expect(result.items.map((item) => item.gallery.gid), gids);
      expect(result.items.where((item) => item.status == _Status.failed).map((item) => item.gallery.gid), [219, 218, 217, 216, 215, 214]);
      expect(result.items.where((item) => item.status == _Status.queued).length, 22);
      expect(received, [gids.take(25).toList(), gids.skip(25).toList()]);
      expect(arrivals.last - arrivals.first, greaterThanOrEqualTo(const Duration(seconds: 1)));
      expect(ehRequest.cookies.singleWhere((cookie) => cookie.name == 'ipb_pass_hash').value, 'synthetic-test-hash');
      expect((await GalleryDao.selectGalleries()).length, 22);
    });
  });

  test('Retry-After pauses remaining lookups and a fresh request also honors the persisted deadline', () async {
    var count = 0;
    await fixture.withLoopback((request, list) async {
      if (++count == 1) {
        request.response.statusCode = HttpStatus.tooManyRequests;
        request.response.headers.set(HttpHeaders.retryAfterHeader, '2');
        request.response.write('Too many requests');
        await request.response.close();
      } else {
        _jsonResponse(request, [for (final item in list) _metadata(item[0] as int)]);
      }
    }, () async {
      final result = await fixture.enqueue([
        _gallery(299, pages: 1),
        for (int gid = 300; gid < 325; gid++) _gallery(gid),
        _gallery(325, pages: 1),
        _gallery(326),
      ]).timeout(_wait);
      final retryAfter = result.retryAfter!;
      expect(retryAfter.isAfter(DateTime.now()), isTrue);
      expect(result.cancelled, isFalse);
      expect(result.items.where((item) => item.status == _Status.queued).map((item) => item.gallery.gid), [299, 325]);
      expect(result.items.where((item) => item.status == _Status.notSubmitted).length, 26);
      expect(count, 1);

      ehRequest = EHRequest();
      await ehRequest.doInitBean();
      final earlyRetry = await fixture.enqueue([_gallery(326)]).timeout(_wait);
      expect(earlyRetry.retryAfter, retryAfter);
      expect(earlyRetry.items.single.status, _Status.notSubmitted);
      expect(count, 1);

      await Future<void>.delayed(retryAfter.difference(DateTime.now()) + const Duration(milliseconds: 50));
      final permitted = await fixture.enqueue([_gallery(326)]).timeout(_wait);
      expect(permitted.items.single.status, _Status.queued);
      expect(count, 2);
    });
  });

  test('cancelling a response body cannot discard an observed HTTP-date Retry-After', () async {
    final release = Completer<void>();
    final header = HttpDate.format(DateTime.now().add(const Duration(seconds: 30)));
    final deadline = HttpDate.parse(header);
    int requests = 0;
    try {
      await fixture.withLoopback((request, list) async {
        requests++;
        request.response.statusCode = HttpStatus.serviceUnavailable;
        request.response.headers.set(HttpHeaders.retryAfterHeader, header);
        request.response.bufferOutput = false;
        request.response.write('Try again later');
        await request.response.flush();
        await release.future;
      }, () async {
        final token = CancelToken();
        final pending = fixture.enqueue([_gallery(350)], token: token);
        final started = Stopwatch()..start();
        while (ehRequest.activeGalleryMetadataCooldownUntil == null && started.elapsed < _wait) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(ehRequest.activeGalleryMetadataCooldownUntil, deadline);
        token.cancel();
        final cancelled = await pending.timeout(_wait);
        expect(cancelled.items.single.status, _Status.notSubmitted);
        expect(cancelled.cancelled, isTrue);
        final earlyRetry = await fixture.enqueue([_gallery(350)]).timeout(_wait);
        expect(earlyRetry.retryAfter, deadline);
        expect(earlyRetry.items.single.status, _Status.notSubmitted);
        expect(requests, 1);
        expect(await GalleryDao.selectGalleries(), isEmpty);
        release.complete();
      });
    } finally {
      if (!release.isCompleted) {
        release.complete();
      }
    }
  });
}

Gallery _gallery(int gid, {int? pages, String? title, bool isEH = true}) => Gallery(
      galleryUrl: GalleryUrl(isEH: isEH, gid: gid, token: galleryToken),
      title: title ?? 'List gallery $gid',
      category: 'Non-H',
      cover: GalleryImage(url: 'https://example.invalid/cover.png'),
      pageCount: pages,
      rating: 3,
      hasRated: false,
      publishTime: _published,
      isExpunged: false,
      tags: LinkedHashMap(),
    );

GalleryDownloadedData _savedGallery(Gallery gallery) => GalleryDownloadedData(
      gid: gallery.gid,
      token: gallery.token,
      title: gallery.title,
      category: gallery.category,
      pageCount: gallery.pageCount!,
      galleryUrl: gallery.galleryUrl.url,
      publishTime: gallery.publishTime,
      downloadStatusIndex: DownloadStatus.paused.index,
      insertTime: _published,
      downloadOriginalImage: false,
      priority: 2,
      sortOrder: 3,
      groupName: 'Existing group',
      tags: '',
    );

GalleryDownloadRequest _details(Gallery gallery, {int pages = 1}) => GalleryDownloadRequest(
      gid: gallery.gid,
      token: gallery.token,
      title: gallery.title,
      category: gallery.category,
      pageCount: pages,
      galleryUrl: gallery.galleryUrl.url,
      publishTime: gallery.publishTime,
      downloadOriginalImage: false,
      group: 'Details group',
      tags: '',
    );

Map<String, Object> _metadata(int gid, {String token = galleryToken, String pages = '2'}) => {
      'gid': gid,
      'token': token,
      'title': 'API gallery $gid',
      'title_jpn': '',
      'category': 'Non-H',
      'thumb': 'https://example.invalid/cover.png',
      'filecount': pages,
      'rating': '3.00',
      'uploader': 'Synthetic uploader',
      'posted': '1767261600',
      'expunged': false,
      'filesize': 100,
      'torrentcount': '0',
      'tags': ['language:english'],
    };

void _jsonResponse(HttpRequest request, List<Object?> entries) {
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode({'gmetadata': entries}));
}

class _Fixture {
  _Fixture(this.root);

  final Directory root;
  final service = GalleryDownloadService();
  final network = _BatchNetwork();
  final _oldDb = appDb;
  final _oldPath = pathService;
  final _oldSetting = downloadSetting;
  final _oldNetworkSetting = networkSetting;
  final _oldLog = log;
  final _oldRequest = ehRequest;
  final _oldIsolate = isolateService;
  final _oldDatabaseWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;

  static Future<_Fixture> create() async {
    final root = await Directory.systemTemp.createTemp('jhentai-gallery-selection-');
    final fixture = _Fixture(root);
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = await Directory(join(root.path, 'tmp')).create();
    appDb = AppDb();
    log = _SilentLog();
    isolateService = _InlineIsolate();
    ehRequest = fixture.network;
    downloadSetting = DownloadSetting();
    await downloadSetting.initBean();
    await fixture.service.doInitBean();
    fixture.service.executor = _NeverRunExecutor();
    return fixture;
  }

  Future<GallerySelectionEnqueueResult> enqueue(
    Iterable<Gallery> galleries, {
    GalleryDownloadGroupChoice group = const GalleryDownloadGroupChoice('Selected group'),
    bool original = true,
    CancelToken? token,
    void Function(GalleryDownloadTaskIdentity)? onCreated,
  }) =>
      service.enqueueGallerySelection(
        galleries.map(GalleryDownloadCandidate.snapshot),
        group: group,
        downloadOriginalImage: original,
        cancelToken: token,
        onCreated: onCreated,
      );

  Future<void> cacheDetail(GalleryUrl url, String html) async {
    final keyUrl = Uri.parse(url.url).replace(queryParameters: {'p': '0', 'hc': '0'}).toString();
    final options = RequestOptions(path: keyUrl, extra: {EHCacheManager.realUriExtraKey: keyUrl});
    await DioCacheDao.insertCache(DioCacheData(
      cacheKey: CacheOptions.defaultCacheKeyBuilder(options),
      url: keyUrl,
      content: utf8.encode(jsonEncode(html)),
      headers: utf8.encode('{}'),
      expireDate: DateTime.now().add(const Duration(minutes: 2)),
    ));
  }

  Future<void> withLoopback(
    Future<void> Function(HttpRequest, List<List<dynamic>>) handle,
    Future<void> Function() exercise,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final overrides = _LoopbackOverrides(server.port);
    final previousOverrides = HttpOverrides.current;
    final previousProxy = SystemNetworkProxyPlatform.instance;
    SystemNetworkProxyPlatform.instance = _NoProxy();
    networkSetting = NetworkSetting()..proxyType.value = JProxyType.direct;
    await localConfigService.write(
      configKey: ConfigEnum.ehCookie,
      value: jsonEncode(['ipb_member_id=1234', 'ipb_pass_hash=synthetic-test-hash', 'igneous=synthetic-personal-cookie']),
    );
    server.listen((request) async {
      try {
        expect(request.method, 'POST');
        expect(request.uri.path, '/api.php');
        expect(request.headers[HttpHeaders.cookieHeader], isNull);
        expect(request.headers[HttpHeaders.authorizationHeader], isNull);
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>;
        expect(body.keys, unorderedEquals(['method', 'gidlist', 'namespace']));
        expect(body['method'], 'gdata');
        expect(body['namespace'], 1);
        final list = (body['gidlist'] as List).cast<List<dynamic>>();
        await handle(request, list);
      } finally {
        try {
          await request.response.close();
        } on SocketException {
          // The caller can cancel while the response is being sent.
        }
      }
    });
    try {
      await HttpOverrides.runWithHttpOverrides(() async {
        ehRequest = EHRequest();
        await ehRequest.doInitBean();
        await exercise();
      }, overrides);
    } finally {
      overrides.close();
      await server.close(force: true);
      SystemNetworkProxyPlatform.instance = previousProxy;
      HttpOverrides.global = previousOverrides;
      ehRequest = network;
    }
  }

  bool _closed = false;
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await service.shutdown();
    await network.lookups.close();
    await appDb.close();
    Get.reset();
    appDb = _oldDb;
    pathService = _oldPath;
    downloadSetting = _oldSetting;
    networkSetting = _oldNetworkSetting;
    ehRequest = _oldRequest;
    log = _oldLog;
    isolateService = _oldIsolate;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = _oldDatabaseWarning;
    await root.delete(recursive: true);
  }
}

class _BatchNetwork extends EHRequest {
  final lookups = StreamController<_Lookup>.broadcast();
  final detailRequests = <String>[];
  int requestCount = 0;

  @override
  Future<T> requestGalleryMetadatas<T>({
    required List<({int gid, String token})> list,
    required HtmlParser<T> parser,
    CancelToken? cancelToken,
  }) async {
    requestCount++;
    final response = Completer<List<Object?>>();
    lookups.add((list: list, token: cancelToken, response: response));
    return parser(Headers(), {'gmetadata': await response.future});
  }

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    detailRequests.add(galleryUrl);
    throw StateError('No synthetic detail request was configured');
  }
}

class _NeverRunExecutor implements EHExecutor {
  @override
  Future<R> scheduleTask<R>(int priority, AsyncTask<R> task) => Completer<R>().future;

  @override
  void cancelTask(AsyncTask task) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InlineIsolate extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async => await callback(message);
}

class _NoProxy extends SystemNetworkProxyPlatform {
  @override
  Future<bool> getProxyEnable() async => false;
}

class _LoopbackOverrides extends HttpOverrides {
  _LoopbackOverrides(this.port);

  final int port;
  final _clients = <HttpClient>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final native = createProxyHttpClient()..findProxy = (_) => 'DIRECT';
    _clients.add(native);
    return _LoopbackClient(native, port);
  }

  void close() {
    for (final client in _clients) {
      client.close(force: true);
    }
  }
}

class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.native, this.port);

  final HttpClient native;
  final int port;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    expect((method, url.host, url.path), ('POST', 'api.e-hentai.org', '/api.php'));
    return native.openUrl(method, Uri.http('127.0.0.1:$port', url.path, url.queryParameters));
  }

  @override
  Duration? get connectionTimeout => native.connectionTimeout;

  @override
  set connectionTimeout(Duration? timeout) => native.connectionTimeout = timeout;

  @override
  set idleTimeout(Duration timeout) => native.idleTimeout = timeout;

  @override
  void close({bool force = false}) => native.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
