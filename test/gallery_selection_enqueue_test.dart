import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Value;
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/setting/download/setting_download_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

typedef _Status = GallerySelectionEnqueueStatus;
const _wait = Duration(seconds: 8);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GallerySelectionFixture fixture;
  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
  });

  test('eight selected snapshots report additions, existing tasks, duplicates, failures and cancellation in selection order', () async {
    final existing = selectionGallery(90, pages: 8);
    final other = AppDb();
    try {
      await other.into(other.galleryDownloaded).insert(_savedGallery(existing));
    } finally {
      await other.close();
    }

    final stop = CancelToken();
    final created = <GalleryDownloadTaskIdentity>[];
    final first = selectionGallery(80, pages: 2);
    final pendingMetadata = fixture.network.lookups.stream.first;
    final operation = fixture.enqueue(
      [
        first,
        selectionGallery(90),
        selectionGallery(80, pages: 15),
        selectionGallery(40),
        selectionGallery(75, isEH: false),
        selectionGallery(65, pages: 3),
        selectionGallery(55),
        selectionGallery(45, pages: 9),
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
    lookup.response.complete([selectionMetadata(55), selectionMetadata(75, pages: '6'), selectionMetadata(40, pages: '0'), selectionMetadata(999)]);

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
    expect((await GalleryDao.selectGallery(75))!.galleryUrl, selectionGallery(75, isEH: false).galleryUrl.url);
    expect((await GalleryDao.selectGallery(75))!.pageCount, 6);
    expect(fixture.network.detailRequests, isEmpty);
  });

  test('complete list, local archive and cached details enqueue with zero requests for supplementary metadata', () async {
    final archived = selectionGallery(62, pages: 4);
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
      insertTime: gallerySelectionPublishTime,
      groupName: 'Archives',
    ));
    final cached = selectionGallery(53);
    await fixture.cacheDetail(cached.galleryUrl, detailPageHtml(cached.galleryUrl, pages: 7));

    final result = await fixture.enqueue([selectionGallery(91, pages: 1), selectionGallery(62, title: ''), cached]).timeout(_wait);
    expect(result.items.map((item) => item.status), List.filled(3, _Status.queued));
    expect((await GalleryDao.selectGallery(62))!.title, 'Local library title');
    expect((await GalleryDao.selectGallery(62))!.pageCount, 4);
    expect((await GalleryDao.selectGallery(53))!.pageCount, 7);
    expect(fixture.network.requestCount, 0);
    expect(fixture.network.detailRequests, isEmpty);
    expect((await ArchiveDao.selectArchives()).single.groupName, 'Archives');
  });

  test('the same incomplete gallery shares an in-flight selection with another batch and the card action', () async {
    final gallery = selectionGallery(101);
    final pending = fixture.network.lookups.stream.first;
    final first = fixture.enqueue([gallery]);
    final lookup = await pending.timeout(_wait);
    final second = fixture.enqueue([gallery], group: const GalleryDownloadGroupChoice('Different group'), original: false);
    final card = fixture.service.enqueueGalleryWithDefaults(gallery);
    lookup.response.complete([selectionMetadata(gallery.gid)]);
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
    final gallery = selectionGallery(115, pages: 2);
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
    final gallery = selectionGallery(122);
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
    (await nextLookup.timeout(_wait)).response.complete([selectionMetadata(gallery.gid)]);
    expect((await retry.timeout(_wait)).items.single.status, _Status.queued);
    expect((await GalleryDao.selectGalleries()).single.groupName, 'Retry group');
  });

  test('a transaction that cannot prepare its download directory creates no task, group or receipt', () async {
    final validPath = downloadSetting.downloadPath.value;
    final file = await File(join(fixture.root.path, 'not-a-directory')).create();
    downloadSetting.downloadPath.value = file.path;
    final creations = <GalleryDownloadTaskIdentity>[];
    final gallery = selectionGallery(126, pages: 2);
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
    final gallery = selectionGallery(132);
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
    (await nextLookup.timeout(_wait)).response.complete([selectionMetadata(gallery.gid, pages: '3')]);
    final queued = (await next.timeout(_wait)).items.single;
    expect(queued.status, _Status.queued);
    abandoned.response.complete([selectionMetadata(gallery.gid, pages: '123')]);
    await Future<void>.delayed(Duration.zero);
    final entry = (await GalleryDao.selectQueueEntries(appDb)).single;
    expect(entry.taskId, queued.task!.taskId);
    expect(entry.gallery.pageCount, 3);
    expect(entry.gallery.groupName, 'Second selection');
  });

  test('a detail action and deletion supersede a late batch lookup for the same GID', () async {
    final gallery = selectionGallery(140);
    final pending = fixture.network.lookups.stream.first;
    final batch = fixture.enqueue([gallery]);
    final lookup = await pending.timeout(_wait);
    final created = <GalleryDownloadTaskIdentity>[];
    final detail = await fixture.service.downloadGallery(_details(gallery), onCreated: created.add);
    expect(detail.task, created.single);
    final selectedBeforeDeletion = await fixture.enqueue([selectionGallery(gallery.gid, pages: 9)]).timeout(_wait);
    expect(selectedBeforeDeletion.items.single.status, _Status.alreadyExists);
    await fixture.service.deleteGalleryByGid(gallery.gid);
    final replacement = await fixture.service.downloadGallery(_details(gallery, pages: 2));
    expect(replacement.task!.taskId, isNot(detail.task!.taskId));
    lookup.response.complete([selectionMetadata(gallery.gid, pages: '123')]);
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
      final gallery = selectionGallery(gid, pages: 2);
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
    final first = await fixture.service.downloadGallery(_details(selectionGallery(151)), confirmedGroup: opened.confirm('Confirmed'));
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
    final batch = fixture.enqueue([selectionGallery(152)], group: beforeRename.confirm(beforeRename.initialGroup));
    final lookup = await pending.timeout(_wait);
    await fixture.service.renameGroup('Confirmed', 'Renamed');
    expect(restored.captureGalleryDownloadGroups(fixture.service.allGroups).initialGroup, 'default'.tr);
    expect(restored.lastGalleryDownloadGroup, 'Confirmed');
    lookup.response.complete([selectionMetadata(152)]);
    expect((await batch.timeout(_wait)).items.single.status, _Status.queued);
    expect((await GalleryDao.selectGallery(152))!.groupName, 'default'.tr);
    expect((await GalleryGroupDao.selectGalleryGroups()).map((group) => group.groupName), isNot(contains('Confirmed')));

    final captured = restored.captureGalleryDownloadGroups(fixture.service.allGroups).confirm('Renamed');
    await fixture.service.updateGroup(fixture.service.galleryDownloadInfos[151]!, 'Moved group');
    await fixture.service.deleteGroup('Renamed');
    await fixture.enqueue([selectionGallery(153, pages: 2)], group: captured).timeout(_wait);
    expect((await GalleryDao.selectGallery(153))!.groupName, 'default'.tr);
    expect((await GalleryGroupDao.selectGalleryGroups()).map((group) => group.groupName), isNot(contains('Renamed')));
    await fixture.service.updateGroup(fixture.service.galleryDownloadInfos[153]!, 'Edited group');
    expect(restored.lastGalleryDownloadGroup, 'default'.tr);

    await fixture.enqueue([selectionGallery(154, pages: 1)], group: const GalleryDownloadGroupChoice('Manual group')).timeout(_wait);
    expect(restored.lastGalleryDownloadGroup, 'Manual group');
    expect(await fixture.service.enqueueGalleryWithDefaults(selectionGallery(155, pages: 1)), GalleryEnqueueResult.queued);
    expect((await GalleryDao.selectGallery(155))!.groupName, 'Manual group');
    await restored.saveDefaultGalleryGroup('Fixed setting');
    expect(await fixture.service.enqueueGalleryWithDefaults(selectionGallery(156, pages: 1)), GalleryEnqueueResult.queued);
    expect((await GalleryDao.selectGallery(156))!.groupName, 'Fixed setting');
    expect(restored.lastGalleryDownloadGroup, 'Manual group');
  });

  test('one gdata POST queues both valid selections around a row without filesize', () async {
    final selected = [selectionGallery(801), selectionGallery(802), selectionGallery(803, isEH: false)];
    final posts = <List<List<dynamic>>>[];
    await fixture.withLoopback((request, list) async {
      posts.add(list);
      _jsonResponse(request, [
        selectionMetadata(803, pages: '11'),
        Map<String, Object>.of(selectionMetadata(802))..remove('filesize'),
        selectionMetadata(801, pages: '2'),
        {'gid': 999, 'filesize': []},
        ['malformed response entry'],
        {'gid': '803', 'token': galleryToken},
      ]);
    }, () async {
      final result = await fixture.enqueue(selected).timeout(_wait);
      expect(posts, [
        [for (final gallery in selected) [gallery.gid, galleryToken]],
      ]);
      expect(result.items.map((item) => item.gallery.gid), [801, 802, 803]);
      expect(result.items.map((item) => item.status), [_Status.queued, _Status.failed, _Status.queued]);
      expect(result.items[1].failure, GallerySelectionEnqueueFailure.metadataUnavailable);
      expect(fixture.network.detailRequests, isEmpty);
      final queued = {for (final row in await GalleryDao.selectGalleries()) row.gid: row};
      expect(queued.keys, unorderedEquals([801, 803]));
      expect(queued[801]!.pageCount, 2);
      expect(queued[803]!.pageCount, 11);
      expect(queued[803]!.galleryUrl, selected[2].galleryUrl.url);
      expect(queued.values.map((row) => row.groupName), everyElement('Selected group'));
      expect(queued.values.map((row) => row.downloadOriginalImage), everyElement(true));
    });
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
            switch (gid) {
              217 => selectionMetadata(gid, token: '0123345678'),
              216 => selectionMetadata(gid, pages: '2001'),
              215 => selectionMetadata(gid, pages: '0x20'),
              214 => selectionMetadata(gid, pages: '999999999999999999999999'),
              213 => selectionMetadata(gid)..['posted'] = 'invalid',
              212 => selectionMetadata(gid)..['tags'] = ['language:english', 1],
              211 => selectionMetadata(gid)..['filecount'] = 2,
              210 => selectionMetadata(gid)..['filesize'] = -1,
              209 => selectionMetadata(gid)..['filesize'] = '100',
              _ => selectionMetadata(gid),
            },
        if (selected.contains(218)) selectionMetadata(218),
        if (selected.contains(220)) {'gid': 999, 'error': 'Synthetic unrelated row'},
      ]);
    }, () async {
      final result = await fixture.enqueue(gids.map(selectionGallery)).timeout(_wait);
      expect(result.items.map((item) => item.gallery.gid), gids);
      expect(result.items.where((item) => item.status == _Status.failed).map((item) => item.gallery.gid), [for (var gid = 219; gid >= 209; gid--) gid]);
      expect(result.items.where((item) => item.status == _Status.queued).length, 17);
      expect(received, [gids.take(25).toList(), gids.skip(25).toList()]);
      expect(arrivals.last - arrivals.first, greaterThanOrEqualTo(const Duration(seconds: 1)));
      expect(ehRequest.cookies.singleWhere((cookie) => cookie.name == 'ipb_pass_hash').value, 'synthetic-test-hash');
      expect((await GalleryDao.selectGalleries()).length, 17);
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
        _jsonResponse(request, [for (final item in list) selectionMetadata(item[0] as int)]);
      }
    }, () async {
      final result = await fixture.enqueue([
        selectionGallery(299, pages: 1),
        for (int gid = 300; gid < 325; gid++) selectionGallery(gid),
        selectionGallery(325, pages: 1),
        selectionGallery(326),
      ]).timeout(_wait);
      final retryAfter = result.retryAfter!;
      expect(retryAfter.isAfter(DateTime.now()), isTrue);
      expect(result.cancelled, isFalse);
      expect(result.items.where((item) => item.status == _Status.queued).map((item) => item.gallery.gid), [299, 325]);
      expect(result.items.where((item) => item.status == _Status.notSubmitted).length, 26);
      expect(count, 1);

      ehRequest = EHRequest();
      await ehRequest.doInitBean();
      final earlyRetry = await fixture.enqueue([selectionGallery(326)]).timeout(_wait);
      expect(earlyRetry.retryAfter, retryAfter);
      expect(earlyRetry.items.single.status, _Status.notSubmitted);
      expect(count, 1);

      await Future<void>.delayed(retryAfter.difference(DateTime.now()) + const Duration(milliseconds: 50));
      final permitted = await fixture.enqueue([selectionGallery(326)]).timeout(_wait);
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
        final pending = fixture.enqueue([selectionGallery(350)], token: token);
        final started = Stopwatch()..start();
        while (ehRequest.activeGalleryMetadataCooldownUntil == null && started.elapsed < _wait) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(ehRequest.activeGalleryMetadataCooldownUntil, deadline);
        token.cancel();
        final cancelled = await pending.timeout(_wait);
        expect(cancelled.items.single.status, _Status.notSubmitted);
        expect(cancelled.cancelled, isTrue);
        final earlyRetry = await fixture.enqueue([selectionGallery(350)]).timeout(_wait);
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

GalleryDownloadedData _savedGallery(Gallery gallery) => GalleryDownloadedData(
      gid: gallery.gid,
      token: gallery.token,
      title: gallery.title,
      category: gallery.category,
      pageCount: gallery.pageCount!,
      galleryUrl: gallery.galleryUrl.url,
      publishTime: gallery.publishTime,
      downloadStatusIndex: DownloadStatus.paused.index,
      insertTime: gallerySelectionPublishTime,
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

void _jsonResponse(HttpRequest request, List<Object?> entries) {
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode({'gmetadata': entries}));
}
