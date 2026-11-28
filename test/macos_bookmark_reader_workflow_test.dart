import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:extended_image/extended_image.dart' show cacheImageFolderName, keyToMd5;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import 'fixtures/pump_io.dart';

const _gid = 42;
const _count = 6;
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQ3+L6HwAEJgIYaXV4ogAAAABJRU5ErkJggg==');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<GalleryImage> images;
  late bool databaseClosed;

  setUp(() async {
    databaseClosed = false;
    final root = Directory.systemTemp.createTempSync('jhentai-bookmark-reader-');
    final previousPath = pathService;
    final previousDb = appDb;
    final previousProgress = readProgressService;
    final previousDownloads = galleryDownloadService;
    final previousSettings = readSetting;
    final previousLog = log;
    final previousWake = wakelockPlusPlatformInstance;
    final previousPaths = PathProviderPlatform.instance;
    final warnings = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    appDb = AppDb();
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    PathProviderPlatform.instance = _TestPaths(root.path);
    wakelockPlusPlatformInstance = _Wake();
    log = _QuietLog();
    readSetting = ReadSetting();
    readProgressService = ReadProgressService();
    readSetting.displayFirstPageAlone.value = false;
    readSetting.readDirection.value = ReadDirection.right2leftDoubleColumn;
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    galleryDownloadService = GalleryDownloadService();
    addTearDown(() async {
      Get.reset();
      if (!databaseClosed) {
        await appDb.close();
      }
      appDb = previousDb;
      pathService = previousPath;
      log = previousLog;
      readSetting = previousSettings;
      readProgressService = previousProgress;
      galleryDownloadService = previousDownloads;
      wakelockPlusPlatformInstance = previousWake;
      PathProviderPlatform.instance = previousPaths;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warnings;
      root.deleteSync(recursive: true);
    });

    await localConfigService.write(configKey: ConfigEnum.tapZoneGuideShown, value: 'true');
    await readProgressService.updateReadProgress('$_gid', 2);
    await appDb.into(appDb.galleryDownloaded).insert(const GalleryDownloadedData(
          gid: _gid,
          token: '0123456789',
          title: 'Reader fixture',
          category: 'Manga',
          galleryUrl: 'https://example.invalid/book',
          pageCount: _count,
          publishTime: '2026-01-01 00:00',
          downloadStatusIndex: 4,
          insertTime: '2026-01-01 00:00:00',
          downloadOriginalImage: false,
          priority: 4,
          sortOrder: 0,
          groupName: 'Folio',
          tags: '',
        ));
    images = [];
    final cache = Directory(p.join(root.path, cacheImageFolderName))..createSync();
    for (int index = 0; index < _count; index++) {
      final url = 'https://example.invalid/page-$index.png';
      final name = '$index.png';
      File(p.join(root.path, name)).writeAsBytesSync(_png);
      File(p.join(cache.path, keyToMd5(url))).writeAsBytesSync(_png);
      final row = ImageData(gid: _gid, serialNo: index, url: url, path: name, imageHash: '', downloadStatusIndex: DownloadStatus.downloaded.index);
      await appDb.into(appDb.image).insert(row);
      images.add(GalleryImage.fromImageData(row));
    }
    await galleryDownloadService.doInitBean();
  });

  testWidgets('reopening the reader resolves saved original pages to the visible right-to-left spreads', (tester) async {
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
      await close();
      expect(await pumpOperation(tester, ReadProgressService().getReadProgress(_gid)), 4);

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
      await tester.pumpWidget(const SizedBox.shrink());
      Get.delete<ReadPageLogic>(force: true);
      await tester.pump();
      await pumpOperation(tester, appDb.close());
      databaseClosed = true;
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _Wake extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
  @override
  void debug(Object msg, [bool withStack = false]) {}
}
