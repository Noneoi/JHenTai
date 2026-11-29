import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:extended_image/extended_image.dart' show cacheImageFolderName, keyToMd5;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart' show HtmlParser;
import 'package:path/path.dart' as p;
import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

const _gid = 42;
const _count = 6;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(_gid, _count);
  setUp(fixture.install);

  testWidgets('a keyboard key and mouse side button reload only the leading original on a real RTL reader spread', (tester) async {
    final images = fixture.images;
    final png = File(p.join(pathService.tempDir.path, '4.png')).readAsBytesSync();
    final previousSite = ehRequest;
    final previousKeys = keyboardShortcutSetting;
    final site = _ReloadPages(pathService.tempDir);
    ehRequest = site;
    keyboardShortcutSetting = KeyboardShortcutSetting()
      ..applyBeanConfig(jsonEncode({
        ReadAction.reloadCurrentOnlinePage.name: [
          ReadActionBinding.keyboard(LogicalKeyboardKey.keyR.keyId).toJson(),
          const ReadActionBinding.mouseButton4().toJson(),
        ],
      }));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 650);
    addTearDown(() {
      ehRequest = previousSite;
      keyboardShortcutSetting = previousKeys;
      tester.view.reset();
    });
    try {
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
                for (final (index, image) in images.indexed) {
                  reader.state.images[index] = GalleryImage(url: image.url);
                  reader.state.thumbnails[index] = GalleryThumbnail(href: image.url, isLarge: true, thumbUrl: image.url);
                }
              }
              Get.put<ReadPageLogic>(reader);
            }),
          ),
        ],
      ));
      Get.toNamed<void>('/read', arguments: ReadPageInfo(
        mode: ReadMode.online, gid: _gid, token: '0123456789', galleryTitle: 'Field notebook', initialIndex: 5,
        galleryUrl: 'https://example.invalid/book', pageCount: _count, readProgressRecordStorageKey: '$_gid', useSuperResolution: false,
      ));
      await tester.pump();
      final reader = Get.find<ReadPageLogic>();
      await pumpUntil(tester, () => listEquals(reader.state.visibleImageIndices.value, [4, 5]) && reader.state.imageContainerSizes[5] != null);
      expect(reader.state.readPageInfo.currentImageIndex, 5);
      final adjacent = reader.state.images[5];
      final neighborFile = File(p.join(pathService.tempDir.path, cacheImageFolderName, keyToMd5(images[5].url)));
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await pumpUntil(tester, () => site.pages.length == 1 && reader.state.imageContainerSizes[4] != null);
      final button = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: kForwardMouseButton);
      await button.down(tester.getCenter(find.byType(ReadPage)));
      await button.up();
      await pumpUntil(tester, () => site.pages.length == 2 && reader.state.imageContainerSizes[4] != null);
      expect(site.pages, [images[4].url, images[4].url]);
      expect(reader.state.images[5], same(adjacent));
      expect(neighborFile.readAsBytesSync(), png);

      await tester.tapAt(tester.getCenter(find.byType(ReadPage)), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 350));
      expect(reader.state.isMenuOpen, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await button.down(tester.getCenter(find.byType(ReadPage)));
      await button.up();
      await tester.pump(const Duration(milliseconds: 350));
      expect(site.pages, hasLength(2));

      Get.back<void>();
      await tester.pumpAndSettle();
      Get.toNamed<void>('/read', arguments: ReadPageInfo(
        mode: ReadMode.local, galleryTitle: 'Local notebook', initialIndex: 5, pageCount: _count, images: images,
        readProgressRecordStorageKey: 'local-notebook', useSuperResolution: false,
      ));
      await tester.pump();
      final local = Get.find<ReadPageLogic>();
      await pumpUntil(tester, () => listEquals(local.state.visibleImageIndices.value, [4, 5]) && local.state.imageContainerSizes[5] != null);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await button.down(tester.getCenter(find.byType(ReadPage)));
      await button.up();
      await tester.pump(const Duration(milliseconds: 350));
      expect(site.pages, hasLength(2));
      expect(File(p.join(pathService.tempDir.path, '4.png')).readAsBytesSync(), png);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('reopening the reader resolves saved original pages to the visible right-to-left spreads', (tester) async {
    final images = fixture.images;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 650);
    addTearDown(tester.view.reset);
    try {
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: const Scaffold(body: Text('Library')),
        getPages: [
          GetPage(
            name: '/read',
            page: () => const ReadPage(),
            binding: BindingsBuilder(() {
              final info = Get.arguments as ReadPageInfo;
              final controller = ReadPageLogic(readPageInfo: info);
              if (info.mode == ReadMode.online) {
                // A materialized online gallery uses its on-disk image cache without an account or site request.
                for (int i = 0; i < _count; i++) {
                  final url = images[i].url;
                  controller.state.images[i] = GalleryImage(url: url);
                  controller.state.thumbnails[i] = GalleryThumbnail(href: url, isLarge: true, thumbUrl: url);
                }
              }
              Get.put<ReadPageLogic>(controller);
            }),
          )
        ],
      ));

      Future<void> render() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 330));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 12)));
        await tester.pump();
      }

      Future<void> open(ReadMode mode, int? gid) async {
        if (mode == ReadMode.downloaded) {
          await pumpOperation(tester, galleryDownloadService.galleryDownloadInfos[gid]!.ensureImagesLoaded());
        }
        Get.toNamed<void>('/read',
            arguments: ReadPageInfo(
              mode: mode,
              downloadGallery: mode == ReadMode.downloaded ? galleryDownloadService.galleryDownloadInfos[gid] : null,
              gid: gid,
              token: '0123456789',
              galleryTitle: 'Reader fixture',
              initialIndex: gid == null ? 0 : await pumpOperation(tester, readProgressService.getReadProgress(gid)),
              galleryUrl: 'https://example.invalid/book',
              pageCount: _count,
              images: images,
              readProgressRecordStorageKey: gid?.toString() ?? 'fixture-path',
              useSuperResolution: false,
            ));
        await render();
        await tester.tapAt(tester.getCenter(find.byType(ReadPage)), kind: PointerDeviceKind.mouse);
        await render();
        expect(Get.find<ReadPageLogic>().state.isMenuOpen, isTrue);
      }

      Future<void> close() async {
        Get.back<void>();
        await render();
        expect(find.byType(ReadPage), findsNothing);
      }

      Future<void> click(Finder target) async {
        if (target.hitTestable().evaluate().isEmpty) {
          await tester.ensureVisible(target);
          await render();
        }
        expect(target.hitTestable(), findsOneWidget);
        await tester.tap(target, kind: PointerDeviceKind.mouse);
        await render();
      }

      Finder toggle(int page, {bool saved = false}) => find.byTooltip((saved ? 'removePageBookmark' : 'bookmarkPage').trParams({'page': '$page'}));
      final menu = find.byTooltip('pageBookmarks'.tr);
      Future<void> jump(int page, int expectedSpread, List<int> originals) async {
        await click(menu);
        final item = find.text('readerPageNumber'.trParams({'page': '$page'}));
        if (page == 2) {
          Focus.of(tester.element(item)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await render();
        } else {
          await click(item);
        }
        final spread = Get.find<HorizontalDoubleColumnLayoutLogic>();
        expect(spread.state.pageController.page, expectedSpread.toDouble());
        expect(spread.computeImagesInPageIndex(expectedSpread), originals);
        expect(originals, contains(page - 1));
      }

      await open(ReadMode.online, _gid);
      await click(toggle(2));
      await click(toggle(5));
      await click(toggle(2, saved: true));
      await click(toggle(2));
      expect(Get.find<ReadPageLogic>().state.readPageInfo.currentImageIndex, 2);
      await close();
      expect(await pumpOperation(tester, ReadProgressService().getReadProgress(_gid)), 2);

      await pumpOperation(tester, localConfigService.write(configKey: ConfigEnum.isSpreadPage, subConfigKey: '$_gid', value: jsonEncode([0, 0, 0])));
      await open(ReadMode.downloaded, _gid);
      await jump(5, 2, [4, 5]);
      await jump(2, 0, [0, 1]);
      await close();

      await pumpOperation(
          tester, localConfigService.write(configKey: ConfigEnum.isSpreadPage, subConfigKey: '$_gid', value: jsonEncode(List.filled(9, 0))));
      tester.view.physicalSize = const Size(420, 760);
      await pumpOperation(tester, readProgressService.updateReadProgress('$_gid', 8));
      await open(ReadMode.archive, _gid);
      expect(Get.find<ReadPageLogic>().state.readPageInfo.initialIndex, 5);
      await jump(2, 0, [0, 1]);
      await jump(5, 2, [4, 5]);
      // Reopen the thumbnail controls after jumping before editing a bookmark.
      final reader = Get.find<ReadPageLogic>();
      if (!reader.state.isMenuOpen) {
        await tester.tapAt(tester.getCenter(find.byType(ReadPage)), kind: PointerDeviceKind.mouse);
        await render();
      }
      await pumpUntil(tester, () => toggle(5, saved: true).evaluate().isNotEmpty);
      await click(toggle(5, saved: true));
      await pumpUntil(tester, () => toggle(5).evaluate().isNotEmpty);
      await pumpUntil(tester, () => reader.state.imageContainerSizes[5] != null);
      await close();
      expect(await pumpOperation(tester, ReadProgressService().getReadProgress(_gid)), 5);

      await open(ReadMode.online, 43);
      await click(menu);
      expect(find.text('noPageBookmarks'.tr), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await render();
      await close();
      await open(ReadMode.archive, _gid);
      await click(menu);
      expect(find.text('readerPageNumber'.trParams({'page': '5'})), findsNothing);
      expect(find.text('readerPageNumber'.trParams({'page': '2'})), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await render();
      await close();

      await open(ReadMode.local, null);
      expect(menu, findsNothing);
      expect(find.byIcon(Icons.bookmark_border), findsNothing);
      await close();
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
}

class _ReloadPages extends EHRequest {
  _ReloadPages(this.root);
  final Directory root;
  final pages = <String>[];

  @override
  Future<T> requestImagePage<T>(String href, {String? reloadKey, CancelToken? cancelToken, bool useCacheIfAvailable = true, required HtmlParser<T> parser}) async {
    if (useCacheIfAvailable) throw StateError('Reload must resolve a fresh page');
    pages.add(href);
    final url = '$href?revision=${pages.length}';
    File(p.join(root.path, '4.png')).copySync(p.join(root.path, cacheImageFolderName, keyToMd5(url)));
    return GalleryImage(url: url, reloadKey: 'next-node') as T;
  }
}
