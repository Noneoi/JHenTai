import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart' show cacheImageFolderName, keyToMd5;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/read/reader_shortcuts.dart';
import 'package:jhentai/src/pages/setting/keyboard_shortcuts/setting_keyboard_shortcuts_page.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:path/path.dart' as path;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
  const reload = ReadAction.reloadCurrentOnlinePage;

  testWidgets('the two shortcut slots capture a key and a side button and preserve the legacy back binding', (tester) async {
    final previous = keyboardShortcutSetting;
    final previousLog = log;
    final readerFocus = FocusNode();
    final editorFocus = FocusNode();
    final settings = _MemoryShortcuts()..applyBeanConfig('{"back":{"type":"mouseButton5"}}');
    keyboardShortcutSetting = settings;
    log = _QuietLog();
    addTearDown(() {
      keyboardShortcutSetting = previous;
      log = previousLog;
      readerFocus.dispose();
      editorFocus.dispose();
      Get.reset();
      tester.view.reset();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 740);
    int reloads = 0;
    int backs = 0;
    int turns = 0;
    bool allowReload = true;
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: Scaffold(
        body: ReaderShortcuts(
          focusNode: readerFocus,
          allowReload: () => allowReload,
          actions: {ReadAction.back: () => backs++, ReadAction.toPrev: () => turns++, reload: () => reloads++},
          child: Builder(
              builder: (context) => Column(children: [
                    TextButton(
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingKeyboardShortcutsPage())),
                        child: const Text('Settings')),
                    TextField(focusNode: editorFocus),
                    const Expanded(child: ColoredBox(color: Colors.white, child: SizedBox.expand())),
                  ])),
        ),
      ),
    ));
    final settingsButton = find.text('Settings');
    await tester.tap(settingsButton);
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey(reload));
    await tester.scrollUntilVisible(row, 150);
    expect(find.byTooltip('reloadCurrentOnlinePageHint'.tr), findsOneWidget);
    final plus = find.descendant(of: row, matching: find.text('+'));
    await tester.ensureVisible(plus.first);
    await tester.pumpAndSettle();
    await tester.tap(plus.first);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.pump();
    await tester.ensureVisible(plus);
    await tester.pumpAndSettle();
    await tester.tap(plus);
    await tester.pump();
    Future<void> side(Offset point, int button) async {
      final press = await tester.startGesture(point, kind: PointerDeviceKind.mouse, buttons: button);
      await press.up();
      await tester.pump();
    }

    await side(tester.getCenter(row), kForwardMouseButton);
    expect(reloads, 0);
    expect(settings.saves, 2);
    expect(settings.bindingsFor(reload), [ReadActionBinding.keyboard(LogicalKeyboardKey.keyR.keyId), const ReadActionBinding.mouseButton4()]);
    final stored = KeyboardShortcutSetting()..applyBeanConfig(settings.toConfigString());
    expect(stored.bindingsFor(reload), settings.bindingsFor(reload));
    expect(stored.bindingsFor(ReadAction.back).first, const ReadActionBinding.mouseButton5());
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await side(tester.getCenter(row), kForwardMouseButton);
    expect(reloads, 0);
    await tester.pageBack();
    await tester.pumpAndSettle();
    readerFocus.requestFocus();
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyR);
    const bodyPoint = Offset(150, 400);
    await side(bodyPoint, kForwardMouseButton);
    await side(bodyPoint, kBackMouseButton);
    expect(reloads, 2);
    expect(backs, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    expect(turns, 1);
    editorFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await side(bodyPoint, kForwardMouseButton);
    expect(reloads, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await side(bodyPoint, kBackMouseButton);
    expect(turns, 1);
    expect(backs, 1);
    readerFocus.requestFocus();
    allowReload = false;
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await side(bodyPoint, kForwardMouseButton);
    expect(reloads, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('reloading selects just the first visible original and preserves cached bytes while parsing', () async {
    final root = await Directory.systemTemp.createTemp('jhentai-reload-test-');
    final oldPath = pathService;
    pathService = PathService()..tempDir = root;
    addTearDown(() {
      pathService = oldPath;
      root.deleteSync(recursive: true);
    });
    final reader = _Reader(ReadMode.online);
    reader.onInit();
    addTearDown(reader.finish);
    const url = 'https://s.exhentai.org/fixture.png';
    final original = GalleryImage(url: url, reloadKey: 'old-node');
    final adjacent = GalleryImage(url: 'https://example.invalid/b.png');
    reader.state.images[0] = original;
    reader.state.images[1] = adjacent;
    reader.state.imageContainerSizes[0] = const Size(10, 20);
    reader.state.updateVisibleImageIndices([0, 1]);
    reader.state.readPageInfo.currentImageIndex = 1;
    final files = [url, galleryImageDisplayUrl(url), adjacent.url].map((u) => File(path.join(root.path, cacheImageFolderName, keyToMd5(u)))).toList();
    files.first.parent.createSync(recursive: true);
    for (final f in files) {
      f.writeAsBytesSync([42]);
    }

    reader.reloadCurrentOnlinePage();
    reader.reloadCurrentOnlinePage();
    expect(reader.state.imageContainerSizes[0], isNull);
    final call = await reader.next();
    expect(call.index, 0);
    expect(call.reloadKey, 'old-node');
    expect(call.fresh, isTrue);
    expect(files.map((f) => f.readAsBytesSync()), everyElement([42]));
    expect(reader.state.images[1], same(adjacent));
    call.result.complete(GalleryImage(url: url));
    await reader.executor.join(withWaiting: true);
    expect(reader.count, 1);
    expect(reader.state.images[0]?.url, url);
  });

  test('leaving, returning, refreshing and closing invalidate queued and late URL resolutions', () async {
    final reader = _Reader(ReadMode.online);
    reader.onInit();
    addTearDown(reader.finish);
    reader.state.updateVisibleImageIndices([0]);
    reader.beginToParseImageUrl(0, false);
    final first = await reader.next();
    reader.state.updateVisibleImageIndices([1]);
    expect(first.token.isCancelled, isTrue);
    reader.beginToParseImageUrl(0, false); // A kept-alive neighbor rebuilds.
    first.result.complete(GalleryImage(url: 'https://example.invalid/late'));
    await reader.executor.join(withWaiting: true);
    expect(reader.count, 1);
    expect(reader.state.images[0], isNull);

    reader.state.updateVisibleImageIndices([0]);
    reader.beginToParseImageUrl(0, false);
    final second = await reader.next();
    reader.reloadCurrentOnlinePage();
    final manual = await reader.next();
    expect(second.token.isCancelled, isTrue);
    second.result.completeError(DioException(requestOptions: RequestOptions(path: 'late')));
    manual.result.complete(GalleryImage(url: 'https://example.invalid/fresh'));
    await reader.executor.join(withWaiting: true);
    expect(reader.state.images[0]?.url, 'https://example.invalid/fresh');
    expect(reader.state.parseImageUrlStates[0], LoadingState.success);

    reader.state.updateVisibleImageIndices([2]);
    reader.beginToParseImageUrl(2, false);
    final last = await reader.next();
    reader.closeOnlineReader();
    expect(last.token.isCancelled, isTrue);
    last.result.complete(GalleryImage(url: 'https://example.invalid/closed'));
    await reader.executor.join(withWaiting: true);
    expect(reader.state.images[2], isNull);
  });

  test('reload joins pending thumbnail discovery and ignores its late response when the route closes', () async {
    final previousRequest = ehRequest;
    final previousLog = log;
    final source = _GalleryPages();
    ehRequest = source;
    log = _QuietLog();
    addTearDown(() {
      ehRequest = previousRequest;
      log = previousLog;
    });
    final reader = _Reader(ReadMode.online)..onInit();
    addTearDown(reader.finish);
    reader.state.thumbnails[0] = null;
    reader.state.updateVisibleImageIndices([0]);
    reader.reloadCurrentOnlinePage();
    final token = await source.started.future.timeout(const Duration(seconds: 3));
    reader.reloadCurrentOnlinePage();
    reader.closeOnlineReader();
    expect(token.isCancelled, isTrue);
    source.response.complete(DetailPageInfo(
      imageNoFrom: 0,
      imageNoTo: 0,
      imageCount: 1,
      currentPageNo: 1,
      pageCount: 1,
      thumbnails: [GalleryThumbnail(href: 'https://example.invalid/old', thumbUrl: '', isLarge: false)],
    ));
    await reader.executor.join(withWaiting: true);
    expect(reader.count, 0);
    expect(reader.state.thumbnails[0], isNull);
  });

  test('a visible page can finish shared thumbnail discovery after the first caller leaves', () async {
    final previousRequest = ehRequest;
    final previousLog = log;
    log = _QuietLog();
    addTearDown(() {
      ehRequest = previousRequest;
      log = previousLog;
    });
    final first = _GalleryPages();
    ehRequest = first;
    final reader = _Reader(ReadMode.online)..onInit();
    reader.executor.rate = null;
    addTearDown(reader.finish);
    reader.state.thumbnails.fillRange(0, 3, null);
    reader.state.updateVisibleImageIndices([0, 1]);
    reader.beginToParseImageHref(0);
    final old = await first.started.future.timeout(const Duration(seconds: 3));
    reader.beginToParseImageHref(1);
    await Future<void>.delayed(Duration.zero);

    final next = _GalleryPages();
    ehRequest = next;
    reader.state.updateVisibleImageIndices([1]);
    expect(old.isCancelled, isTrue);
    final active = await next.started.future.timeout(const Duration(seconds: 3));
    final page = GalleryThumbnail(href: 'https://e-hentai.org/s/abcdef0123/7-2', thumbUrl: '', isLarge: true);
    next.response.complete(DetailPageInfo(imageNoFrom: 0, imageNoTo: 2, imageCount: 3, currentPageNo: 1, pageCount: 1, thumbnails: [page]));
    first.response.completeError(DioException(requestOptions: RequestOptions(path: 'old group')));
    await reader.executor.join(withWaiting: true);
    expect(active.isCancelled, isFalse);
    expect(reader.state.thumbnails, [null, same(page), null]);
  });

  test('hidden apps suspend the viewport while a visible inactive window can keep reading', () async {
    final oldRequest = ehRequest;
    final oldLog = log;
    final source = _GalleryPages();
    ehRequest = source;
    log = _QuietLog();
    addTearDown(() {
      ehRequest = oldRequest;
      log = oldLog;
    });
    final reader = _Reader(ReadMode.online)..onInit();
    binding.addObserver(reader);
    addTearDown(() async {
      binding.removeObserver(reader);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await reader.finish();
    });
    reader.state.updateVisibleImageIndices([0, 1]);
    reader.beginToParseImageUrl(0, false);
    final pending = await reader.next();
    // The last page's thumbnail lookup was prefetched without entering the viewport.
    reader.state.thumbnails[2] = null;
    reader.beginToParseImageHref(2);
    final prefetch = await source.started.future.timeout(const Duration(seconds: 3));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(reader.isOnlinePageVisible(0), isTrue);
    expect(pending.token.isCancelled, isFalse);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(reader.isOnlinePageVisible(0), isFalse);
    expect(pending.token.isCancelled, isTrue);
    expect(prefetch.isCancelled, isTrue);
    expect(reader.state.parseImageHrefsStates[2], LoadingState.idle);
    source.response.completeError(DioException(requestOptions: RequestOptions(path: 'late thumbnail lookup')));
    reader.state.updateVisibleImageIndices([1, 2]);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(reader.isOnlinePageVisible(0), isFalse);
    expect(reader.isOnlinePageVisible(2), isTrue);
    reader.setOnlineRouteCurrent(false);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(reader.isOnlinePageVisible(2), isFalse);
    pending.result.complete(GalleryImage(url: 'https://example.invalid/late'));
    await reader.executor.join(withWaiting: true);
    expect(reader.state.images[0], isNull);
    expect(reader.state.parseImageHrefsStates[2], LoadingState.idle);
  });

  test('offline readers ignore the reload action, including the menu entry point', () async {
    for (final mode in [ReadMode.downloaded, ReadMode.local, ReadMode.archive]) {
      final reader = _Reader(mode);
      reader.state.updateVisibleImageIndices([0]);
      reader.reloadCurrentOnlinePage();
      reader.reloadImage(0);
      expect(reader.count, 0);
      expect(reader.state.parseImageUrlStates[0], LoadingState.idle);
      await reader.finish();
    }
  });
}

class _MemoryShortcuts extends KeyboardShortcutSetting {
  int saves = 0;
  @override
  Future<int> saveBeanConfig() async => ++saves;
}

class _QuietLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}
  @override
  void trace(Object msg, [bool withStack = false]) {}
}

