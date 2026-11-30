import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:extended_image/extended_image.dart' show ExtendedRawImage;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_image_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/read_page_info_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

const _gid = 42;
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQ3+L6HwAEJgIYaXV4ogAAAABJRU5ErkJggg==');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GalleryDownloadInfo gallery;
  late GalleryDownloadedData row;
  late _ReaderSite site;
  late GalleryDownloadService service;
  late List<GalleryImage> localImages;
  late Directory directory;
  late bool closed;

  setUp(() async {
    closed = false;
    final root = Directory.systemTemp.createTempSync('jhentai-download-reader-');
    final previousDb = appDb;
    final previousPath = pathService;
    final previousDownloads = downloadSetting;
    final previousRequest = ehRequest;
    final previousService = galleryDownloadService;
    final previousRead = readSetting;
    final previousLog = log;
    final previousPaths = PathProviderPlatform.instance;
    final previousWake = wakelockPlusPlatformInstance;
    final warnings = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    appDb = AppDb();
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    PathProviderPlatform.instance = _Paths(root.path);
    wakelockPlusPlatformInstance = _Wake();
    downloadSetting = DownloadSetting()..downloadPath = p.join(root.path, 'downloads').obs;
    downloadSetting.maximum.value = 100;
    downloadSetting.period.value = const Duration(milliseconds: 1);
    readSetting = ReadSetting();
    readSetting.readDirection.value = ReadDirection.right2leftDoubleColumn;
    readSetting.displayFirstPageAlone.value = false;
    log = _QuietLog();
    site = await _ReaderSite.start();
    ehRequest = site;
    service = galleryDownloadService = GalleryDownloadService();
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);

    addTearDown(() async {
      if (!closed) {
        await Get.delete<GalleryDownloadService>(force: true);
        await service.shutdown();
        await site.close();
        await appDb.close();
      }
      Get.reset();
      appDb = previousDb;
      pathService = previousPath;
      downloadSetting = previousDownloads;
      ehRequest = previousRequest;
      galleryDownloadService = previousService;
      readSetting = previousRead;
      log = previousLog;
      PathProviderPlatform.instance = previousPaths;
      wakelockPlusPlatformInstance = previousWake;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warnings;
      root.deleteSync(recursive: true);
    });

    await localConfigService.write(configKey: ConfigEnum.tapZoneGuideShown, value: 'true');
    row = GalleryDownloadedData(
      gid: _gid,
      token: '0123456789',
      title: 'Reader fixture',
      category: 'Manga',
      galleryUrl: '${site.origin}/gallery',
      pageCount: 4,
      publishTime: '2026-01-01 00:00',
      insertTime: '2026-01-01 00:00:00',
      downloadStatusIndex: DownloadStatus.paused.index,
      downloadOriginalImage: false,
      priority: 4,
      sortOrder: 0,
      groupName: 'Test',
      tags: '',
      sanitizedTitle: 'Reader fixture',
    );
    await appDb.into(appDb.galleryDownloaded).insert(row);
    directory = Directory(DownloadPathResolver.computeGalleryDownloadAbsolutePath(row))..createSync(recursive: true);
    localImages = [];
    for (var i = 0; i < 3; i++) {
      final file = File(p.join(directory.path, '$i.png'))..writeAsBytesSync(_png);
      final image = ImageData(
          gid: _gid,
          serialNo: i,
          url: '${site.origin}/file/$i.png',
          path: p.relative(file.path, from: root.path),
          imageHash: '',
          downloadStatusIndex: DownloadStatus.downloaded.index);
      await appDb.into(appDb.image).insert(image);
      localImages.add(GalleryImage.fromImageData(image));
    }
    await service.doInitBean();
    gallery = service.galleries.single;
    await gallery.ensureImagesLoaded();
  });

  Future<void> withReader(WidgetTester tester, Size size, Future<void> Function() run) async {
    final layout = styleSetting.actualLayout;
    styleSetting.actualLayout = size.width < 600 ? LayoutMode.mobileV2 : LayoutMode.desktop;
    addTearDown(() => styleSetting.actualLayout = layout);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: Scaffold(body: Builder(builder: (context) {
        initToast(context);
        return const SizedBox();
      })),
      getPages: [GetPage(name: '/read', page: () => const Scaffold(body: ReadPage()))],
    ));
    try {
      await run();
    } finally {
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpWidget(const SizedBox.shrink());
      await Get.delete<ReadPageLogic>(force: true);
      await Get.delete<GalleryDownloadService>(force: true);
      await pumpOperation(tester, service.shutdown());
      await pumpOperation(tester, site.close());
      await pumpOperation(tester, appDb.close());
      closed = true;
    }
  }

  Future<void> open(WidgetTester tester, {ReadPageInfo? info, ReadMode mode = ReadMode.downloaded, int? gid = _gid}) async {
    Get.toNamed<void>('/read',
        arguments: info ??
            ReadPageInfo(
              mode: mode,
              gid: gid,
              token: row.token,
              galleryTitle: row.title,
              galleryUrl: row.galleryUrl,
              initialIndex: 2,
              pageCount: mode == ReadMode.downloaded ? 4 : localImages.length,
              images: localImages,
              readProgressRecordStorageKey: 'reader-fixture',
              useSuperResolution: false,
            ));
    await pumpUntil(
        tester,
        () =>
            Get.isRegistered<HorizontalDoubleColumnLayoutLogic>() &&
            Get.find<HorizontalDoubleColumnLayoutLogic>().initCompleter.isCompleted &&
            Get.find<HorizontalDoubleColumnLayoutLogic>().state.pageController.hasClients);
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> closeReader(WidgetTester tester) async {
    Get.back<void>();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await pumpUntil(tester, () => !Get.isRegistered<ReadPageLogic>());
  }

  Finder button() => find.widgetWithText(OutlinedButton, 'retryDownloadPage'.tr);
  final page4 = imagePagePath(4, gid: _gid);
  bool enabled(WidgetTester tester) => tester.widget<OutlinedButton>(button()).onPressed != null;
  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    final label = find.descendant(of: button(), matching: find.byType(Text));
    for (var i = 0; i < 8 && !Focus.of(tester.element(label)).hasPrimaryFocus; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(Focus.of(tester.element(label)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(key);
    await tester.pump();
  }

  testWidgets(
      'a stalled original page can be retried again after failures and respects the site pause',
      (tester) => withReader(tester, const Size(360, 650), () async {
            await open(tester, info: await pumpOperation(tester, buildDownloadedGalleryReadPageInfo(gallery, initialIndex: 2)));
            expect(find.text('Page 4'), findsOneWidget);
            expect(find.text('Paused'), findsOneWidget);
            expect(enabled(tester), isFalse);
            await tester.tap(button(), kind: PointerDeviceKind.mouse);
            expect(site.requests, isEmpty);
            final reader = Get.find<ReadPageLogic>();
            final spread = Get.find<HorizontalDoubleColumnLayoutLogic>();
            expect(spread.computeImagesInPageIndex(1), [2, 3]);
            final neighbor = gallery.imageAtSync(2);
            final neighborFile = File(p.join(directory.path, '2.png'));
            final modified = neighborFile.lastModifiedSync();

            await pumpOperation(tester, service.resumeDownloadGallery(gallery));
            await site.wait(tester, '/gallery', 1);
            expect(find.text('Parsing Page'), findsOneWidget);
            await press(tester, LogicalKeyboardKey.enter);
            await site.wait(tester, '/gallery', 2);
            expect(find.text('Page 4 queued for retry'), findsOneWidget);
            expect(find.text('Retrying…'), findsOneWidget);
            expect(enabled(tester), isFalse);
            await tester.tap(button(), kind: PointerDeviceKind.mouse);
            expect(site.count('/gallery'), 2);
            expect(reader.state.isMenuOpen, isFalse);
            expect(spread.state.pageController.page, 1.0);

            await site.reply(tester, '/gallery', utf8.encode(site.galleryHtml), ContentType.html);
            for (var failure = 1; failure <= 2; failure++) {
              await site.wait(tester, page4, failure);
              await site.reply(tester, page4, utf8.encode(site.imageHtml), ContentType.html);
              await site.wait(tester, '/file/3.png', failure);
              await site.reply(tester, '/file/3.png', [], ContentType.text, status: HttpStatus.forbidden);
            }
            await site.wait(tester, page4, 3);
            expect(find.text('Parsing URL'), findsOneWidget);
            expect(enabled(tester), isTrue);
            await tester.tap(button(), kind: PointerDeviceKind.mouse);
            await site.wait(tester, page4, 4);
            await site.reply(tester, page4, utf8.encode(site.imageHtml), ContentType.html);
            await site.wait(tester, '/file/3.png', 3);
            await site.reply(tester, '/file/3.png', utf8.encode('You have reached the image limit, and do not have sufficient GP to buy a download quota.'),
                ContentType.html);
            await pumpUntil(tester, () => find.text('Paused').evaluate().isNotEmpty);
            expect(find.text('exceedLimitHint'.tr), findsOneWidget);
            expect(enabled(tester), isFalse);
            await tester.tap(button(), kind: PointerDeviceKind.mouse);
            expect(site.count('/file/3.png'), 3);

            tester.view.physicalSize = const Size(1080, 720);
            styleSetting.actualLayout = LayoutMode.desktop;
            await tester.pump(const Duration(seconds: 4));
            await pumpOperation(tester, service.resumeDownloadGallery(gallery));
            await site.wait(tester, '/file/3.png', 4);
            expect(find.text('Downloading'), findsOneWidget);
            await press(tester, LogicalKeyboardKey.space);
            await site.wait(tester, '/file/3.png', 5);
            expect(reader.state.isMenuOpen, isFalse);
            expect(reader.state.readPageInfo.currentImageIndex, 2);
            expect(spread.state.pageController.page, 1.0);
            await site.reply(tester, '/file/3.png', _png, ContentType('image', 'png'));
            await pumpUntil(tester, () => gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded && button().evaluate().isEmpty);
            expect(File(p.join(directory.path, '3.png')).readAsBytesSync(), _png);
            expect(gallery.downloadProgress.curCount, 4);
            expect(gallery.imageAtSync(2), same(neighbor));
            expect(neighborFile.readAsBytesSync(), _png);
            expect(neighborFile.lastModifiedSync(), modified);
            expect(site.requests.map((r) => r.uri.path).toSet(), {'/gallery', page4, '/file/3.png'});
            await closeReader(tester);
            expect(tester.takeException(), isNull);
          }),
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      skip: !Platform.isMacOS);

  testWidgets(
      'deletion, recreation and other reader sources cannot retarget a page retry',
      (tester) => withReader(tester, const Size(980, 640), () async {
            final route = await pumpOperation(tester, buildDownloadedGalleryReadPageInfo(gallery, initialIndex: 2));
            await open(tester, info: route);
            await pumpOperation(tester, service.resumeDownloadGallery(gallery));
            await site.wait(tester, '/gallery', 1);
            final stalePress = tester.widget<OutlinedButton>(button()).onPressed!;
            final state = Get.find<ReadPageLogic>().state;
            final neighbor = find.byWidgetPredicate((w) => w is EHImage && identical(w.galleryImage, gallery.imageAtSync(2))).hitTestable();
            final mouse = await tester.startGesture(tester.getCenter(neighbor), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
            await mouse.up();
            await tester.pump();
            final redownload = find.text('reDownload'.tr);
            expect(redownload, findsOneWidget);
            await pumpOperation(tester, service.deleteGallery(gallery, deleteImages: false));
            expect(find.text('Page download unavailable'), findsOneWidget);
            expect(button(), findsNothing);
            await pumpOperation(tester, service.downloadGallery(gallery.toGalleryDownloadRequest()));
            final replacement = service.galleries.single;
            expect(replacement, isNot(same(gallery)));
            await site.wait(tester, '/gallery', 5);
            stalePress();
            await tester.tap(redownload, kind: PointerDeviceKind.mouse);
            await tester.pump();
            expect(state.currentDownload, isNull);
            expect(state.images[2], same(gallery.imageAtSync(2)));
            expect(service.isPageRetryInProgress(replacement, 3), isFalse);
            expect(site.count('/gallery'), 5);
            await pumpOperation(tester, service.pauseDownloadGallery(replacement));
            await closeReader(tester);

            final count = site.requests.length;
            // Transition delayed until after recreation and an unbound route with the same GID.
            await open(tester, info: route);
            expect(button(), findsNothing);
            expect(Get.find<ReadPageLogic>().state.currentDownload, isNull);
            await closeReader(tester);
            await open(tester);
            expect(button(), findsNothing);
            expect(find.text('Page download unavailable'), findsWidgets);
            await closeReader(tester);
            for (final mode in [ReadMode.archive, ReadMode.local]) {
              await open(tester, mode: mode, gid: mode == ReadMode.local ? null : _gid);
              expect(button(), findsNothing);
              expect(Get.find<ReadPageLogic>().state.downloadGallery, isNull);
              await closeReader(tester);
            }
            expect(site.requests.length, count);
            expect(tester.takeException(), isNull);
          }),
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      skip: !Platform.isMacOS);

  for (final (freshFirst, newAttempt) in [(false, false), (true, false), (false, true), (true, true)]) {
    testWidgets('an open reader sees the peer refresh: freshFirst=$freshFirst newAttempt=$newAttempt', (tester) {
      return withReader(tester, const Size(980, 700), () async {
        const oldUrl = '/expired.jpg';
        const newUrl = '/renewed.png';
        final oldFile = File(p.join(directory.path, '3.jpg'));
        final terminal = <GalleryDownloadTerminalEvent>[];
        final summaries = <GalleryDownloadNotificationSummary>[];
        final firstDb = appDb;
        final secondDb = AppDb();
        final other = GalleryDownloadService();
        final subscriptions = [
          for (final download in [service, other]) ...[download.terminalEvents.listen(terminal.add), download.notificationSummaries.listen(summaries.add)],
        ];
        try {
          await pumpOperation(tester, GalleryImageDao.insertImage(ImageData(
            gid: _gid,
            serialNo: 3,
            url: site.origin + oldUrl,
            path: p.relative(oldFile.path, from: pathService.getVisibleDir().path),
            imageHash: 'fixture',
            downloadStatusIndex: DownloadStatus.paused.index,
          )));
          await pumpOperation(tester, service.resumeDownloadGallery(gallery));
          await site.wait(tester, oldUrl, 1);
          Future<void> openFromDownloads() async {
            final info = await pumpOperation(tester, buildDownloadedGalleryReadPageInfo(gallery, initialIndex: 2));
            await open(tester, info: info);
          }

          await openFromDownloads();
          expect(enabled(tester), isTrue);
          expect(Get.find<HorizontalDoubleColumnLayoutLogic>().computeImagesInPageIndex(1), [2, 3]);
          expect(Get.find<ReadPageLogic>().state.images[3]?.path, endsWith('/3.jpg'));

          appDb = secondDb;
          await pumpOperation(tester, other.doInitBean());
          await site.wait(tester, oldUrl, 2);
          if (newAttempt) {
            final peer = other.galleryDownloadInfos[_gid]!;
            await pumpOperation(tester, other.pauseDownloadGallery(peer));
            await pumpOperation(tester, other.resumeDownloadGallery(peer));
            await site.wait(tester, oldUrl, 3);
          }
          await site.reply(tester, oldUrl, [], ContentType.text, status: HttpStatus.forbidden);
          await site.wait(tester, '/gallery', 1);
          await site.reply(tester, '/gallery', utf8.encode(site.galleryHtml), ContentType.html);
          await site.wait(tester, page4, 1);
          await site.reply(tester, page4, utf8.encode(site.imageHtml.replaceAll('/file/3.png', newUrl)), ContentType.html);
          await site.wait(tester, newUrl, 1);

          Future<void> finishOld() async {
            appDb = firstDb;
            await site.reply(tester, oldUrl, _png, ContentType('image', 'jpeg'), first: true);
            await pumpOperation(tester, service.executor.join(withWaiting: true));
            expect(oldFile.existsSync(), isFalse);
          }

          Future<void> finishNew() async {
            appDb = secondDb;
            await site.reply(tester, newUrl, _png, ContentType('image', 'png'));
            await pumpOperation(tester, other.executor.join(withWaiting: true));
            await pumpUntil(tester, () => terminal.isNotEmpty && summaries.isNotEmpty);
          }

          if (freshFirst) {
            await finishNew();
            await finishOld();
          } else {
            await finishOld();
            expect(terminal, isEmpty);
            expect(enabled(tester), isTrue);
            await finishNew();
          }
          appDb = secondDb;
          await pumpOperation(tester, other.shutdown());
          appDb = firstDb;
          final requests = site.requests.length;
          final entry = (await pumpOperation(tester, GalleryDao.selectQueueEntries(appDb, gids: [_gid]))).single;
          final page = (await pumpOperation(tester, GalleryImageDao.selectImage(_gid, 3)))!;
          expect(entry.attempt, newAttempt ? 2 : 1);
          expect((entry.taskId, entry.gallery.downloadStatusIndex), (gallery.taskId, DownloadStatus.downloaded.index));
          expect((page.url, p.basename(page.path), page.downloadStatusIndex), (site.origin + newUrl, '3.png', DownloadStatus.downloaded.index));
          if (!freshFirst) {
            await tester.tap(button(), kind: PointerDeviceKind.mouse);
          }

          Future<void> expectRenewedPage() async {
            final placement = find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage.path == page.path);
            final frame = find.descendant(of: placement, matching: find.byType(ExtendedRawImage));
            await pumpUntil(tester, () => frame.evaluate().isNotEmpty && Get.find<ReadPageLogic>().state.imageContainerSizes[3] != null);
            final image = tester.widget<ExtendedRawImage>(frame.first).image!;
            final rgba = (await tester.runAsync(() => image.toByteData(format: ImageByteFormat.rawRgba)))!;
            expect(rgba.buffer.asUint8List().take(4), [31, 180, 69, 255]);
            expect(button(), findsNothing);
            expect(Get.find<ReadPageLogic>().state.currentDownload, same(gallery));
          }

          await expectRenewedPage();
          await closeReader(tester);
          await openFromDownloads();
          await expectRenewedPage();
          expect(site.requests.length, requests);
          expect(terminal.single, (gid: _gid, taskId: gallery.taskId, attempt: entry.attempt, result: GalleryDownloadTerminalResult.completed));
          expect(summaries.map((summary) => (summary.completed, summary.failed)), [(1, 0)]);
          expect(tester.takeException(), isNull);
        } finally {
          appDb = secondDb;
          await pumpOperation(tester, other.shutdown());
          appDb = firstDb;
          await pumpOperation(tester, secondDb.close());
          for (final subscription in subscriptions) {
            await pumpOperation(tester, subscription.cancel());
          }
        }
      });
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  testWidgets('closing a reader releases its images while its accepted retry finishes in the download queue', (tester) {
    return withReader(tester, const Size(720, 600), () async {
      await open(tester, info: await pumpOperation(tester, buildDownloadedGalleryReadPageInfo(gallery, initialIndex: 2)));
      await pumpOperation(tester, service.resumeDownloadGallery(gallery));
      await site.wait(tester, '/gallery', 1);
      await tester.tap(button(), kind: PointerDeviceKind.mouse);
      await site.wait(tester, '/gallery', 2);
      await closeReader(tester);
      expect(service.isPageRetryInProgress(gallery, 3), isTrue);
      await site.reply(tester, '/gallery', utf8.encode(site.galleryHtml), ContentType.html);
      await site.wait(tester, page4, 1);
      await site.reply(tester, page4, utf8.encode(site.imageHtml), ContentType.html);
      await site.wait(tester, '/file/3.png', 1);
      await site.reply(tester, '/file/3.png', _png, ContentType('image', 'png'));
      await pumpUntil(tester, () => gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded && gallery.images == null);
      expect(gallery.downloadProgress.curCount, 4);
      expect(File(p.join(directory.path, '3.png')).readAsBytesSync(), _png);
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
}

/// The test decides when each HTTP response completes while the real download queue and reader run.
class _ReaderSite extends EHRequest {
  final HttpServer server;
  final client = Dio();
  final requests = <HttpRequest>[];
  _ReaderSite(this.server) {
    client.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () => _Http().createHttpClient(null)..findProxy = (_) => 'DIRECT');
    server.listen(requests.add);
  }

  static Future<_ReaderSite> start() async => _ReaderSite(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
  String get origin => 'http://127.0.0.1:${server.port}';
  String get galleryHtml => '''
<div class="gtb"><div class="gpc">Showing 1 - 4 of 4 images</div></div>
<table class="ptt"><tr><td>prev</td><td class="ptds"><a>1</a></td><td>next</td></tr></table>
<div id="gdt">${List.generate(4, (i) => '<div class="gdtm"><div><a href="${imageLink(i + 1, gid: _gid).url}"></a></div></div>').join()}</div>
''';
  String get imageHtml => '''
<img id="img" src="$origin/file/3.png" style="height:10px;width:10px">
<div id="i6"><div><a href="?f_shash=fixture" id="first"></a></div></div>
<a id="loadfail" onclick="return nl('fixture')"></a>
''';

  int count(String path) => requests.where((r) => r.uri.path == path).length;
  Future<void> wait(WidgetTester tester, String path, int total) => pumpUntil(tester, () => count(path) == total);
  Future<void> reply(WidgetTester tester, String path, List<int> bytes, ContentType type, {int status = HttpStatus.ok, bool first = false}) async {
    final matches = requests.where((request) => request.uri.path == path);
    final response = (first ? matches.first : matches.last).response;
    response.statusCode = status;
    response.headers.contentType = type;
    response.add(bytes);
    await pumpOperation(tester, response.close());
  }

  @override
  Future<T> requestDetailPage<T>(
      {required String galleryUrl,
      int thumbnailsPageIndex = 0,
      bool useCacheIfAvailable = true,
      CancelToken? cancelToken,
      required HtmlParser<T> parser}) async {
    if (parser != EHSpiderParser.detailPage2RangeAndThumbnails) {
      throw UnsupportedError('Fixture provides image pages only');
    }
    final response = await client.get<String>(galleryUrl, cancelToken: cancelToken);
    return parser(response.headers, response.data);
  }

  @override
  Future<T> requestImagePage<T>(String href,
      {String? reloadKey, CancelToken? cancelToken, bool useCacheIfAvailable = true, required HtmlParser<T> parser}) async {
    final response = await client.get<String>('$origin${Uri.parse(href).path}', cancelToken: cancelToken);
    return parser(response.headers, response.data);
  }

  @override
  Future<T> download<T>(
      {required String url,
      required String path,
      ProgressCallback? onReceiveProgress,
      CancelToken? cancelToken,
      bool appendMode = false,
      bool preserveHeaderCase = true,
      int? receiveTimeout,
      String? range,
      bool deleteOnError = true,
      HtmlParser<T>? parser}) async {
    final response = await client.download(url, path, cancelToken: cancelToken, onReceiveProgress: onReceiveProgress);
    return response as T;
  }

  Future<void> close() async {
    client.close(force: true);
    await server.close(force: true);
  }
}

class _Http extends HttpOverrides {}

class _Paths extends PathProviderPlatform {
  final String path;
  _Paths(this.path);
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
  @override
  void download(Object msg) {}
}
