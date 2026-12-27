import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:extended_image/extended_image.dart' show clearMemoryImageCache;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/loading_state.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/page_bookmark_service.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart' show HtmlParser;

import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(42, 24);
  late _Requests requests;
  setUp(fixture.install);

  void testReader(String name, int? preload, Future<void> Function(WidgetTester, ReadPageLogic) run) {
    testWidgets(name, (tester) async {
      final previous = ehRequest;
      ehRequest = requests = _Requests(fixture);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(620, 680);
      addTearDown(tester.view.reset);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
      if (preload != null) {
        readSetting.preloadPageCount.value = preload;
      }
      readSetting.showThumbnails.value = true;
      late ReadPageLogic reader;
      try {
        await tester.pumpWidget(GetMaterialApp(
          locale: const Locale('en', 'US'),
          translations: LocaleText(),
          home: const Scaffold(),
          getPages: [
            GetPage(
              name: '/reader',
              page: () => const ReadPage(),
              binding: BindingsBuilder(() {
                reader = ReadPageLogic(readPageInfo: Get.arguments as ReadPageInfo);
                if (preload != null) {
                  // Only one request can start until the test releases its response.
                  reader.executor.concurrency = 1;
                  reader.executor.rate = null;
                }
                Get.put<ReadPageLogic>(reader);
              }),
            ),
          ],
        ));
        Get.toNamed<void>('/reader',
            arguments: ReadPageInfo(
              mode: ReadMode.online,
              gid: fixture.gid,
              token: '0123456789',
              galleryTitle: 'Reader menu',
              initialIndex: 0,
              pageCount: fixture.pageCount,
              galleryUrl: 'https://example.invalid/gallery',
              readProgressRecordStorageKey: 'reader-menu',
              useSuperResolution: false,
            ));
        await pumpUntil(tester, () => requests.groups.isNotEmpty && reader.isOnlinePageVisible(0));
        await tester.pump(const Duration(milliseconds: 400));
        await run(tester, reader);
        expect(tester.takeException(), isNull);
      } finally {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        requests.release();
        try {
          await fixture.close(tester);
        } finally {
          ehRequest = previous;
          clearMemoryImageCache();
        }
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  Future<void> toggle(WidgetTester tester, ReadPageLogic reader) async {
    reader.toggleMenu();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    await tester.pump();
  }

  for (final preload in [0, 1, 3]) {
    testReader('the online strip shares discovery and releases only its own queued pages with preload $preload', preload, (tester, reader) async {
      final state = reader.state;
      List<int> pending() => [
            for (final (i, status) in state.parseImageHrefsStates.indexed)
              if (status == LoadingState.loading) i
          ];
      final originals = [for (int i = 0; i <= preload; i++) i];
      expect(pending(), originals);
      await toggle(tester, reader);
      final shared = pending();
      expect(shared.length, greaterThan(originals.length));
      expect(shared, containsAll(reader.getCurrentVisibleThumbnails().map((item) => item.index)));
      await toggle(tester, reader);
      expect(state.thumbnailsScrollController.isAttached, isFalse);
      expect(pending(), originals);
      expect(reader.executor.waitingCount, preload);
      expect(requests.groups.single.isCancelled, isFalse);
      await toggle(tester, reader);
      expect(pending(), shared);

      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(requests.groups.single.isCancelled, isTrue);
      expect(pending(), isEmpty);
      expect(reader.executor.scheduledCount, 0);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpUntil(tester, () => requests.groups.length == 2 && pending().length == shared.length);
      expect(pending(), shared);
      expect(tester.takeException(), isNull);

      reader.jump2ImageIndex(18);
      await pumpUntil(tester, () => reader.isOnlinePageVisible(18) && reader.getCurrentVisibleThumbnails().any((item) => item.index == 18));
      requests.discovery.complete();
      await pumpUntil(tester, () => requests.pages.isNotEmpty);
      expect(requests.pages.single.index, 18);
      await toggle(tester, reader);
      expect(requests.pages.single.token.isCancelled, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(requests.pages.single.token.isCancelled, isTrue);
      requests.original.complete();
      await tester.pump();
      expect(reader.executor.scheduledCount, 0);
      expect(state.images, everyElement(isNull));
    });
  }

  testReader('returning to an open strip resumes the visible body with the default request limits', null, (tester, reader) async {
    await toggle(tester, reader);
    final navigator = Navigator.of(tester.element(find.byType(ReadPage)));
    navigator.push(PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, __, ___) => const Scaffold(),
    ));
    await pumpUntil(tester, () => !reader.isOnlinePageVisible(0) && reader.executor.scheduledCount == 0);
    expect(requests.groups.single.isCancelled, isTrue);
    navigator.pop();
    await pumpUntil(tester, () => reader.isOnlinePageVisible(0) && requests.groups.length == 2);
    expect(reader.state.isMenuOpen, isTrue);
    expect(reader.state.thumbnailsScrollController.isAttached, isTrue);
    expect(requests.groups.last.isCancelled, isFalse);
    requests.discovery.complete();
    await pumpUntil(tester, () => requests.pages.isNotEmpty);
    expect(requests.pages.first.index, 0);
    requests.original.complete();
    await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null);
    expect(reader.state.images[0]?.url, fixture.images.first.url);
    expect(requests.pages.where((page) => page.index == 0), hasLength(1));
    expect(requests.groups, hasLength(2));
  });

  testReader('a bookmark write survives a menu close and a jump while the online originals are still pending', 0, (tester, reader) async {
    await toggle(tester, reader);
    final add = find.byTooltip('bookmarkPage'.trParams({'page': '1'}));
    final button = find.descendant(of: add, matching: find.byType(IconButton));
    await pumpUntil(tester, () => button.evaluate().isNotEmpty && tester.widget<IconButton>(button).onPressed != null);
    // Queue the insert behind an open transaction until the strip has remounted.
    final entered = Completer<void>();
    final release = Completer<void>();
    final barrier = appDb.transaction(() async {
      entered.complete();
      await release.future;
    });
    try {
      await pumpOperation(tester, entered.future);
      await tester.tap(button);
      await tester.pump();
      expect(tester.widget<IconButton>(button).onPressed, isNull);
      await toggle(tester, reader);
      expect(reader.state.thumbnailsScrollController.isAttached, isFalse);
      reader.jump2ImageIndex(18);
      await pumpUntil(tester, () => reader.isOnlinePageVisible(18));
      await toggle(tester, reader);
      expect(reader.getCurrentVisibleThumbnails().map((item) => item.index), contains(18));
    } finally {
      release.complete();
      await pumpOperation(tester, barrier);
    }
    final pages = pageBookmarkService.getPages(fixture.gid, pageCount: fixture.pageCount);
    expect(await pumpOperation(tester, pages), [0]);
    reader.jump2ImageIndex(0);
    final saved = find.byTooltip('removePageBookmark'.trParams({'page': '1'}));
    await pumpUntil(tester, () => saved.hitTestable().evaluate().isNotEmpty);
    expect(reader.isOnlinePageVisible(0), isTrue);
    expect(requests.pages, isEmpty);
  });

  for (final direction in [ReadDirection.top2bottomList, ReadDirection.left2rightList]) {
    for (final known in [true, false]) {
      final stage = known ? 'URL' : 'href';
      testWidgets('$direction resumes both copies of a pending $stage indicator during a list jump', (tester) async {
        final previous = ehRequest;
        ehRequest = requests = _Requests(fixture);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(640, 640);
        addTearDown(tester.view.reset);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        readSetting.readDirection.value = direction;
        readSetting.showThumbnails.value = false;
        try {
          await tester.pumpWidget(GetMaterialApp(
            locale: const Locale('en', 'US'),
            translations: LocaleText(),
            home: const Scaffold(),
            getPages: [GetPage(name: '/reader', page: () => const ReadPage())],
          ));
          Get.toNamed<void>('/reader',
              arguments: ReadPageInfo(
                mode: ReadMode.online,
                gid: fixture.gid,
                token: '0123456789',
                galleryTitle: 'Overlapping pages',
                initialIndex: 0,
                pageCount: fixture.pageCount,
                galleryUrl: 'https://example.invalid/gallery',
                readProgressRecordStorageKey: 'overlapping-pages',
                useSuperResolution: false,
                resolvedThumbnails: known
                    ? [
                        for (final (i, image) in fixture.images.indexed)
                          (imageIndex: i, thumbnail: GalleryThumbnail(href: '/s/0123456789/${fixture.gid}-${i + 1}', thumbUrl: image.url, isLarge: true)),
                      ]
                    : null,
              ));
          await tester.pump();
          final reader = Get.find<ReadPageLogic>();
          final indicator = known ? reader.parseImageUrlStateId : reader.parseImageHrefsStateId;
          Finder copies(String id) => find.byWidgetPredicate((w) => w is GetBuilder<ReadPageLogic> && w.id == '$id::0', skipOffstage: false);
          await pumpUntil(tester, () => reader.isOnlinePageVisible(0) && (known ? requests.pages.isNotEmpty : requests.groups.isNotEmpty));
          await tester.pump(const Duration(milliseconds: 400));
          expect(copies(indicator), findsOneWidget);

          // The target is just outside the layout cache. The incoming list
          // also mounts page zero while the outgoing list still paints it.
          const frame = Duration(milliseconds: 16);
          reader.jump2ImageIndex(6);
          await tester.pump(frame);
          await tester.pump(frame);
          expect(reader.isOnlinePageVisible(0), isTrue);
          expect(copies(reader.onlineImageId), findsNWidgets(2));
          expect(copies(indicator), findsNWidgets(2));
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
          await tester.idle();
          expect(reader.executor.waitingCount, 0);
          expect(known ? requests.pages.first.token.isCancelled : requests.groups.first.isCancelled, isTrue);
          expect(copies(indicator), findsNWidgets(2));
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump(frame);
          expect(tester.takeException(), isNull);

          await pumpUntil(tester, () => reader.isOnlinePageVisible(6));
          requests.release();
          await pumpUntil(tester, () => reader.state.imageContainerSizes[6] != null);
          expect(reader.state.images[6]?.url, fixture.images[6].url);
          expect(requests.pages.where((page) => page.index == 6 && !page.token.isCancelled), hasLength(1));
          expect(tester.takeException(), isNull);
        } finally {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          requests.release();
          try {
            await fixture.close(tester);
          } finally {
            ehRequest = previous;
            clearMemoryImageCache();
          }
        }
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
    }
  }
}

class _Requests extends EHRequest {
  _Requests(this.fixture);

  final ReaderWorkflowFixture fixture;
  final discovery = Completer<void>();
  final original = Completer<void>();
  final groups = <CancelToken>[];
  final pages = <({int index, CancelToken token})>[];

  void release() {
    if (!discovery.isCompleted) {
      discovery.complete();
    }
    if (!original.isCompleted) {
      original.complete();
    }
  }

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    groups.add(cancelToken!);
    await discovery.future;
    return DetailPageInfo(
      imageNoFrom: 0,
      imageNoTo: fixture.pageCount - 1,
      imageCount: fixture.pageCount,
      currentPageNo: 1,
      pageCount: 1,
      thumbnails: [
        for (final (index, image) in fixture.images.indexed)
          GalleryThumbnail(href: '/s/0123456789/${fixture.gid}-${index + 1}', thumbUrl: image.url, isLarge: true),
      ],
    ) as T;
  }

  @override
  Future<T> requestImagePage<T>(String href,
      {String? reloadKey, CancelToken? cancelToken, bool useCacheIfAvailable = true, required HtmlParser<T> parser}) async {
    final index = int.parse(href.split('-').last) - 1;
    pages.add((index: index, token: cancelToken!));
    await original.future;
    return GalleryImage(url: fixture.images[index].url) as T;
  }
}
