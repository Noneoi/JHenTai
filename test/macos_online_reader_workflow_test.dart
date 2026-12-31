import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart' show CancelToken;
import 'package:extended_image/extended_image.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/enum/loading_state.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/layout/base/list_layout_logic_mixin.dart';
import 'package:jhentai/src/pages/read/layout/base/online_reader_body.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/macos_reader_page_files.dart';
import 'package:jhentai/src/service/macos_reader_super_resolution.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart' show HtmlParser;
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:path/path.dart' as p;

import 'fixtures/favorite_pages.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';
import 'fixtures/reader_file_channel.dart';
import 'fixtures/reader_image_server.dart';
import 'fixtures/reader_workflow.dart';

// Synthetic, single-pixel gray and blue PNGs shared with the transport regression.
final _gray = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGOY/B8AAigBk9fAOzkAAAAASUVORK5CYII=');
final _blue = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQ8r34HwAENQJI6uOmaAAAAABJRU5ErkJggg==');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(42, 6);
  late ReaderImageServer server;
  late HttpClient client;
  late _ImagePages site;
  setUp(fixture.install);
  setUp(() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    server = await ReaderImageServer.start();
    client = ReaderSocketAccess().createHttpClient(null)..findProxy = (_) => 'DIRECT';
    final oldSite = ehRequest;
    final oldKeys = keyboardShortcutSetting;
    site = _ImagePages();
    ehRequest = site;
    keyboardShortcutSetting = KeyboardShortcutSetting()
      ..applyBeanConfig(jsonEncode({
        ReadAction.reloadCurrentOnlinePage.name: [
          ReadActionBinding.keyboard(LogicalKeyboardKey.keyR.keyId).toJson(),
          const ReadActionBinding.mouseButton4().toJson(),
        ]
      }));
    readSetting.showThumbnails.value = false;
    addTearDown(() async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      ehRequest = oldSite;
      keyboardShortcutSetting = oldKeys;
      clearMemoryImageCache();
      await server.close();
    });
  });

  void testReader(String name, WidgetTesterCallback run) {
    testWidgets(name, (tester) async {
      final previous = debugNetworkImageHttpClientProvider;
      debugNetworkImageHttpClientProvider = () => client;
      try {
        await run(tester);
      } finally {
        client.close(force: true);
        debugNetworkImageHttpClientProvider = previous;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await fixture.close(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  Future<void> mount(WidgetTester tester, void Function(ReadPageLogic) seed) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 650);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: const Scaffold(),
      getPages: [
        GetPage(
            name: '/read',
            page: () => const ReadPage(),
            binding: BindingsBuilder(() {
              final reader = ReadPageLogic(readPageInfo: Get.arguments as ReadPageInfo);
              if (reader.state.readPageInfo.mode == ReadMode.online) {
                for (final (index, image) in fixture.images.indexed) {
                  reader.state.thumbnails[index] = GalleryThumbnail(href: server.url('/page/$index'), isLarge: true, thumbUrl: '');
                  reader.state.images[index] = GalleryImage(url: image.url);
                }
                seed(reader);
              }
              Get.put<ReadPageLogic>(reader);
            })),
      ],
    ));
  }

  Future<ReadPageLogic> open(WidgetTester tester, int initial, [ReadMode mode = ReadMode.online]) async {
    final download = mode == ReadMode.downloaded ? galleryDownloadService.galleryDownloadInfos[fixture.gid] : null;
    if (download != null) {
      await pumpOperation(tester, download.ensureImagesLoaded());
    }
    Get.toNamed<void>('/read',
        arguments: ReadPageInfo(
          mode: mode,
          gid: fixture.gid,
          token: '0123456789',
          galleryTitle: 'Field notebook',
          initialIndex: initial,
          galleryUrl: server.url('/gallery'),
          pageCount: fixture.pageCount,
          images: fixture.images,
          downloadGallery: download,
          readProgressRecordStorageKey: 'notebook',
          useSuperResolution: false,
        ));
    await tester.pump();
    final reader = Get.find<ReadPageLogic>();
    await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(initial));
    return reader;
  }

  Future<void> close(WidgetTester tester) async {
    Get.back<void>();
    await pumpUntil(tester, () => !Get.isRegistered<ReadPageLogic>());
  }

  Future<void> sideButton(WidgetTester tester) async {
    final button = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: kForwardMouseButton);
    await button.down(tester.getCenter(find.byType(ReadPage)));
    await button.up();
    await button.removePointer();
  }

  File cacheFile(String url) => File(p.join(pathService.tempDir.path, cacheImageFolderName, keyToMd5(url)));

  Future<ReaderImageRequest> getRequest(WidgetTester tester, String target, int count) async {
    final matches = server.requests.where((request) => request.target == target);
    await pumpUntil(tester, () => matches.length >= count);
    return matches.elementAt(count - 1);
  }

  Finder body(int index) => find.byWidgetPredicate((widget) => widget is OnlineReaderBody && widget.index == index, skipOffstage: false);

  Future<List<int>> pixels(WidgetTester tester, int index) async {
    final image = find.descendant(of: body(index), matching: find.byType(ExtendedRawImage, skipOffstage: false), skipOffstage: false);
    await pumpUntil(tester, () => image.evaluate().isNotEmpty);
    final painted = tester.widget<ExtendedRawImage>(image).image!;
    final data = await tester.runAsync(() => painted.toByteData(format: ui.ImageByteFormat.rawRgba));
    return data!.buffer.asUint8List();
  }

  Future<void> startBody(WidgetTester tester, ReaderImageRequest request, int index) async {
    request.headers(_gray.length);
    await pumpOperation(tester, request.write(_gray.sublist(0, 8)));
    final progress = find.descendant(of: body(index), matching: find.byType(CircularProgressIndicator, skipOffstage: false), skipOffstage: false);
    await pumpUntil(tester, () => tester.widgetList<CircularProgressIndicator>(progress).any((indicator) => indicator.value == 8 / _gray.length));
  }

  if (MacosReaderSuperResolution.isSupported) {
    testReader('automatic page upscaling yields to offline work and keeps the decoded revision on retry', (tester) async {
      readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
      readSetting.preloadPageCount.value = 1;
      final native = _ReaderUpscaler()..install();
      final enhanced = File(p.join(pathService.tempDir.path, 'result.png'));
      await tester.runAsync(() => _writePage(enhanced, 2, 2));
      final url = server.url('/cover.png');
      final cache = cacheFile(url)..writeAsBytesSync(_blue);
      await mount(tester, (reader) => reader.state.images[0] = GalleryImage(url: url));
      final reader = await open(tester, 0);
      await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null && reader.state.imageContainerSizes[1] != null);
      reader.toggleMenu();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Automatic page upscaling'));
      await pumpUntil(tester, () => native.requests.isNotEmpty);
      final first = native.requests.single;
      final release = Completer<void>();
      final offline = superResolutionService.executor.scheduleTask<void>(0, () => release.future);
      try {
        await pumpUntil(tester, () => native.cancelled.contains(first.id));
        first.ready(enhanced);
        await tester.pumpAndSettle();
        expect(native.requests.length, 1);
        expect(await pixels(tester, 0), [42, 77, 209, 255]);
        final replacement = File(p.join(pathService.tempDir.path, 'replacement.png'))..writeAsBytesSync(_gray);
        replacement.renameSync(cache.path);
      } finally {
        release.complete();
        await pumpOperation(tester, offline);
      }
      await pumpUntil(tester, () => native.requests.length == 2);
      final retry = native.requests.last;
      expect(retry.args, containsPair('path', cache.path));
      expect(retry.args, containsPair('revision', base64Encode(_blue)));
      retry.ready(enhanced);
      await pumpUntil(tester, () => native.requests.length == 3);
      expect(native.requests.last.args, containsPair('foreground', false));
      final wrong = find.descendant(of: body(0), matching: find.byWidgetPredicate((w) => w is RawImage && w.image?.width == 2));
      expect(wrong, findsNothing);
      expect(await pixels(tester, 0), [42, 77, 209, 255]);
      expect(cache.readAsBytesSync(), _gray);
      expect(server.targets, isEmpty);
      expect(site.calls, isEmpty);
    });

    testReader('automatic page upscaling uses the loaded body and promotes its cached neighbor, discarding a late reload result', (tester) async {
      final native = _ReaderUpscaler()..install();
      final enhanced = File(p.join(pathService.tempDir.path, 'enhanced.png'));
      await tester.runAsync(() => _writePage(enhanced, 2, 2));
      readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
      readSetting.preloadPageCount.value = 1;
      const live = '/body.png';
      const neighbor = '/neighbor.png';
      final neighborFile = cacheFile(server.url(neighbor))..writeAsBytesSync(_gray);
      await mount(tester, (reader) {
        reader.state.images[0] = GalleryImage(url: server.url(live), width: 2400);
        reader.state.images[1] = GalleryImage(url: server.url(neighbor), reloadKey: 'neighbor-node');
      });
      final reader = await open(tester, 0);
      final bodyRequest = await getRequest(tester, live, 1);
      await pumpOperation(tester, bodyRequest.complete(_blue));
      expect(await pixels(tester, 0), [42, 77, 209, 255]);
      await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null && reader.state.imageContainerSizes[1] != null);
      expect(native.requests, isEmpty);
      reader.toggleMenu();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Automatic page upscaling'));
      await pumpUntil(tester, () => native.requests.isNotEmpty);
      final first = native.requests.first;
      expect(first.args, containsPair('path', cacheFile(server.url(live)).path));
      expect(first.args, containsPair('widthLimit', 720));
      expect(first.args, containsPair('foreground', true));
      expect(await pixels(tester, 0), [42, 77, 209, 255]);
      final originalRect = tester.getRect(find.descendant(of: body(0), matching: find.byType(ExtendedRawImage)));
      first.ready(enhanced);
      final derived = find.descendant(of: body(0), matching: find.byWidgetPredicate((w) => w is RawImage && w.image?.width == 2));
      await pumpUntil(tester, () => derived.evaluate().isNotEmpty && native.requests.length == 2);
      expect(tester.getRect(derived), originalRect);
      readSetting.readerImageBrightness.value = 50;
      await tester.pump();
      expect(tester.widget<RawImage>(derived).color, Colors.black.withValues(alpha: 0.5));
      expect(tester.widget<RawImage>(derived).colorBlendMode, BlendMode.srcATop);
      expect(tester.getRect(derived), originalRect);
      final prefetched = native.requests[1];
      expect(prefetched.args, containsPair('foreground', false));
      expect(prefetched.args, containsPair('path', neighborFile.path));
      expect(cacheFile(server.url(live)).readAsBytesSync(), _blue);
      expect(server.targets, [live]);
      expect(site.calls, isEmpty);

      reader.jump2ImageIndex(1);
      await pumpUntil(tester, () => native.promoted.contains(prefetched.id));
      site.url = server.url(neighbor);
      reader.reloadImage(1);
      final refresh = await getRequest(tester, neighbor, 1);
      await pumpOperation(tester, refresh.complete(_blue));
      await pumpUntil(tester, () => native.requests.where((r) => r.args['path'] == neighborFile.path).length == 2);
      expect(native.cancelled, contains(prefetched.id));
      prefetched.ready(enhanced);
      final replacement = native.requests.lastWhere((r) => r.args['path'] == neighborFile.path);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await pumpUntil(tester, () => native.cancelled.contains(replacement.id));
      replacement.ready(enhanced);
      readSetting.autoUpscaleReaderPages.value = false;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(await pixels(tester, 1), [42, 77, 209, 255]);
      expect(neighborFile.readAsBytesSync(), _blue);
      expect(server.targets, [live, neighbor]);
      expect(site.calls, [(1, 'neighbor-node', false)]);
      expect(tester.takeException(), isNull);
    });

    testReader('automatic page upscaling honors the stored pixel limit and leaves ineligible or failed downloads at their fitted size', (tester) async {
      final native = _ReaderUpscaler()..install();
      final page = File(p.join(pathService.tempDir.path, '0.png'));
      final longPage = File(p.join(pathService.tempDir.path, '1.png'));
      await tester.runAsync(() async {
        await _writePage(page, 720, 720);
        await _writePage(longPage, 72, 360);
      });
      for (int index = 2; index < fixture.pageCount; index++) {
        longPage.copySync(p.join(pathService.tempDir.path, '$index.png'));
      }
      final original = page.readAsBytesSync();
      readSetting.readDirection.value = ReadDirection.right2leftDoubleColumn;
      readSetting.preloadPageCountLocal.value = 0;
      readSetting.autoUpscaleReaderPages.value = true;
      await mount(tester, (_) {});
      final reader = await open(tester, 0, ReadMode.downloaded);
      await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null && reader.state.imageContainerSizes[1] != null);
      expect(reader.state.visibleImageIndices.value, [0, 1]);
      final size = reader.state.imageContainerSizes[0];
      expect(native.requests, isEmpty);
      await pumpOperation(tester, readSetting.saveReaderUpscaleWidthLimit(1080));
      await pumpUntil(tester, () => native.requests.isNotEmpty);
      final call = native.requests.single;
      expect(call.args, containsPair('path', page.path));
      expect(call.args, containsPair('widthLimit', 1080));
      call.reply.complete({'status': 'modelUnavailable'});
      await tester.pump();
      final restored = ReadSetting()..applyBeanConfig(readSetting.toConfigString());
      expect(restored.autoUpscaleReaderPages.value, isTrue);
      expect(restored.readerUpscaleWidthLimit.value, 1080);
      expect(reader.state.imageContainerSizes[0], size);
      expect(reader.state.visibleImageIndices.value, [0, 1]);
      final displayed = find.byWidgetPredicate((w) => w is ExtendedRawImage && w.image?.width == 720);
      expect(displayed, findsOneWidget);
      expect(page.readAsBytesSync(), original);
      expect(server.targets, isEmpty);
    });
  }

  for (final resized in [false, true]) {
    testReader('keyboard and side button reload only the leading original sharing a ${resized ? 'resized' : 'native'} RTL image', (tester) async {
      readSetting.enableMaxImageKilobyte.value = resized;
      const target = '/shared.png';
      final url = server.url(target);
      site.url = url;
      await mount(tester, (reader) {
        for (final index in [4, 5]) {
          reader.state.images[index] = GalleryImage(url: url, reloadKey: 'node-$index');
        }
      });
      final reader = await open(tester, 5);
      expect(reader.state.visibleImageIndices.value, [4, 5]);
      final neighbor = reader.state.images[5];
      final original = await getRequest(tester, target, 1);
      await startBody(tester, original, 5);
      expect(server.targets, [target]);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      final refresh = await getRequest(tester, target, 2);
      expect(site.calls, [(4, 'node-4', false)]);
      await pumpOperation(tester, refresh.complete(_blue));
      expect(await pixels(tester, 4), [42, 77, 209, 255]);
      expect(reader.state.imageContainerSizes[5], isNull);
      expect(cacheFile(url).readAsBytesSync(), _blue);

      await pumpOperation(tester, original.write(_gray.sublist(8)));
      expect(await pixels(tester, 5), [147, 147, 147, 255]);
      expect(await pixels(tester, 4), [42, 77, 209, 255]);
      expect(cacheFile(url).readAsBytesSync(), _blue);
      final leading = find.descendant(of: body(4), matching: find.byType(ExtendedImage));
      final key = await tester.widget<ExtendedImage>(leading).image.obtainKey(ImageConfiguration.empty);
      final hot = PaintingBinding.instance.imageCache.putIfAbsent(key, () => throw StateError('Expected the refreshed memory entry'));
      expect(hot, same((tester.state(leading) as ExtendedImageState).imageStreamKey));
      await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 5);

      const nextNode = '/replacement.png';
      site.url = server.url(nextNode);
      cacheFile(site.url).writeAsBytesSync(_gray);
      await sideButton(tester);
      final again = await getRequest(tester, nextNode, 1);
      expect(site.calls, [(4, 'node-4', false), (4, 'next-node', false)]);
      await pumpOperation(tester, again.complete(_blue));
      expect(await pixels(tester, 4), [42, 77, 209, 255]);
      expect(await pixels(tester, 5), [147, 147, 147, 255]);
      expect(reader.state.images[5], same(neighbor));
      expect(cacheFile(site.url).readAsBytesSync(), _blue);

      await tester.tapAt(tester.getCenter(find.byType(ReadPage)), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 350));
      expect(reader.state.isMenuOpen, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await sideButton(tester);
      await close(tester);
      if (!resized) {
        final file = File(p.join(pathService.tempDir.path, '4.png'));
        final originalBytes = file.readAsBytesSync();
        for (final mode in [ReadMode.local, ReadMode.archive, ReadMode.downloaded]) {
          final offline = await open(tester, 5, mode);
          await pumpUntil(tester, () => offline.state.imageContainerSizes[5] != null);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
          await sideButton(tester);
          await close(tester);
        }
        expect(file.readAsBytesSync(), originalBytes);
      }
      expect(site.calls, hasLength(2));
      expect(server.targets, [target, target, nextNode]);
      expect(tester.takeException(), isNull);
    });
  }

  for (final direction in [
    ReadDirection.top2bottomList,
    ReadDirection.left2rightList,
    ReadDirection.right2leftList,
    ReadDirection.right2leftDoubleColumn,
  ]) {
    testReader('$direction preload zero keeps cold bodies inside the painted window and can be enabled in place', (tester) async {
      readSetting.readDirection.value = direction;
      readSetting.preloadDistance.value = 0;
      readSetting.preloadPageCount.value = 0;
      readSetting.enablePageTurnAnime.value = false;
      await mount(tester, (reader) {
        for (var i = 0; i < fixture.pageCount; i++) {
          reader.state.images[i] = GalleryImage(url: server.url('/body-$i.png'));
        }
      });
      final reader = await open(tester, 2);
      final visible = reader.state.visibleImageIndices.value;
      expect(visible, contains(2));
      expect(tester.widgetList<OnlineReaderBody>(find.byType(OnlineReaderBody, skipOffstage: false)).length, greaterThan(visible.length));
      await pumpUntil(tester, () => server.targets.length >= visible.length);
      await tester.pump(const Duration(milliseconds: 300));
      expect(server.targets, unorderedEquals(visible.map((i) => '/body-$i.png')));
      readSetting.preloadPageCount.value = 1;
      readSetting.preloadDistance.value = 1;
      await pumpUntil(tester, () => server.targets.length > visible.length);
      expect(server.targets.toSet(), hasLength(server.targets.length));
      if (reader.isInDoubleColumnReadDirection) {
        expect(server.targets, everyElement(isIn(['/body-1.png', '/body-2.png', '/body-3.png', '/body-4.png'])));
      }
      expect(site.calls, isEmpty);
      await close(tester);
    });
  }

  for (final (direction, preload, back) in [
    (ReadDirection.top2bottomList, 1, false),
    (ReadDirection.top2bottomList, 1, true),
    (ReadDirection.left2rightList, 1, false),
    (ReadDirection.right2leftList, 1, false),
    (ReadDirection.right2leftList, 1, true),
    (ReadDirection.top2bottomList, 0, false),
    (ReadDirection.left2rightList, 0, true),
  ]) {
    testReader('$direction resolves an arriving URL before continuous scrolling stops with preload $preload, back=$back', (tester) async {
      readSetting.readDirection.value = direction;
      readSetting.preloadDistance.value = preload;
      readSetting.imageSpace.value = 0;
      // Six half-screen cells. The incoming URL belongs either to the
      // first newly visible page or to its nearest permitted neighbor.
      int page(int offset) => back ? fixture.pageCount - 1 - offset : offset;
      final count = preload == 0 ? 2 : 4;
      final target = page(count);
      site.url = server.url('/body-$target.png');
      await mount(tester, (reader) {
        for (var i = 0; i < fixture.pageCount; i++) {
          reader.state.images[i] = i == target ? null : GalleryImage(url: server.url('/body-$i.png'));
        }
      });
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1800, 1360);
      await tester.pump();
      final reader = await open(tester, back ? 4 : 0);
      await pumpUntil(tester, () => server.targets.length >= count);
      expect(site.calls, isEmpty);
      expect(server.targets, unorderedEquals([for (var i = 0; i < count; i++) '/body-${page(i)}.png']));

      final controller = (reader.layoutLogic as ListLayoutLogicMixin).scrollOffsetController;
      final position = controller.position;
      final delta = position.viewportDimension * (back ? -1.6 : 1.6);
      final destination = position.pixels + delta;
      final move = controller.animateScroll(offset: delta, duration: const Duration(milliseconds: 400));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(reader.state.visibleImageIndices.value, back ? [2, 3, 4] : [1, 2, 3]);
      await pumpUntil(tester, () => server.targets.contains('/body-$target.png') || !position.isScrollingNotifier.value);
      expect(site.calls.map((call) => call.$1), [target]);
      expect(position.isScrollingNotifier.value, isTrue);
      expect(server.targets, isNot(contains('/body-${page(5)}.png')));
      if (preload == 0) {
        expect(server.targets, isNot(contains('/body-${page(4)}.png')));
      }
      await pumpOperation(tester, (await getRequest(tester, '/body-$target.png', 1)).complete(_blue));
      await pumpUntil(tester, () => reader.state.imageContainerSizes[target] != null);
      expect(position.isScrollingNotifier.value, isTrue);
      final size = reader.state.imageContainerSizes[target]!;
      expect(size.width, size.height);
      expect(size.height, greaterThan(position.viewportDimension / 2));
      await tester.pump(const Duration(milliseconds: 400));
      await move;
      expect(position.pixels, closeTo(destination, 0.01));
      expect(server.targets.where((path) => path == '/body-$target.png'), hasLength(1));
      await close(tester);
    });
  }

  testReader('a failed unseen body waits for visibility and reopens its URL without a metadata refresh', (tester) async {
    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
    readSetting.preloadPageCount.value = 1;
    readSetting.enablePageTurnAnime.value = false;
    await mount(tester, (reader) => reader.state.images[1] = GalleryImage(url: server.url('/neighbor.png')));
    final reader = await open(tester, 0);
    final request = await getRequest(tester, '/neighbor.png', 1);
    request.headers(0, status: '503 Unavailable');
    await pumpUntil(tester, () {
      final original = find.descendant(of: body(1), matching: find.byType(EHImage, skipOffstage: false), skipOffstage: false);
      return tester.widgetList<EHImage>(original).any((image) => image.onlineReaderLoad?.isCancelled == true);
    });
    reader.update(['${reader.onlineImageId}::1']);
    await tester.pump();
    expect(server.targets, ['/neighbor.png']);
    reader.jump2ImageIndex(1);
    await pumpOperation(tester, (await getRequest(tester, '/neighbor.png', 2)).complete(_blue));
    expect(await pixels(tester, 1), [42, 77, 209, 255]);
    expect(site.calls, isEmpty);
    expect(server.targets, ['/neighbor.png', '/neighbor.png']);
  });

  testReader('repeated access changes stop at a retry button and a simultaneous refusal stops all cold reads', (tester) async {
    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
    readSetting.preloadPageCount.value = 0;
    readSetting.enablePageTurnAnime.value = false;
    final previous = isolateService;
    isolateService = _InlineParser();
    // Initialize the image client before installing the metadata-only transport.
    HttpOverrides.runWithHttpOverrides(() => ExtendedNetworkImageProvider.httpClient, ReaderSocketAccess());
    final metadata = (await tester.runAsync(() => FavoriteBrowseSite.start(allowEx: true)))!;
    final attempts = [0, 0];
    metadata.imagePage = (request) {
      final index = request.uri.path.endsWith('-1') ? 0 : 1;
      final count = ++attempts[index];
      if (index == 1 || count <= 2) {
        request.response.headers.add(HttpHeaders.setCookieHeader, 'igneous=test-$index-$count');
      }
      if (index == 1) {
        return 'This IP address has been temporarily banned. Your ban expires in 60 minutes.';
      }
      return imagePageHtml(imageLink(1, isEH: false)).replaceFirst('https://example.invalid/image-1.png', server.url('/stable.png'));
    };
    try {
      await mount(tester, (reader) {
        reader.state.readPageInfo.galleryUrl = 'https://exhentai.org/g/42/$galleryToken/';
        for (var index = 0; index < 2; index++) {
          reader.state.thumbnails[index] = GalleryThumbnail(href: imageLink(index + 1, isEH: false).url, thumbUrl: '', isLarge: true);
          reader.state.images[index] = null;
        }
      });
      final reader = await open(tester, 0);
      await pumpUntil(tester, () => reader.state.parseImageUrlStates[0] == LoadingState.error);
      reader.update(['${reader.onlineImageId}::0']);
      await tester.pump(const Duration(milliseconds: 300));
      expect(attempts, [2, 0]);
      expect(server.targets, isEmpty);
      await tester.tap(find.text('parseURLFailed'.tr).hitTestable());
      await pumpOperation(tester, (await getRequest(tester, '/stable.png', 1)).complete(_blue));
      expect(await pixels(tester, 0), [42, 77, 209, 255]);
      reader.jump2ImageIndex(1);
      await pumpUntil(tester, () => reader.state.parseImageUrlStates[1] == LoadingState.error);
      expect(reader.readerLimits.until, isNotNull);
      expect(attempts, [3, 1]);
      expect(server.targets, ['/stable.png']);
      await close(tester);
    } finally {
      await tester.runAsync(metadata.close);
      isolateService = previous;
    }
  });

  testReader('a visible page recovers once if its account changes during a body transfer', (tester) async {
    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
    readSetting.preloadPageCount.value = 0;
    site.url = server.url('/before.png');
    await mount(tester, (reader) => reader.state.images[0] = null);
    final reader = await open(tester, 0);
    final old = await getRequest(tester, '/before.png', 1);
    await startBody(tester, old, 0);
    site.url = server.url('/after.png');
    site.ranklistAccountRevision.value++;
    await pumpOperation(tester, old.write(_gray.sublist(8)));
    final replacement = await getRequest(tester, '/after.png', 1);
    await pumpOperation(tester, replacement.complete(_blue));
    expect(await pixels(tester, 0), [42, 77, 209, 255]);
    expect(reader.state.visibleImageIndices.value, [0]);
    expect(site.calls, [(0, null, true), (0, null, false)]);
    expect(server.targets, ['/before.png', '/after.png']);
    expect(cacheFile(server.url('/before.png')).existsSync(), isFalse);
  });

  testReader('a limited body stops later reader GETs while cached originals can still paint', (tester) async {
    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
    readSetting.preloadPageCount.value = 0;
    readSetting.enablePageTurnAnime.value = false;
    await mount(tester, (reader) {
      reader.state.images[0] = GalleryImage(url: server.url('/limited.png'));
      reader.state.images[1] = GalleryImage(url: server.url('/blocked.png'));
      reader.state.images[2] = null;
    });
    final reader = await open(tester, 0);
    final request = await getRequest(tester, '/limited.png', 1);
    request.headers(0, status: '429 Too Many Requests', extra: 'Retry-After: 60\r\n');
    await pumpUntil(tester, () => reader.readerLimits.until != null);
    reader.reloadCurrentOnlinePage();
    reader.jump2ImageIndex(1);
    await pumpUntil(tester, () => reader.isOnlinePageVisible(1));
    reader.jump2ImageIndex(2);
    await pumpUntil(tester, () => reader.isOnlinePageVisible(2) && reader.executor.scheduledCount == 0);
    reader.jump2ImageIndex(3);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[3] != null);
    expect(site.calls, isEmpty);
    expect(server.targets, ['/limited.png']);
    expect(cacheFile(server.url('/limited.png')).existsSync(), isFalse);
  });

  testReader('jumping away closes the visible transfer, a hot return paints, and closing releases the final body', (tester) async {
    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
    readSetting.preloadPageCount.value = 0;
    String target(int index) => '/jump-$index.png';
    await mount(tester, (reader) {
      for (final index in [0, 3, 5]) {
        reader.state.images[index] = GalleryImage(url: server.url(target(index)));
      }
    });
    final reader = await open(tester, 0);
    final first = await getRequest(tester, target(0), 1);
    await startBody(tester, first, 0);
    Future<void> jump(int index) async {
      reader.jump2ImageIndex(index);
      await pumpUntil(tester, () => listEquals(reader.state.visibleImageIndices.value, [index]));
    }

    await jump(3);
    await pumpOperation(tester, first.peerClosed);
    final middle = await getRequest(tester, target(3), 1);
    await pumpOperation(tester, middle.complete(_gray));
    expect(await pixels(tester, 3), [147, 147, 147, 255]);
    await jump(0);
    final second = await getRequest(tester, target(0), 2);
    await pumpOperation(tester, second.complete(_blue));
    expect(await pixels(tester, 0), [42, 77, 209, 255]);
    await jump(3);
    expect(await pixels(tester, 3), [147, 147, 147, 255]);
    await jump(0);
    expect(await pixels(tester, 0), [42, 77, 209, 255]);
    await jump(5);
    final last = await getRequest(tester, target(5), 1);
    await startBody(tester, last, 5);
    await close(tester);
    await pumpOperation(tester, last.peerClosed);
    expect(cacheFile(server.url(target(5))).existsSync(), isFalse);
    expect(server.targets, [target(0), target(3), target(0), target(5)]);
    expect(site.calls, isEmpty);
  });

  for (final state in ['visible', 'hidden', 'closed']) {
    testReader('a redirect whose headers arrive while the reader is $state', (tester) async {
      readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
      readSetting.preloadPageCount.value = 0;
      const source = '/original.png';
      const destination = '/redirected.png';
      final url = server.url(source);
      await mount(tester, (reader) => reader.state.images[0] = GalleryImage(url: url));
      final reader = await open(tester, 0);
      final initial = await getRequest(tester, source, 1);
      expect(reader.isOnlinePageVisible(0), isTrue);

      if (state == 'closed') {
        await close(tester);
        expect(Get.isRegistered<ReadPageLogic>(), isFalse);
      } else if (state == 'hidden') {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        expect(reader.isOnlinePageVisible(0), isFalse);
      }
      try {
        initial.headers(0, status: '302 Found', extra: 'Location: $destination\r\n');
        await pumpOperation(tester, initial.flush());
      } on SocketException {
        if (state == 'visible') {
          rethrow;
        }
      }

      if (state == 'visible') {
        final redirected = await getRequest(tester, destination, 1);
        expect(redirected.socket, same(initial.socket));
        await pumpOperation(tester, redirected.complete(_blue));
        expect(await pixels(tester, 0), [42, 77, 209, 255]);
        expect(cacheFile(url).readAsBytesSync(), _blue);
        expect(server.targets, [source, destination]);
      } else {
        // Give the loopback server and widget host time to process the late
        // header while the reader is still hidden or already destroyed.
        for (int frame = 0; frame < 30 && server.targets.length == 1; frame++) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        }
        expect(server.targets, [source]);
        expect(cacheFile(url).existsSync(), isFalse);
      }
      if (state == 'hidden') {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
      if (state != 'closed') {
        await close(tester);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final coverRoute in [false, true]) {
    testReader('${coverRoute ? 'covering the route' : 'hiding the window'} suspends visible and unseen work, and restores only visible pages', (tester) async {
      readSetting.preloadPageCount.value = 2;
      const visible = '/visible.png';
      const preload = '/unseen.png';
      final pending = site.pending = Completer<GalleryImage>();
      site.url = fixture.images[3].url;
      try {
        await mount(tester, (reader) {
          reader.state.images[1] = GalleryImage(url: server.url(visible));
          reader.state.images[2] = GalleryImage(url: server.url(preload));
          reader.state.images[3] = null;
        });
        final reader = await open(tester, 0);
        final first = await getRequest(tester, visible, 1);
        final unseen = await getRequest(tester, preload, 1);
        await startBody(tester, first, 1);
        await startBody(tester, unseen, 2);
        await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null && site.calls.isNotEmpty);
        expect(reader.state.visibleImageIndices.value, [0, 1]);
        final completed = await pixels(tester, 0);
        final parse = site.tokens.single;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        expect(reader.isOnlinePageVisible(1), isTrue);
        expect(parse.isCancelled, isFalse);
        if (coverRoute) {
          showDialog<void>(context: tester.element(find.byType(ReadPage)), builder: (_) => const AlertDialog(content: Text('Cover')));
          await tester.pump();
        } else {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        }
        expect(parse.isCancelled, isTrue);
        await pumpOperation(tester, first.peerClosed);
        await pumpOperation(tester, unseen.peerClosed);
        expect(reader.isOnlinePageVisible(1), isFalse);
        pending.complete(GalleryImage(url: server.url('/late.png')));
        site.pending = null;
        if (!coverRoute) {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          expect(reader.isOnlinePageVisible(1), isFalse);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
          expect(reader.isOnlinePageVisible(1), isFalse);
        }
        await tester.pump(const Duration(seconds: 26));
        expect(server.targets, unorderedEquals([visible, preload]));
        expect(reader.state.images[3], isNull);
        if (coverRoute) {
          Navigator.of(tester.element(find.byType(AlertDialog))).pop();
          await tester.pump(const Duration(milliseconds: 350));
        }
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

        final second = await getRequest(tester, visible, 2);
        await pumpOperation(tester, second.complete(_blue));
        expect(await pixels(tester, 1), [42, 77, 209, 255]);
        expect(await pixels(tester, 0), completed);
        expect(server.targets, unorderedEquals([visible, visible, preload]));
        expect(site.calls, hasLength(1));
        reader.jump2ImageIndex(2);
        await pumpUntil(tester, () => listEquals(reader.state.visibleImageIndices.value, [2, 3]));
        final returned = await getRequest(tester, preload, 2);
        await startBody(tester, returned, 2);
        await pumpUntil(tester, () => reader.state.imageContainerSizes[3] != null);
        expect(site.calls, [(3, null, true), (3, null, true)]);
        await close(tester);
        await pumpOperation(tester, returned.peerClosed);
        expect(cacheFile(server.url(preload)).existsSync(), isFalse);
        expect(server.targets, unorderedEquals([visible, visible, preload, preload]));
        expect(tester.takeException(), isNull);
      } finally {
        if (!pending.isCompleted) {
          pending.complete(GalleryImage(url: site.url));
        }
      }
    });
  }
}

Future<void> _writePage(File file, int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const Color(0xff11aa77), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  file.writeAsBytesSync(bytes!.buffer.asUint8List());
  image.dispose();
  picture.dispose();
}

class _UpscaleRequest {
  _UpscaleRequest(this.id, this.args);
  final int id;
  final Map args;
  final reply = Completer<Map<String, Object>>();

  void ready(File file) => reply.complete({
        'status': 'ready', 'path': file.path, 'width': 2, 'height': 2,
        'sourceDigest': 'fixture', 'modelId': 'fixture',
      });
}

class _ReaderUpscaler {
  final requests = <_UpscaleRequest>[];
  final cancelled = <int>{};
  final promoted = <int>{};

  void install() {
    const channel = MethodChannel('jhentai/reader_super_resolution');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(macosReaderPageOperations, readerFileOperation);
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      final id = args['id'] as int;
      switch (call.method) {
        case 'cancel':
          cancelled.add(id);
          return null;
        case 'promote':
          promoted.add(id);
          return null;
        default:
          final request = _UpscaleRequest(id, args);
          requests.add(request);
          return request.reply.future;
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(macosReaderPageOperations, null);
      messenger.setMockMethodCallHandler(channel, null);
      for (final request in requests.where((r) => !r.reply.isCompleted)) {
        request.reply.complete({'status': 'cancelled'});
      }
    });
  }
}

class _InlineParser extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async => await callback(message);
}

class _ImagePages extends EHRequest {
  late String url;
  Completer<GalleryImage>? pending;
  final calls = <(int, String?, bool)>[];
  final tokens = <CancelToken>[];

  @override
  Future<T> requestImagePage<T>(String href,
      {String? reloadKey, CancelToken? cancelToken, bool useCacheIfAvailable = true, required HtmlParser<T> parser}) async {
    calls.add((int.parse(Uri.parse(href).pathSegments.last), reloadKey, useCacheIfAvailable));
    tokens.add(cancelToken!);
    return (await pending?.future ?? GalleryImage(url: url, reloadKey: 'next-node')) as T;
  }
}