class _GalleryPages extends EHRequest {
  final started = Completer<CancelToken>();
  final response = Completer<DetailPageInfo>();

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    started.complete(cancelToken!);
    return await response.future as T;
  }
}

class _Parse {
  _Parse(this.index, this.fresh, this.reloadKey, this.token);
  final int index;
  final bool fresh;
  final String? reloadKey;
  final CancelToken token;
  final result = Completer<GalleryImage>();
}

class _Reader extends ReadPageLogic {
  _Reader(ReadMode mode)
      : super(
            readPageInfo: ReadPageInfo(
          mode: mode,
          gid: 7,
          galleryTitle: 'Synthetic gallery',
          galleryUrl: 'https://example.invalid/gallery',
          initialIndex: 0,
          pageCount: 3,
          readProgressRecordStorageKey: '7',
          useSuperResolution: false,
          images: List.generate(3, (i) => GalleryImage(url: 'fixture/$i', path: '$i.png')),
        )) {
    for (int i = 0; i < 3; i++) {
      state.thumbnails[i] = GalleryThumbnail(href: 'https://example.invalid/s/$i', thumbUrl: '', isLarge: true);
    }
  }

  final _calls = StreamController<_Parse>();
  late final _iterator = StreamIterator(_calls.stream);
  int count = 0;

  @override
  void onReady() {}

  @override
  Future<GalleryImage> requestImage(int index, bool reParse, String? reloadKey, {CancelToken? cancelToken}) {
    final call = _Parse(index, reParse, reloadKey, cancelToken!);
    count++;
    _calls.add(call);
    return call.result.future;
  }

  Future<_Parse> next() async {
    await _iterator.moveNext().timeout(const Duration(seconds: 3));
    return _iterator.current;
  }

  Future<void> finish() async {
    closeOnlineReader();
    await executor.close();
    await _iterator.cancel();
    unawaited(_calls.close());
    state.dispose();
  }
}
