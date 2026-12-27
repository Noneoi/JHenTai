import 'dart:async';

import 'package:dio/dio.dart' show CancelToken;
import 'package:extended_image/extended_image.dart' show clearMemoryImageCache;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/loading_state.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/online_reader_image.dart';
import 'package:jhentai/src/pages/read/layout/base/online_reader_body.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_original_pages.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/read/reader_text_panel.dart';
import 'package:jhentai/src/pages/read/reader_text_session.dart';
import 'package:jhentai/src/service/macos_reader_language.dart';
import 'package:jhentai/src/service/macos_reader_page_files.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart' show HtmlParser;

import 'fixtures/pump_io.dart';
import 'fixtures/reader_file_channel.dart';
import 'fixtures/reader_image_server.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const language = MethodChannel('jhentai/reader_language');
  final fixture = ReaderWorkflowFixture(42, 8);
  final panel = find.byType(ReaderTextPanel);
  final body = find.byType(OnlineReaderBody, skipOffstage: false);
  late _Site site;
  late _Reader reader;
  late List<MethodCall> calls;
  late Completer<Map<String, Object>> recognition;
  late ValueNotifier<GalleryImage?> secondCopy;
  late ReaderImageServer server;
  setUp(fixture.install);

  GalleryImage original(int page) => GalleryImage(url: fixture.images[page].url);

  void testReader(String name, WidgetTesterCallback run, {bool copy = false}) {
    testWidgets(name, (tester) async {
      server = (await tester.runAsync(ReaderImageServer.start))!;
      final previousClient = debugNetworkImageHttpClientProvider;
      final client = ReaderSocketAccess().createHttpClient(null)
        ..findProxy = (uri) => uri.host == '127.0.0.1' && uri.port == server.port ? 'DIRECT' : throw StateError('Unexpected body transport');
      debugNetworkImageHttpClientProvider = () => client;
      final saved = ehRequest;
      ehRequest = site = _Site();
      calls = [];
      recognition = Completer<Map<String, Object>>();
      secondCopy = ValueNotifier<GalleryImage?>(null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 650);
      addTearDown(tester.view.reset);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(macosReaderPageOperations, readerFileOperation);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(language, (call) async {
        calls.add(call);
        if (call.method == 'recognize') {
          return recognition.future;
        }
        if (call.method == 'cancel') {
          return {'status': 'cancelled'};
        }
        fail('Unexpected language operation');
      });
      readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
      readSetting.preloadPageCount.value = 0;
      readSetting.showThumbnails.value = false;
      try {
        await tester.pumpWidget(GetMaterialApp(
          locale: const Locale('en', 'US'),
          translations: LocaleText(),
          home: const Scaffold(),
          getPages: [
            GetPage(
              name: '/reader',
              binding: BindingsBuilder(() {
                reader = _Reader(Get.arguments as ReadPageInfo);
                Get.put<ReadPageLogic>(reader);
              }),
              page: () => copy
                  ? Stack(children: [
                      const ReadPage(),
                      ValueListenableBuilder<GalleryImage?>(
                        valueListenable: secondCopy,
                        builder: (_, image, __) => image == null
                            ? const SizedBox.shrink()
                            : OnlineReaderBody(reader: reader, index: 6, image: image, builder: (_) => const SizedBox.shrink()),
                      ),
                    ])
                  : const ReadPage(),
            ),
          ],
        ));
        Get.toNamed<void>('/reader',
            arguments: ReadPageInfo(
              mode: ReadMode.online,
              gid: fixture.gid,
              token: '0123456789',
              galleryTitle: 'Reader text session',
              initialIndex: 6,
              pageCount: fixture.pageCount,
              galleryUrl: 'https://book.invalid/gallery',
              readProgressRecordStorageKey: 'reader-text-session',
              useSuperResolution: false,
              resolvedThumbnails: [
                for (final (index, image) in fixture.images.indexed)
                  (imageIndex: index, thumbnail: GalleryThumbnail(href: 'https://book.invalid/page/$index', thumbUrl: image.url, isLarge: true)),
              ],
            ));
        await pumpUntil(tester, () => site.requests.isNotEmpty && reader.isOnlinePageVisible(6));
        await tester.pump(const Duration(milliseconds: 400));
        expect(site.requests.single.href, endsWith('/6'));
        expect(reader.state.parseImageUrlStates[6], LoadingState.loading);
        await run(tester);
        expect(server.targets, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        reader.closeOnlineReader();
        if (!recognition.isCompleted) {
          recognition.complete({'status': 'cancelled'});
        }
        site.release();
        try {
          await fixture.close(tester);
        } finally {
          secondCopy.dispose();
          binding.defaultBinaryMessenger.setMockMethodCallHandler(language, null);
          binding.defaultBinaryMessenger.setMockMethodCallHandler(macosReaderPageOperations, null);
          ehRequest = saved;
          clearMemoryImageCache();
          client.close(force: true);
          debugNetworkImageHttpClientProvider = previousClient;
          await tester.runAsync(server.close);
        }
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !ReaderOriginalPages.isSupported);
  }

  Future<ReaderTextSession> openPanel(WidgetTester tester, {bool fromMenu = false}) async {
    if (fromMenu) {
      reader.toggleMenu();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      await tester.tap(find.byTooltip('readerTextTools'.tr));
    } else {
      reader.openPageText(6);
    }
    await tester.pump();
    expect(reader.state.isMenuOpen, isFalse);
    final session = reader.pageText!;
    expect(session.index, 6);
    expect(tester.widget<ReaderTextPanel>(panel).session, same(session));
    return session;
  }

  Future<void> publishBeforeBuild(WidgetTester tester, {bool stale = true}) async {
    // The stale URL is deliberately absent from the cache. Any transport
    // would reach this test's own loopback server.
    final old = stale ? GalleryImage(url: server.url('/discard.png')) : original(6);
    site.requests.single.reply.complete(old);
    await tester.idle();
    expect(reader.state.images[6], same(old));
    expect(reader.state.parseImageUrlStates[6], LoadingState.success);
    expect(body, findsNothing);
    expect(reader.attaches, isEmpty);
    expect(panel, findsOneWidget);
  }

  Future<void> expectFresh(WidgetTester tester) async {
    await pumpUntil(tester, () => site.requests.length >= 2);
    expect(site.requests.map((r) => r.cache), [true, false]);
    expect(site.requests.last.href, endsWith('/6'));
    expect(site.requests.last.reload, isNull);
    final fresh = original(0);
    site.requests.last.reply.complete(fresh);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[6] != null);
    expect(reader.state.images[6], same(fresh));
    expect(tester.widget<OnlineReaderBody>(body).image, same(fresh));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(reader.isOnlinePageVisible(6), isTrue);
    expect(site.requests, hasLength(2));
    expect(reader.executor.scheduledCount, 0);
  }

  for (final mode in ['dismiss', 'replace', 'close', 'switch']) {
    testReader('a session change between URL publication and body mount handles panel $mode', (tester) async {
      final old = await openPanel(tester, fromMenu: mode == 'dismiss');
      await publishBeforeBuild(tester);
      final notices = <SchedulerPhase>[];
      var bodyNotices = 0;
      final removePanel = reader.addListenerId(reader.pageTextId, () => notices.add(binding.schedulerPhase));
      final removeBody = reader.addListenerId('${reader.onlineImageId}::6', () => bodyNotices++);
      ReaderTextSession? replacement;
      site.favoriteSessionRevision.value++;
      // Enqueue this before the body builds, so it runs before any deferred
      // notifications. The old data must already have been invalidated.
      binding.addPostFrameCallback((_) {
        expect(reader.pageText, isNull);
        expect(reader.state.images[6], isNull);
        expect(reader.state.parseImageUrlStates[6], LoadingState.idle);
        expect(notices, isEmpty);
        expect(bodyNotices, 0);
        expect(reader.attaches.single, (SchedulerPhase.persistentCallbacks, true));
        if (mode == 'replace') {
          reader.openPageText(6);
          replacement = reader.pageText;
        } else if (mode == 'close') {
          Get.back<void>();
        } else if (mode == 'switch') {
          reader.isSwitchingGallery = true;
          reader.closeOnlineReader();
          reader.switchGalleryHandler!(ReadPageInfo(
            mode: ReadMode.local,
            galleryTitle: 'Replacement book',
            initialIndex: 0,
            pageCount: fixture.pageCount,
            images: fixture.images,
            readProgressRecordStorageKey: 'replacement-book',
            useSuperResolution: false,
          ));
        }
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(reader.state.isMenuOpen, isFalse);
      expect(calls, isEmpty);
      final leaving = mode == 'close' || mode == 'switch';
      expect(notices, leaving ? isEmpty : equals([SchedulerPhase.postFrameCallbacks]));
      expect(bodyNotices, leaving ? 0 : 1);
      removePanel();
      removeBody();
      if (leaving) {
        await tester.pump();
        await tester.pump();
        expect(site.requests, hasLength(1));
        expect(reader.executor.scheduledCount, 0);
        if (mode == 'switch') {
          final next = Get.find<ReadPageLogic>();
          expect(next, isNot(same(reader)));
          expect(next.state.readPageInfo.galleryTitle, 'Replacement book');
          await pumpUntil(tester, () => next.state.imageContainerSizes[0] != null && next.state.visibleImageIndices.value.contains(0));
          await tester.pump(const Duration(milliseconds: 400));
          expect(next.delayInitCompleter.isCompleted, isTrue);
          expect(reader.isClosed, isTrue);
          expect(site.requests, hasLength(1));
          expect(Get.find<ReadPageLogic>(), same(next));
          expect(next.pageText, isNull);
          expect(panel, findsNothing);
        } else {
          await pumpUntil(tester, () => !Get.isRegistered<ReadPageLogic>());
        }
        return;
      }
      await expectFresh(tester);
      if (mode == 'replace') {
        expect(replacement, isNotNull);
        expect(replacement, isNot(same(old)));
        expect(reader.pageText, same(replacement));
        expect(tester.widget<ReaderTextPanel>(panel).session, same(replacement));
      } else {
        expect(reader.pageText, isNull);
        expect(panel, findsNothing);
      }
    });
  }

  testReader('an unchanged session keeps the open panel and a user dismissal still notifies immediately', (tester) async {
    final session = await openPanel(tester, fromMenu: true);
    await publishBeforeBuild(tester, stale: false);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[6] != null);
    await tester.pumpAndSettle();
    expect(reader.isOnlinePageVisible(6), isTrue);
    expect(reader.pageText, same(session));
    expect(tester.widget<ReaderTextPanel>(panel).session, same(session));
    expect(reader.attaches.first, (SchedulerPhase.persistentCallbacks, false));
    final notices = <SchedulerPhase>[];
    final remove = reader.addListenerId(reader.pageTextId, () => notices.add(binding.schedulerPhase));
    reader.closePageText();
    expect(notices, [SchedulerPhase.idle]);
    remove();
    await tester.pump();
    expect(panel, findsNothing);
    expect(site.requests, hasLength(1));
    expect(calls, isEmpty);
  });

  for (final action in ['language', 'close']) {
    testReader('pointer pressed on old $action control ahead of stale body', (tester) async {
      final old = await openPanel(tester, fromMenu: true);
      final target = action == 'language' ? find.text('Japanese') : find.descendant(of: panel, matching: find.byIcon(Icons.close));
      expect(target.hitTestable(), findsOneWidget);
      final pointer = await tester.startGesture(tester.getCenter(target));
      await publishBeforeBuild(tester);
      site.favoriteSessionRevision.value++;
      if (action == 'close') {
        binding.addPostFrameCallback((_) => reader.openPageText(6));
      }
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(old.source, isNull);
      // This up still reaches the old controls. The panel rebuilds next frame.
      expect(tester.widget<ReaderTextPanel>(panel).session, same(old));
      final next = reader.pageText;
      if (action == 'close') {
        expect(next, isNotNull);
        expect(next, isNot(same(old)));
      } else {
        expect(next, isNull);
      }
      await pointer.up();
      expect(tester.takeException(), isNull);
      expect(old.source, isNull);
      expect(reader.pageText, same(next));
      expect(calls, isEmpty);
      await expectFresh(tester);
      expect(reader.pageText, same(next));
      if (next != null) {
        expect(tester.widget<ReaderTextPanel>(panel).session, same(next));
        await tester.tap(find.descendant(of: panel, matching: find.byIcon(Icons.close)));
        await tester.pump();
        expect(reader.pageText, isNull);
      }
      expect(panel, findsNothing);
    });
  }

  Future<ReaderTextSession> openLoaded(WidgetTester tester) async {
    site.requests.single.reply.complete(original(6));
    await pumpUntil(tester, () => reader.state.imageContainerSizes[6] != null);
    // Let the placeholder give way to the measured original before opening.
    await pumpUntil(tester, () => reader.isOnlinePageVisible(6) && find.byType(DecodedReaderImage).hitTestable().evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(reader.isOnlinePageVisible(6), isTrue);
    return (await openPanel(tester))..chooseSource(ReaderTextLanguage.japanese);
  }

  testReader('a second online copy cancels pending recognition before a late result can reach the replacement panel', (tester) async {
    final old = await openLoaded(tester);
    final task = old.recognize();
    await pumpUntil(tester, () => calls.any((call) => call.method == 'recognize'));
    final request = calls.single.arguments['id'];
    site.favoriteSessionRevision.value++;
    secondCopy.value = reader.state.images[6]!;
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(reader.attaches.last, (SchedulerPhase.persistentCallbacks, true));
    expect(reader.pageText, isNull);
    expect(old.action, isNull);
    expect(calls.last.method, 'cancel');
    expect(calls.last.arguments['id'], request);
    secondCopy.value = null;
    await expectFresh(tester);
    final replacement = await openPanel(tester);
    recognition.complete({
      'status': 'ready',
      'language': 'japanese',
      'lines': ['Late synthetic text']
    });
    await pumpOperation(tester, task);
    expect(old.text, isNull);
    expect(replacement.text, isNull);
    expect(reader.pageText, same(replacement));
    expect(find.text('Late synthetic text'), findsNothing);
    expect(calls.map((call) => call.method), ['recognize', 'cancel']);
  }, copy: true);

  testReader('a recognized page loses its original before the new session looks up a replacement', (tester) async {
    final old = await openLoaded(tester);
    recognition.complete({
      'status': 'ready',
      'language': 'japanese',
      'lines': ['Old synthetic text']
    });
    await pumpOperation(tester, old.recognize());
    final page = old.text!.page;
    expect(page.isCurrent, isTrue);
    expect(find.text('Old synthetic text'), findsOneWidget);
    old.selectLine(0, true);
    await tester.pump();
    expect(old.selected, contains(0));
    site.favoriteSessionRevision.value++;
    secondCopy.value = reader.state.images[6]!;
    binding.addPostFrameCallback((_) {
      expect(page.isCurrent, isFalse);
      expect(old.text, isNull);
      expect(old.source, isNull);
      expect(old.selected, isEmpty);
      expect(reader.pageText, isNull);
      expect(site.requests, hasLength(1));
    });
    await tester.pump();
    expect(tester.takeException(), isNull);
    secondCopy.value = null;
    await tester.pump();
    expect(panel, findsNothing);
    expect(find.text('Old synthetic text'), findsNothing);
    await expectFresh(tester);
    final replacement = await openPanel(tester);
    expect(replacement.text, isNull);
    expect(find.text('Old synthetic text'), findsNothing);
    expect(calls.single.method, 'recognize');
  }, copy: true);
}

class _Reader extends ReadPageLogic {
  _Reader(ReadPageInfo info) : super(readPageInfo: info);

  final attaches = <(SchedulerPhase, bool)>[];

  @override
  OnlineReaderImageLoad attachOnlineBody(int index, GalleryImage image) {
    final load = super.attachOnlineBody(index, image);
    attaches.add((WidgetsBinding.instance.schedulerPhase, load.isCancelled));
    return load;
  }
}

class _Site extends EHRequest {
  final requests = <({String href, bool cache, String? reload, Completer<GalleryImage> reply})>[];

  @override
  Future<T> requestImagePage<T>(String href,
      {String? reloadKey, CancelToken? cancelToken, bool useCacheIfAvailable = true, required HtmlParser<T> parser}) async {
    final reply = Completer<GalleryImage>();
    requests.add((href: href, cache: useCacheIfAvailable, reload: reloadKey, reply: reply));
    return (await reply.future) as T;
  }

  @override
  Future<T> requestDetailPage<T>(
      {required String galleryUrl, int thumbnailsPageIndex = 0, bool useCacheIfAvailable = true, CancelToken? cancelToken, required HtmlParser<T> parser}) {
    fail('The synthetic gallery already has every href');
  }

  void release() {
    for (final request in requests) {
      if (!request.reply.isCompleted) {
        request.reply.complete(GalleryImage(url: 'https://book.invalid/unused.png'));
      }
    }
  }
}
