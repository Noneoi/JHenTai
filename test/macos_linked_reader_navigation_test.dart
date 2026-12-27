import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart' show FToast;
import 'package:get/get.dart';
import 'package:html/parser.dart' as html;
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_comment.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_image_page_url.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/comment/comment_page.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/download_search/download_search_page.dart';
import 'package:jhentai/src/pages/gallery_image/gallery_image_page.dart';
import 'package:jhentai/src/pages/gallery_image/gallery_image_page_logic.dart';
import 'package:jhentai/src/pages/history/history_page.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_state.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/single_image/single_image.dart';
import 'package:jhentai/src/routes/getx_router_observer.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/gallery_download/mac_download_notification_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/mac_gallery_links.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/windows_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:jhentai/src/widget/eh_thumbnail.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/mac_gallery_links.dart';
import 'fixtures/pump_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late _OfflineSite site;
  late Future<void> Function() closeFixture;

  setUp(() async {
    final previousLog = log;
    log = _QuietLog();
    final oldDb = appDb;
    final oldPaths = pathService;
    final oldWarnings = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final root = Directory.systemTemp.createTempSync('jhentai-link-');
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    final db = appDb = AppDb();
    for (int i = 0; i < 3; i++) {
      final name = 'page-${i + 1}.png';
      File('${root.path}/$name')
          .writeAsBytesSync(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQ3+L6HwAEJgIYaXV4ogAAAABJRU5ErkJggg=='));
      await appDb.into(appDb.image).insert(ImageData(
          gid: 42,
          serialNo: i,
          url: 'https://example.invalid/$name',
          path: name,
          imageHash: EHSpiderParser.imagePage2GalleryImage(Headers(), imagePageHtml(imageLink(i + 1))).imageHash!,
          downloadStatusIndex: DownloadStatus.downloaded.index));
    }
    addTearDown(() {
      appDb = oldDb;
      pathService = oldPaths;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = oldWarnings;
      root.deleteSync(recursive: true);
    });
    final previousSite = ehRequest;
    final previousConfig = localConfigService;
    final previousDownloads = galleryDownloadService;
    final previousProgress = readProgressService;
    final previousPreferences = preferenceSetting;
    final previousReader = readSetting;
    final previousWake = wakelockPlusPlatformInstance;
    final previousLayout = styleSetting.actualLayout;
    final previousNoImage = advancedSetting.inNoImageMode.value;
    final previousSearch = quickSearchService;
    site = _OfflineSite();
    ehRequest = site;
    localConfigService = _MemoryConfig();
    final downloads = galleryDownloadService = Get.put(GalleryDownloadService(), permanent: true);
    Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    readProgressService = Get.put(ReadProgressService(), permanent: true);
    quickSearchService = Get.put(QuickSearchService(), permanent: true);
    preferenceSetting = PreferenceSetting()..defaultTab.value = TabBarIconNameEnum.search;
    readSetting = ReadSetting()
      ..readDirection.value = ReadDirection.left2rightSinglePage
      ..showThumbnails.value = false;
    advancedSetting.inNoImageMode.value = true;
    wakelockPlusPlatformInstance = _Wake();
    await localConfigService.write(configKey: ConfigEnum.tapZoneGuideShown, value: 'true');
    bool closed = false;
    closeFixture = () async {
      await Get.delete<GalleryDownloadService>(force: true);
      await downloads.shutdown();
      await db.close();
      closed = true;
    };
    addTearDown(() async {
      if (!closed) {
        await closeFixture();
      }
      Get.reset();
      ehRequest = previousSite;
      localConfigService = previousConfig;
      galleryDownloadService = previousDownloads;
      readProgressService = previousProgress;
      preferenceSetting = previousPreferences;
      readSetting = previousReader;
      log = previousLog;
      wakelockPlusPlatformInstance = previousWake;
      styleSetting.actualLayout = previousLayout;
      advancedSetting.inNoImageMode.value = previousNoImage;
      quickSearchService = previousSearch;
      rightRouting = Routing();
      leftRouting = Routing();
    });
  });

  Future<void> checkRestoredNotification(
    WidgetTester tester, {
    required Size initial,
    required Size frame,
    required Size restored,
    required LayoutMode expected,
    LayoutMode fixed = LayoutMode.desktop,
    bool follow = true,
    LayoutMode landscape = LayoutMode.desktop,
    LayoutMode portrait = LayoutMode.mobileV2,
    Size? fullScreen,
  }) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = initial * 2;
    addTearDown(tester.view.reset);
    final previousStyle = styleSetting;
    styleSetting = StyleSetting()
      ..layout.value = fixed
      ..layoutFollowOrientation.value = follow
      ..landscapeLayout.value = landscape
      ..portraitLayout.value = portrait;
    addTearDown(() => styleSetting = previousStyle);
    preferenceSetting.defaultTab.value = TabBarIconNameEnum.history;
    preferenceSetting.launchInFullScreen.value = fullScreen != null;
    preferenceSetting.defaultDownloadTab.value = DownloadPageGalleryType.archive;
    await localConfigService.write(configKey: ConfigEnum.windowWidth, value: frame.width.toString());
    await localConfigService.write(configKey: ConfigEnum.windowHeight, value: frame.height.toString());
    await localConfigService.write(configKey: ConfigEnum.downloadPageBodyType, value: DownloadPageBodyType.list.index.toString());

    final oldWindow = windowService;
    final oldNotifications = macDownloadNotificationService;
    final oldToast = FToast().context;
    windowService = WindowService();
    final notifications = macDownloadNotificationService = MacDownloadNotificationService();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const window = MethodChannel('window_manager');
    const viewport = MethodChannel('jhentai/window');
    const screen = MethodChannel('screen_retriever');
    const channel = MacDownloadNotificationService.channel;
    final restoreSize = Completer<void>();
    final finishFullScreen = Completer<void>();
    var enteringFullScreen = false;
    Size? requestedFrame;
    var nativeViewport = restored;
    var pending = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'takeOpenRequest') {
        return null;
      }
      final result = pending;
      pending = false;
      return result;
    });
    messenger.setMockMethodCallHandler(window, (call) async {
      switch (call.method) {
        case 'isFullScreen':
        case 'isMaximized':
        case 'isMinimized':
          return false;
        case 'setFullScreen':
          enteringFullScreen = true;
        case 'setBounds' when call.arguments['width'] != null:
          requestedFrame = Size(call.arguments['width'], call.arguments['height']);
          await restoreSize.future;
        case 'getBounds':
          return {'x': 0.0, 'y': 0.0, 'width': restored.width, 'height': frame.height};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(viewport, (call) async {
      if (call.method != 'contentSize') {
        throw MissingPluginException(call.method);
      }
      if (enteringFullScreen) {
        await finishFullScreen.future;
      }
      return [nativeViewport.width, nativeViewport.height];
    });
    messenger.setMockMethodCallHandler(
        screen,
        (call) async => switch (call.method) {
              'getPrimaryDisplay' => {
                  'id': 1,
                  'size': {'width': 1280.0, 'height': 800.0}
                },
              'getAllDisplays' => {'displays': []},
              'getCursorScreenPoint' => {'x': 0.0, 'y': 0.0},
              _ => throw MissingPluginException(call.method),
            });
    addTearDown(() async {
      await notifications.dispose();
      windowService = oldWindow;
      macDownloadNotificationService = oldNotifications;
      FToast().context = oldToast;
      for (final mock in [window, screen, viewport, channel]) {
        messenger.setMockMethodCallHandler(mock, null);
      }
    });

    try {
      await windowService.doInitBean();
      await notifications.doInitBean();
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        navigatorObservers: [GetXRouterObserver(), FullScreenPageObserver()],
        initialRoute: Routes.home,
        getPages: Routes.pages,
      ));
      await _frames(tester);
      expect(notifications.hasBufferedOpenRequest, isTrue);
      final initialLayout = styleSetting.actualLayout;
      expect(requestedFrame, frame);
      restoreSize.complete();
      await _frames(tester);
      expect(windowService.windowManagerInited, isTrue);
      // AppKit has applied the bounds. The engine can deliver new view metrics later.
      if (initialLayout != expected) {
        expect(notifications.hasBufferedOpenRequest, isTrue);
        expect(find.byKey(const PageStorageKey('GalleryListDownloadBody')).hitTestable(), findsNothing);
      }
      tester.view.physicalSize = restored * 2;
      await _frames(tester);
      if (fullScreen != null) {
        expect(enteringFullScreen, isTrue);
        expect(notifications.hasBufferedOpenRequest, isTrue);
        expect(find.byKey(const PageStorageKey('GalleryListDownloadBody')).hitTestable(), findsNothing);
        nativeViewport = fullScreen;
        finishFullScreen.complete();
        await _frames(tester);
        expect(windowService.windowManagerInited, isTrue);
        if (fullScreen != restored) {
          expect(notifications.hasBufferedOpenRequest, isTrue);
        }
        tester.view.physicalSize = fullScreen * 2;
        await _frames(tester);
      }
      expect(styleSetting.actualLayout, expected);
      expect(notifications.hasBufferedOpenRequest, isFalse);
      expect(tester.widget<DownloadPageSegmentControl>(find.byType(DownloadPageSegmentControl)).galleryType, DownloadPageGalleryType.download);
      expect(find.byKey(const PageStorageKey('GalleryListDownloadBody')).hitTestable(), findsOneWidget);
      expect(find.byType(HistoryPage).hitTestable(), findsNothing);
      expect(preferenceSetting.defaultTab.value, TabBarIconNameEnum.history);
      expect(preferenceSetting.defaultDownloadTab.value, DownloadPageGalleryType.archive);

      await tester.tap(expected == LayoutMode.desktop ? find.byIcon(Icons.history_outlined).hitTestable() : find.byType(NavigationDestination).first);
      await _frames(tester);
      await messenger.handlePlatformMessage(channel.name, const StandardMethodCodec().encodeMethodCall(const MethodCall('openDownloads')), (_) {});
      await _frames(tester);
      expect(find.byType(HistoryPage).hitTestable(), findsOneWidget);
      expect(find.byKey(const PageStorageKey('GalleryListDownloadBody')), findsNothing);
    } finally {
      if (!finishFullScreen.isCompleted) {
        finishFullScreen.complete();
      }
      if (!restoreSize.isCompleted) {
        restoreSize.complete();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, closeFixture());
    }
  }

  testWidgets('a cold notification lands on the ordinary list after the Mac restores its narrow window', (tester) async {
    await checkRestoredNotification(tester,
        initial: const Size(1160, 690), frame: const Size(470, 690), restored: const Size(470, 658), expected: LayoutMode.mobileV2, follow: false);
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('a cold notification waits for a restored portrait window to enter full screen', (tester) async {
    await checkRestoredNotification(tester,
        initial: const Size(800, 600),
        frame: const Size(600, 760),
        restored: const Size(600, 728),
        fullScreen: const Size(1440, 900),
        expected: LayoutMode.desktop);
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('a declined full screen request opens downloads in the actual portrait viewport', (tester) async {
    await checkRestoredNotification(tester,
        initial: const Size(800, 600),
        frame: const Size(600, 760),
        restored: const Size(600, 728),
        fullScreen: const Size(600, 728),
        expected: LayoutMode.mobileV2);
  }, variant: mac, skip: !Platform.isMacOS);

  // Example AppKit frame / rendering-view measurements on a 2x Mac with a normal title bar.
  // The channel sends the measured content bounds; the application does not assume a title bar height.
  const nib = Size(800, 600);
  const mobile = LayoutMode.mobileV2, desktop = LayoutMode.desktop, tablet = LayoutMode.tabletV2;
  for (final (initial, frame, viewport, follow, fixed, landscape, portrait, expected) in const [
    (nib, Size(600, 760), Size(600, 728), true, desktop, desktop, mobile, mobile),
    (nib, Size(680, 820), Size(680, 788), true, desktop, desktop, mobile, mobile),
    (nib, Size(680, 820), Size(680, 788), false, tablet, desktop, mobile, tablet),
    (Size(470, 658), Size(1160, 690), Size(1160, 658), true, desktop, tablet, mobile, tablet),
    (Size(680, 788), Size(680, 700), Size(680, 668), true, desktop, desktop, mobile, desktop),
    (Size(680, 668), Size(680, 712), Size(680, 680), true, desktop, desktop, tablet, tablet),
    (nib, Size(599, 760), Size(599, 728), true, desktop, desktop, tablet, mobile),
    (nib, Size(599.5, 760), Size(600, 728), true, desktop, desktop, tablet, tablet),
    (nib, Size(600, 760), Size(600, 728), true, desktop, mobile, tablet, tablet),
  ]) {
    testWidgets('cold notification from $initial to $frame uses $expected with orientation following $follow', (tester) async {
      await checkRestoredNotification(tester,
          initial: initial, frame: frame, restored: viewport, expected: expected, follow: follow, fixed: fixed, landscape: landscape, portrait: portrait);
    }, variant: mac, skip: !Platform.isMacOS);
  }

  for (final leaveDownloads in [false, true]) {
    testWidgets('a replacement home shares the notification take and waits for its ordinary controller (leave tab: $leaveDownloads)', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1600, 1200);
      addTearDown(tester.view.reset);
      preferenceSetting.defaultTab.value = TabBarIconNameEnum.history;
      preferenceSetting.defaultDownloadTab.value = DownloadPageGalleryType.archive;
      final oldNotifications = macDownloadNotificationService;
      final oldToast = FToast().context;
      final notifications = macDownloadNotificationService = MacDownloadNotificationService();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MacDownloadNotificationService.channel;
      final releaseTake = Completer<void>();
      final config = localConfigService as _MemoryConfig;
      final releaseBody = config.holdRead(ConfigEnum.downloadPageBodyType);
      final releaseGroups = config.holdRead(ConfigEnum.displayGalleryGroups);
      await localConfigService.write(configKey: ConfigEnum.downloadPageBodyType, value: DownloadPageBodyType.list.index.toString());
      final generation = ValueNotifier(0);
      var takes = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'takeOpenRequest') {
          return null;
        }
        if (++takes > 1) {
          return false;
        }
        await releaseTake.future;
        return true;
      });
      addTearDown(() async {
        generation.dispose();
        await notifications.dispose();
        messenger.setMockMethodCallHandler(channel, null);
        macDownloadNotificationService = oldNotifications;
        FToast().context = oldToast;
      });
      try {
        await notifications.doInitBean();
        await tester.pumpWidget(GetMaterialApp(
          locale: const Locale('en', 'US'),
          translations: LocaleText(),
          navigatorObservers: [GetXRouterObserver(), FullScreenPageObserver()],
          initialRoute: Routes.home,
          getPages: [
            GetPage(
                name: Routes.home,
                page: () => ValueListenableBuilder<int>(valueListenable: generation, builder: (_, value, __) => HomePage(key: ValueKey(value)))),
            ...Routes.pages.where((p) => p.name != Routes.home),
          ],
        ));
        await _frames(tester);
        generation.value++;
        await _frames(tester);
        expect(takes, 1);
        releaseTake.complete();
        await _frames(tester);
        expect(notifications.hasBufferedOpenRequest, isTrue);
        final ordinary = find.byKey(const PageStorageKey('GalleryListDownloadBody')).hitTestable();
        expect(ordinary, findsNothing);
        if (leaveDownloads) {
          await tester.tap(find.byIcon(Icons.history_outlined).hitTestable());
        } else {
          tester.view.physicalSize = const Size(940, 1316);
        }
        await _frames(tester);
        releaseBody.complete();
        await _frames(tester);
        if (!leaveDownloads) {
          expect(ordinary, findsOneWidget);
          expect(notifications.hasBufferedOpenRequest, isTrue);
        }
        releaseGroups.complete();
        await _frames(tester);
        expect(notifications.hasBufferedOpenRequest, isFalse);
        expect(ordinary, leaveDownloads ? findsNothing : findsOneWidget);
        expect(find.byType(HistoryPage).hitTestable(), leaveDownloads ? findsOneWidget : findsNothing);
      } finally {
        if (!releaseTake.isCompleted) {
          releaseTake.complete();
        }
        if (!releaseBody.isCompleted) {
          releaseBody.complete();
        }
        if (!releaseGroups.isCompleted) {
          releaseGroups.complete();
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, closeFixture());
      }
    }, variant: mac, skip: !Platform.isMacOS);
  }

  for (final width in [470.0, 1160.0]) {
    testWidgets('a notification preserves a later download menu search at ${width}px', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 658);
      addTearDown(tester.view.reset);
      preferenceSetting.defaultTab.value = TabBarIconNameEnum.history;
      preferenceSetting.defaultDownloadTab.value = DownloadPageGalleryType.archive;
      final config = localConfigService as _MemoryConfig;
      await config.write(configKey: ConfigEnum.downloadPageBodyType, value: DownloadPageBodyType.list.index.toString());
      final groups = config.holdRead(ConfigEnum.displayGalleryGroups);
      final previous = macDownloadNotificationService;
      final oldToast = FToast().context;
      final notifications = macDownloadNotificationService = MacDownloadNotificationService();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MacDownloadNotificationService.channel;
      final ids = <String>{};
      var pending = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'takeOpenRequest') {
          return null;
        }
        final take = pending;
        pending = false;
        return take;
      });
      Future<void> click(String id) async {
        if (ids.add(id)) {
          pending = true;
        }
        await messenger.handlePlatformMessage(channel.name, const StandardMethodCodec().encodeMethodCall(const MethodCall('openDownloads')), (_) {});
        await _frames(tester);
      }

      addTearDown(() async {
        await notifications.dispose();
        macDownloadNotificationService = previous;
        FToast().context = oldToast;
        messenger.setMockMethodCallHandler(channel, null);
      });
      try {
        await notifications.doInitBean();
        await tester.pumpWidget(GetMaterialApp(
          locale: const Locale('en', 'US'),
          translations: LocaleText(),
          navigatorObservers: [GetXRouterObserver(), FullScreenPageObserver()],
          initialRoute: Routes.home,
          getPages: Routes.pages,
        ));
        await _frames(tester);
        final search = find.byType(DownloadSearchPage).hitTestable();
        if (width < 600) {
          toRoute(Routes.downloadSearch);
        } else {
          const gallery = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
          final details = EHSpiderParser.detailPage2GalleryAndDetailAndApikey(Headers(), detailPageHtml(gallery));
          toRoute(Routes.details, arguments: DetailsPageArgument(galleryUrl: gallery, detailsPageInfo: details), offAllBefore: false);
        }
        await _frames(tester);
        expect(width < 600 ? search : find.byType(DetailsPage).hitTestable(), findsOneWidget);
        unawaited(Get.dialog<void>(const AlertDialog()));
        await _frames(tester);
        expect(find.byType(AlertDialog), findsOneWidget);

        final list = find.byKey(const PageStorageKey('GalleryListDownloadBody'));
        await click('first');
        expect(find.byType(AlertDialog), findsNothing);
        expect(list.hitTestable(), findsOneWidget);
        await click('second');
        expect(notifications.openRequestRevision, 2);

        await tester.tap(find.descendant(of: list, matching: find.byWidgetPredicate((w) => w is PopupMenuButton)).hitTestable());
        await _frames(tester);
        await tester.tap(find.descendant(of: find.byWidgetPredicate((w) => w is PopupMenuItem), matching: find.text('search'.tr)).hitTestable());
        await _frames(tester);
        final chosenSearch = tester.element(search);
        if (width < 600) {
          groups.complete();
          await _frames(tester);
          expect(tester.element(search), same(chosenSearch));
        }
        await click('second');
        expect(tester.element(search), same(chosenSearch));
        expect(notifications.openRequestRevision, 2);

        // On the wide window this fresh click must return from the nested search with the database still held.
        await click('third');
        expect(notifications.openRequestRevision, 3);
        expect(search, findsNothing);
        expect(list.hitTestable(), findsOneWidget);
        await tester.tap(find.descendant(of: find.byType(DownloadPageSegmentControl), matching: find.text('archive'.tr)).hitTestable());
        await _frames(tester);
        if (!groups.isCompleted) {
          groups.complete();
        }
        await click('third');
        expect(find.byKey(const PageStorageKey('ArchiveListDownloadBody')).hitTestable(), findsOneWidget);
        expect(notifications.hasBufferedOpenRequest, isFalse);
      } finally {
        if (!groups.isCompleted) {
          groups.complete();
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, closeFixture());
      }
    }, variant: mac, skip: !Platform.isMacOS);
  }

  for (final width in [420.0, 1240.0]) {
    testWidgets('a buffered notification opens ordinary downloads after unlock and from a live archive tab at ${width}px', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 760);
      addTearDown(tester.view.reset);
      preferenceSetting.defaultDownloadTab.value = DownloadPageGalleryType.archive;
      final savedNotifications = macDownloadNotificationService;
      final savedToastContext = FToast().context;
      final notifications = macDownloadNotificationService = MacDownloadNotificationService();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MacDownloadNotificationService.channel;
      var pending = true;
      var pulls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'takeOpenRequest') {
          return null;
        }
        pulls++;
        final result = pending;
        pending = false;
        return result;
      });
      addTearDown(() async {
        await notifications.dispose();
        macDownloadNotificationService = savedNotifications;
        FToast().context = savedToastContext;
        messenger.setMockMethodCallHandler(channel, null);
      });
      await notifications.doInitBean();
      final segment = find.byType(DownloadPageSegmentControl);
      final ordinaryGrid = find.byKey(const PageStorageKey('GalleryGridDownloadBody')).hitTestable();
      DownloadPageGalleryType activeType() => tester.widget<DownloadPageSegmentControl>(segment).galleryType;
      Future<void> sendOpenSignal() => messenger.handlePlatformMessage(
            channel.name,
            const StandardMethodCodec().encodeMethodCall(const MethodCall('openDownloads')),
            (_) {},
          );

      try {
        await tester.pumpWidget(GetMaterialApp(
          locale: const Locale('en', 'US'),
          translations: LocaleText(),
          navigatorObservers: [GetXRouterObserver(), FullScreenPageObserver()],
          initialRoute: Routes.lock,
          getPages: [
            ...Routes.pages.where((page) => page.name != Routes.lock),
            GetPage(name: Routes.lock, page: () => const Scaffold()),
          ],
        ));
        await _frames(tester);
        expect(pulls, 0);
        expect(segment, findsNothing);

        unawaited(Get.offNamed<void>(Routes.home));
        await _frames(tester);
        expect(styleSetting.actualLayout, width < 600 ? LayoutMode.mobileV2 : LayoutMode.desktop);
        expect(activeType(), DownloadPageGalleryType.download);
        expect(ordinaryGrid, findsOneWidget);
        expect(preferenceSetting.defaultDownloadTab.value, DownloadPageGalleryType.archive);

        void selectArchive() =>
            DownloadPageBodyTypeChangeNotification(galleryType: DownloadPageGalleryType.archive).dispatch(tester.element(segment));
        selectArchive();
        await _frames(tester);
        expect(activeType(), DownloadPageGalleryType.archive);
        if (width < 600) {
          MobileLayoutPageV2State.scaffoldKey.currentState!.openDrawer();
          await _frames(tester);
          expect(MobileLayoutPageV2State.scaffoldKey.currentState!.isDrawerOpen, isTrue);
        }
        pending = true;
        await sendOpenSignal();
        await _frames(tester);
        expect(activeType(), DownloadPageGalleryType.download);
        expect(ordinaryGrid, findsOneWidget);

        selectArchive();
        await _frames(tester);
        await sendOpenSignal();
        await _frames(tester);
        expect(activeType(), DownloadPageGalleryType.archive);

        unawaited(Get.toNamed<void>(Routes.download));
        await _frames(tester);
        expect(Get.currentRoute, Routes.download);
        pending = true;
        await sendOpenSignal();
        await _frames(tester);
        expect(Get.currentRoute, Routes.home);
        expect(ordinaryGrid, findsOneWidget);

        selectArchive();
        if (width >= 600) {
          toRoute(Routes.comment, arguments: <GalleryComment>[], offAllBefore: false);
          await _frames(tester);
          expect(find.byType(CommentPage), findsOneWidget);
        }
        unawaited(Get.toNamed<void>(Routes.lock));
        await _frames(tester);
        tester.view.physicalSize = Size(width < 600 ? 1160 : 470, 760);
        pending = true;
        await sendOpenSignal();
        await _frames(tester);
        expect(Get.currentRoute, Routes.lock);
        expect(ordinaryGrid, findsNothing);
        Get.back<void>();
        await _frames(tester);
        expect(Get.currentRoute, Routes.home);
        expect(ordinaryGrid, findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(closeFixture);
      }
    }, variant: mac, skip: !Platform.isMacOS);
  }

  for (final desktop in [true, false]) {
    testWidgets('search and an original comment retain their routes in ${desktop ? "desktop columns" : "a narrow Mac window"}', (tester) async {
      await _mount(tester, desktop: desktop);
      site.pages = 45;
      final link = imageLink(24, isEH: !desktop);
      final input = desktop ? find.byKey(const ValueKey('macos-search-input')) : find.byType(TextField).first;
      await tester.enterText(input, link.url);
      await _frames(tester);
      await tester.tap(desktop ? find.byKey(const ValueKey('macos-search-open-url')) : find.text('openGallery'.tr));
      await _frames(tester);
      _expectReader(tester, 24, ReadMode.online);
      expect(site.detailGroups, [0, 1]);
      final state = Get.find<ReadPageLogic>().state;
      expect(state.readPageInfo.pageCount, 45);
      expect(state.readPageInfo.galleryUrl, GalleryUrl(isEH: true, gid: link.gid, token: galleryToken).url);
      expect(state.thumbnailsCountPerPage, 20);
      expect(state.thumbnails[0]!.href, imageLink(1).url);
      expect(state.thumbnails[23]!.href, imageLink(24).url);
      expect(state.thumbnails[39]!.href, imageLink(40).url);
      expect(state.thumbnails[40], isNull);
      await _back(tester, Routes.read);
      expect(find.byType(DetailsPage), findsOneWidget);
      expect(DetailsPageLogic.current!.state.galleryUrl.url, GalleryUrl(isEH: link.isEH, gid: link.gid, token: galleryToken).url);
      final firstDetails = DetailsPageLogic.current;

      final commentLink = imageLink(2);
      final comment = GalleryComment(
          id: 1,
          username: 'Reader',
          score: '0',
          scoreDetails: [],
          content: html.parseFragment('<div><a href="${commentLink.url}">Open study</a></div>').children.single,
          time: '2026-01-01 00:00',
          fromMe: false,
          votedUp: false,
          votedDown: false);
      toRoute(Routes.comment, arguments: [comment], offAllBefore: false);
      await _frames(tester);
      final originalComment = tester.element(find.byType(CommentPage));
      await tester.tap(find.text('Open study', findRichText: true));
      await _frames(tester);
      _expectReader(tester, 2, ReadMode.online);
      expect(site.detailGroups, [0, 1, 0]);
      await _back(tester, Routes.read);
      expect(DetailsPageLogic.current, isNot(same(firstDetails)));
      await _back(tester, Routes.details);
      expect(tester.element(find.byType(CommentPage)), same(originalComment));
      await _back(tester, Routes.comment);
      expect(DetailsPageLogic.current, same(firstDetails));
      await _back(tester, Routes.details);
      expect(tester.widget<TextField>(input).controller!.text, link.url);
      expect(find.byType(GalleryImagePage), findsNothing);
      expect(tester.takeException(), isNull);
    }, variant: mac, skip: !Platform.isMacOS);
  }

  testWidgets('the thumbnail browser reuses a resolved link group and opens its original page after prepending', (tester) async {
    await _mount(tester, desktop: true);
    site.pages = 45;
    openGalleryImageLink(imageLink(24));
    await _frames(tester);
    _expectReader(tester, 24, ReadMode.online);
    final resolved = Get.find<ReadPageLogic>().state.thumbnails[23];
    expect(resolved?.href, imageLink(24).url);
    await _back(tester, Routes.read);
    final shortCopy = _download(3);
    galleryDownloadService.galleryDownloadInfos[42] = shortCopy;

    await tester.tap(find.descendant(of: find.byType(DetailsPage), matching: find.byType(PopupMenuButton<int>)));
    await _frames(tester);
    await tester.tap(find.text('jump'.tr));
    await _frames(tester);
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '2');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _frames(tester);
    expect(site.detailGroups, [0, 1]);
    final tile = find.byKey(const ValueKey(23));
    final before = tester.getTopLeft(tile);
    await tester.tap(find.text('previousThumbnailGroup'.tr));
    await _frames(tester);
    expect(tester.getTopLeft(tile), before);
    expect(shortCopy.imagesRetained, isTrue);
    galleryDownloadService.galleryDownloadInfos[42] = _download(3);
    await tester.tap(tile);
    await _frames(tester);
    _expectReader(tester, 24, ReadMode.online);
    expect(Get.find<ReadPageLogic>().state.thumbnails[23], same(resolved));
    expect(site.detailGroups, [0, 1]);
    await _back(tester, Routes.read);
    expect(tester.getTopLeft(tile), before);
    await _back(tester, Routes.thumbnails);
    expect(find.byType(DetailsPage), findsOneWidget);
    await _back(tester, Routes.details);
    expect(shortCopy.imagesRetained, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpOperation(tester, closeFixture());
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('cover preference restores and keyboard preview stays available alongside resume', (tester) async {
    await _mount(tester);
    const gallery = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
    final details = EHSpiderParser.detailPage2GalleryAndDetailAndApikey(Headers(), detailPageHtml(gallery));
    toRoute(Routes.details, arguments: DetailsPageArgument(galleryUrl: gallery, detailsPageInfo: details));
    await _frames(tester);
    await tester.tap(find.byTooltip('previewCover'.tr));
    await _frames(tester);
    expect(find.byType(SingleImagePage), findsOneWidget);
    await _back(tester, Routes.singleImagePage);

    toRoute(Routes.settingPreference);
    await _frames(tester);
    final toggle = find.text('readFromCover'.tr, skipOffstage: false);
    await tester.scrollUntilVisible(toggle, 250, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(toggle);
    await _frames(tester);
    expect(toggle.hitTestable(), findsOneWidget);
    await tester.tap(toggle);
    await _frames(tester);
    final restored = PreferenceSetting();
    await restored.initBean();
    expect(restored.readFromCover.value, isTrue);
    expect((PreferenceSetting()..applyBeanConfig('{}')).readFromCover.value, isFalse);
    await _back(tester, Routes.settingPreference);
    final preview = find.byTooltip('previewCover'.tr);
    Focus.of(tester.element(find.descendant(of: preview, matching: find.byIcon(Icons.zoom_in)))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _frames(tester);
    expect(find.byType(SingleImagePage), findsOneWidget);
    await _back(tester, Routes.singleImagePage);

    await readProgressService.updateReadProgress('42', 3);
    await tester.tap(find.byTooltip('read'.tr));
    await _frames(tester);
    _expectReader(tester, 4, ReadMode.online);
    await _back(tester, Routes.read);

    details.galleryDetails.pageCount = 0;
    DetailsPageLogic.current!.update([DetailsPageLogic.pageCountId]);
    await tester.pump();
    await tester.tap(find.byTooltip('read'.tr), warnIfMissed: false);
    await _frames(tester);
    expect(find.byType(ReadPage), findsNothing);
    expect(find.byTooltip('previewCover'.tr), findsOneWidget);
    await _back(tester, Routes.details);
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('a slow or repeated cover press cannot cover a preview or a different route', (tester) async {
    await _mount(tester, desktop: true);
    preferenceSetting.readFromCover.value = true;
    const gallery = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
    final info = EHSpiderParser.detailPage2GalleryAndDetailAndApikey(Headers(), detailPageHtml(gallery));
    toRoute(Routes.details, arguments: DetailsPageArgument(galleryUrl: gallery, detailsPageInfo: info), offAllBefore: false);
    await _frames(tester);
    final config = localConfigService as _MemoryConfig;
    final first = config.holdProgress();
    await tester.tap(find.byTooltip('read'.tr));
    await tester.pump();
    await tester.tap(find.byTooltip('previewCover'.tr));
    await _frames(tester);
    expect(find.byType(SingleImagePage), findsOneWidget);
    await _back(tester, Routes.singleImagePage);
    first.complete();
    await _frames(tester);
    expect(find.byType(DetailsPage), findsOneWidget);
    expect(find.byType(ReadPage), findsNothing);

    final second = config.holdProgress();
    await tester.tap(find.byTooltip('read'.tr));
    await tester.tap(find.byTooltip('read'.tr));
    await _frames(tester);
    _expectReader(tester, 1, ReadMode.online);
    await _back(tester, Routes.read);
    second.complete();
    await _frames(tester);
    expect(find.byType(ReadPage), findsNothing);

    final covered = config.holdProgress();
    await tester.tap(find.byTooltip('read'.tr));
    Get.dialog<void>(const AlertDialog(content: Text('Root dialog')));
    await _frames(tester);
    expect(find.text('Root dialog'), findsOneWidget);
    Get.back<void>();
    await _frames(tester);
    covered.complete();
    await _frames(tester);
    expect(find.byType(DetailsPage), findsOneWidget);
    expect(find.byType(ReadPage), findsNothing);

    final last = config.holdProgress();
    await tester.tap(find.byTooltip('read'.tr));
    await _back(tester, Routes.details);
    last.complete();
    await _frames(tester);
    expect(rightRouting.current, Routes.blank);
    expect(find.byType(ReadPage), findsNothing);
  }, variant: mac, skip: !Platform.isMacOS);

  Future<void> withDatabaseClock(WidgetTester tester, Future<void> Function() run) async {
    try {
      await run();
    } finally {
      // These cases use Drift inside the widget clock. Drain it before Flutter disposes that clock.
      await pumpOperation(tester, closeFixture());
    }
  }

  Future<void> searchDownloads(WidgetTester tester) async {
    await _mount(tester);
    tester.view.physicalSize = const Size(490, 760);
    await _frames(tester);
    toRoute(Routes.downloadSearch);
    await _frames(tester);
    await tester.enterText(find.byType(TextField), 'Downloaded');
    await pumpUntil(tester, () => find.text('Downloaded study').evaluate().isNotEmpty);
  }

  testWidgets(
      'a downloaded search result resumes from the raw stored index of the selected copy',
      (tester) => withDatabaseClock(tester, () async {
            final download = galleryDownloadService.galleryDownloadInfos[42] = _download(3);
            localConfigService = LocalConfigService();
            await pumpOperation(tester, localConfigService.write(configKey: ConfigEnum.tapZoneGuideShown, value: 'true'));
            await searchDownloads(tester);
            for (final (raw, page) in [(null, 1), ('0', 1), ('1', 2), ('2', 3), ('99', 1), ('0x2', 1), ('bad', 1)]) {
              if (raw != null) {
                await pumpOperation(tester, localConfigService.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: '42', value: raw));
              }
              await tester.tap(find.text('Downloaded study'));
              await pumpUntil(tester, () => find.byType(ReadPage).evaluate().isNotEmpty);
              await _frames(tester);
              _expectReader(tester, page, ReadMode.downloaded);
              expect(Get.find<ReadPageLogic>().state.currentDownload, same(download));
              await _back(tester, Routes.read);
            }
          }),
      variant: mac,
      skip: !Platform.isMacOS);

  testWidgets('download search binds a pending click to its route, task and latest selection', (tester) async {
    galleryDownloadService.galleryDownloadInfos[42] = _download(3);
    galleryDownloadService.galleryDownloadInfos[43] = _download(2, gid: 43, title: 'Downloaded second');
    await searchDownloads(tester);
    final config = localConfigService as _MemoryConfig;
    Future<Completer<void>> holdTap(String title) async {
      final pending = config.holdProgress();
      await tester.tap(find.text(title));
      await tester.pump();
      expect(config._gate, isNull);
      return pending;
    }

    final covered = await holdTap('Downloaded study');
    toRoute(Routes.singleImagePage, arguments: GalleryImage(url: 'https://example.invalid/cover'), offAllBefore: false);
    await _frames(tester);
    await _back(tester, Routes.singleImagePage);
    covered.complete();
    await _frames(tester);
    expect(find.byType(ReadPage), findsNothing);

    final older = await holdTap('Downloaded study');
    final latest = await holdTap('Downloaded second');
    older.complete();
    await _frames(tester);
    expect(find.byType(ReadPage), findsNothing);
    latest.complete();
    await _frames(tester);
    _expectReader(tester, 1, ReadMode.downloaded, gid: 43);
    await _back(tester, Routes.read);

    final replaced = await holdTap('Downloaded study');
    galleryDownloadService.galleryDownloadInfos[42] = _download(2);
    replaced.complete();
    await _frames(tester);
    expect(find.byType(ReadPage), findsNothing);
    await tester.tap(find.text('Downloaded study')); // The displayed result still belongs to the removed task.
    await _frames(tester);
    expect(find.byType(ReadPage), findsNothing);
  }, variant: mac, skip: !Platform.isMacOS);

  for (final isEH in [true, false]) {
    testWidgets(
        'a copied downloaded page reopens through paste on ${isEH ? "EH" : "EX"}',
        (tester) => withDatabaseClock(tester, () async {
              String? clipboard;
              final messenger = tester.binding.defaultBinaryMessenger;
              messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
                if (call.method == 'Clipboard.setData') {
                  clipboard = call.arguments['text'] as String;
                }
                if (call.method == 'Clipboard.getData') {
                  return {'text': clipboard};
                }
                return null;
              });
              addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
              await _mount(tester, desktop: true);
              final link = imageLink(3, isEH: isEH);
              galleryDownloadService.galleryDownloadInfos[42] = _download(3, isEH: isEH)..evictImages();
              openGalleryImageLink(link);
              await pumpUntil(tester, () => find.byType(ReadPage).evaluate().isNotEmpty);
              await _frames(tester);
              final state = Get.find<ReadPageLogic>().state;
              expect(state.images[2]!.imageHash, imageHash(3));
              expect(state.thumbnails[2], isNull);
              final image = state.images[2]!;
              for (final bad in [null, 'bad', imageKey(3), '${imageKey(3)}${'z' * 30}']) {
                image.imageHash = bad;
                expect(state.originalPageUrl(2), isNull);
              }
              final hrefs = state.currentDownload!.imageHrefs;
              hrefs[2] = GalleryThumbnail(href: imageLink(2, isEH: isEH).url, isLarge: true, thumbUrl: '');
              expect(state.originalPageUrl(2), isNull);
              hrefs[2] = hrefs[2]!.copyWith(href: link.url.replaceFirst(imageKey(3), 'zzzzzzzzzz'));
              expect(state.originalPageUrl(2), isNull);
              hrefs[2] = hrefs[2]!.copyWith(href: Uri.parse(link.url).path);
              image.imageHash = imageHash(1);
              expect(state.originalPageUrl(2)?.url, link.url);
              hrefs[2] = null;
              image.imageHash = imageHash(3);
              final gesture = await tester.startGesture(tester.getCenter(find.byType(ReadPage)), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
              await gesture.up();
              await _frames(tester);
              await tester.tap(find.text('copyEHPageUrl'.tr));
              await _frames(tester);
              expect(clipboard, link.url);
              await _back(tester, Routes.read);
              await _back(tester, Routes.details);

              final input = find.byKey(const ValueKey('macos-search-input'));
              await tester.tap(input);
              await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
              await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
              await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
              await _frames(tester);
              expect(tester.widget<TextField>(input).controller!.text, link.url);
              await tester.tap(find.byKey(const ValueKey('macos-search-open-url')));
              await pumpUntil(tester, () => find.byType(ReadPage).evaluate().isNotEmpty);
              await _frames(tester);
              _expectReader(tester, 3, ReadMode.downloaded);
              expect(site.imageRequests.last, link.url);
              await _back(tester, Routes.read);
              await _back(tester, Routes.details);
            }),
        variant: mac,
        skip: !Platform.isMacOS);
  }

  testWidgets('sparse groups retain their original pages across search, the reader and detail pagination', (tester) async {
    site.detailOverride = (gallery, group) =>
        detailPageHtml(gallery, pages: 45, group: group, groupEnds: [12, 34, 45], visiblePages: {1, 2, 4, 9, 12, 13, 20, 25, 34, 35, 45})
            .replaceFirst(imageLink(4).url, 'broken-href')
            .replaceFirst('https://example.invalid/t-4.png', '/t-4.png');
    await _mount(tester, desktop: true);
    await tester.enterText(find.byKey(const ValueKey('macos-search-input')), imageLink(9).url);
    await _frames(tester);
    await tester.tap(find.byKey(const ValueKey('macos-search-open-url')));
    await _frames(tester);
    _expectReader(tester, 9, ReadMode.online);
    final reader = Get.find<ReadPageLogic>()..executor.rate = null;
    final state = reader.state;
    expect(site.detailGroups, [0]);
    expect(state.thumbnails[8]!.href, imageLink(9).url);
    expect(state.thumbnails[2], isNull);
    expect(state.thumbnails[3], isNull);
    reader.jump2ImageIndex(2);
    await pumpUntil(tester, () => state.parseImageHrefsStates[2] == LoadingState.error);
    expect(state.images[2], isNull);
    expect(site.detailGroups, [0]);

    // The size of group zero predicts group 2 for P25. Its advertised range directs us back to group 1.
    reader.jump2ImageIndex(24);
    await pumpUntil(tester, () => state.images[24] != null);
    expect(state.thumbnails[24]!.href, imageLink(25).url);
    expect(state.thumbnails[19]!.href, imageLink(20).url);
    expect(state.thumbnails[20], isNull);
    expect(site.detailGroups, unorderedEquals([0, 1, 2]));
    final requests = List.of(site.detailGroups);
    await _back(tester, Routes.read);
    final detail = DetailsPageLogic.current!;
    await detail.loadMoreThumbnails();
    expect(detail.state.additionalThumbnails.map((entry) => entry.imageIndex), containsAll([12, 19, 24, 33]));
    expect(site.detailGroups, requests);
    await _back(tester, Routes.details);
  }, variant: mac, skip: !Platform.isMacOS);

  for (final (before, after, page, groups) in [
    ([20, 40, 60, 80, 100, 120], [40, 80, 120], 30, [0, 1, 0]),
    ([40, 80, 120], [20, 40, 60, 80, 100, 120], 50, [0, 1, 2]),
    ([20, 40, 60, 80, 100, 120], [21, 42, 63, 84, 105, 120], 21, [0, 1, 0]),
  ]) {
    testWidgets(
      'details resume P$page when the site changes groups from ${before.first} to ${after.first}',
      (tester) => withDatabaseClock(tester, () async {
        const gallery = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
        final previousSize = SiteSetting.thumbnailsCountPerPage.value;
        addTearDown(() => SiteSetting.thumbnailsCountPerPage.value = previousSize);
        SiteSetting.thumbnailsCountPerPage.value = before.first;
        var ends = before;
        site.detailOverride = (gallery, group) => detailPageHtml(gallery, pages: 120, group: group, groupEnds: ends);
        await _mount(tester, desktop: true);
        await localConfigService.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: '42', value: '${page - 1}');
        toRoute(Routes.details, arguments: const DetailsPageArgument(galleryUrl: gallery));
        final resume = find.text('P$page');
        await pumpUntil(tester, () => resume.evaluate().isNotEmpty);
        await _frames(tester);
        await tester.ensureVisible(resume);
        final detail = DetailsPageLogic.current!.state.galleryDetails!;
        final first = detail.thumbnailGroup(0)!.imageAt(0)!;
        ends = after;
        SiteSetting.thumbnailsCountPerPage.value = after.first;
        await tester.tap(resume);
        await pumpUntil(tester, () => find.byType(ReadPage).evaluate().isNotEmpty);
        final reader = Get.find<ReadPageLogic>()..executor.rate = null;
        await pumpUntil(tester, () => reader.state.images[page - 1] != null);
        _expectReader(tester, page, ReadMode.online);
        for (final original in [page - 1, page, page + 1]) {
          reader.jump2ImageIndex(original - 1);
          await pumpUntil(tester, () => reader.state.images[original - 1] != null);
          expect(reader.state.images[original - 1]!.url, endsWith('/image-$original.png'));
          expect(reader.state.thumbnails[original - 1]!.href, imageLink(original).url);
          expect(site.imageRequests.where((href) => href == imageLink(original).url), hasLength(1));
        }
        expect(site.detailGroups, groups);
        expect(site.detailCacheReads, [true, true, false]);
        // Changing group bounds preserves confirmed links, including ones outside the newly fetched groups.
        expect(detail.thumbnailGroups.loadedImages.firstWhere((image) => image.imageIndex == 0).thumbnail, first);
        await _back(tester, Routes.read);
        await _back(tester, Routes.details);
      }),
      variant: mac,
      skip: !Platform.isMacOS,
    );
  }

  testWidgets(
    'the visible parse retry follows a new layout and can retry a page still absent from that layout',
    (tester) => withDatabaseClock(tester, () async {
      const gallery = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
      var ends = [40, 80, 120];
      var present = {for (var page = 1; page <= 40; page++) if (page != 30) page};
      site.detailOverride = (gallery, group) => detailPageHtml(gallery, pages: 120, group: group, groupEnds: ends, visiblePages: present);
      await _mount(tester, desktop: true);
      await localConfigService.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: '42', value: '29');
      toRoute(Routes.details, arguments: const DetailsPageArgument(galleryUrl: gallery));
      final resume = find.text('P30');
      await pumpUntil(tester, () => resume.evaluate().isNotEmpty);
      await _frames(tester);
      await tester.ensureVisible(resume);
      ends = [20, 40, 60, 80, 100, 120];
      await tester.tap(resume);
      await pumpUntil(tester, () => find.byType(ReadPage).evaluate().isNotEmpty);
      final reader = Get.find<ReadPageLogic>()..executor.rate = null;
      final error = find.text('parsePageFailed'.tr).hitTestable();
      await pumpUntil(tester, () => error.evaluate().isNotEmpty);
      expect(site.detailGroups, [0]);
      final known = reader.state.thumbnails[8];
      expect(known?.href, imageLink(9).url);

      await tester.tap(error);
      await pumpUntil(tester, () => site.detailGroups.length == 3 && error.evaluate().isNotEmpty);
      expect(site.detailGroups, [0, 0, 1]);
      expect(site.imageRequests, isNot(contains(imageLink(30).url)));
      expect(reader.state.thumbnails[8]?.href, known?.href);
      expect(reader.state.images[29], isNull);
      _expectReader(tester, 30, ReadMode.online);

      present = {...present, 30};
      await tester.tap(error);
      await pumpUntil(tester, () => reader.state.images[29] != null);
      expect(site.detailGroups, [0, 0, 1, 1]);
      expect(site.detailCacheReads, [true, false, false, false]);
      expect(reader.state.images[29]!.url, endsWith('/image-30.png'));
      expect(site.imageRequests.where((href) => href == imageLink(30).url), hasLength(1));
      await _back(tester, Routes.read);
      await _back(tester, Routes.details);
    }),
    variant: mac,
    skip: !Platform.isMacOS,
  );

  testWidgets(
      'cover and read label use the actual copy length and strictly stored original index',
      (tester) => withDatabaseClock(tester, () async {
            await _mount(tester);
            localConfigService = LocalConfigService();
            await pumpOperation(tester, localConfigService.write(configKey: ConfigEnum.tapZoneGuideShown, value: 'true'));
            preferenceSetting.readFromCover.value = true;
            galleryDownloadService.galleryDownloadInfos[42] = _download(3);
            const gallery = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
            final info = EHSpiderParser.detailPage2GalleryAndDetailAndApikey(Headers(), detailPageHtml(gallery, pages: 5));
            toRoute(Routes.details, arguments: DetailsPageArgument(galleryUrl: gallery, detailsPageInfo: info));
            await _frames(tester);
            final owner = DetailsPageLogic.current!;
            for (final (saved, actual) in [(null, 1), ('99', 1), ('0x2', 1), ('-1', 1), ('2', 3)]) {
              if (saved != null) {
                await pumpOperation(tester, localConfigService.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: '42', value: saved));
              } else {
                expect(await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: '42')), isNull);
              }
              owner.update([DetailsPageLogic.readButtonId]);
              await _frames(tester);
              expect(find.text(actual == 1 ? 'read'.tr : 'P3'), findsOneWidget);
              expect(find.text('P100'), findsNothing);
              await tester.tap(find.byTooltip('read'.tr));
              await pumpUntil(tester, () => find.byType(ReadPage).evaluate().isNotEmpty);
              await _frames(tester);
              _expectReader(tester, actual, ReadMode.downloaded);
              await _back(tester, Routes.read);
            }
            readSetting.useThirdPartyViewer.value = true;
            readSetting.thirdPartyViewerPath.value = '/fixture/viewer';
            final fifth = find.byWidgetPredicate((widget) => widget is EHThumbnail && widget.thumbnail.href == imageLink(5).url);
            await Scrollable.ensureVisible(tester.element(fifth), alignment: 0.5);
            await _frames(tester);
            expect(fifth.hitTestable(), findsOneWidget);
            await tester.tap(fifth);
            await _frames(tester);
            _expectReader(tester, 5, ReadMode.online);
            await _back(tester, Routes.read);
            await _back(tester, Routes.details);
          }),
      variant: mac,
      skip: !Platform.isMacOS);

  testWidgets('the clipboard prompt opens the link and keeps the Mac search pane', (tester) async {
    final link = imageLink(2);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => call.method == 'Clipboard.getData' ? {'text': link.url} : null);
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _mount(tester, desktop: true, homePage: true);
    final search = tester.element(find.byKey(const ValueKey('macos-search-input')));
    await tester.tap(find.byType(SnackBarAction));
    await _frames(tester);
    _expectReader(tester, 2, ReadMode.online);
    expect(site.detailGroups, [0]);
    await _back(tester, Routes.read);
    expect(find.byType(DetailsPage), findsOneWidget);
    await _back(tester, Routes.details);
    expect(rightRouting.current, Routes.blank);
    expect(tester.element(find.byKey(const ValueKey('macos-search-input'))), same(search));
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('a desktop launch argument opens the requested last page above the real detail', (tester) async {
    final previous = launchArguments;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await installGalleryLinks();
    launchArguments = ['--gallery', imageLink(5).url];
    addTearDown(() => launchArguments = previous);
    await _mount(tester, desktop: true, homePage: true);
    _expectReader(tester, 5, ReadMode.online);
    expect(await sendGalleryLinks([systemGalleryLink(42)]), isTrue);
    await _frames(tester);
    _expectReader(tester, 5, ReadMode.online);
    expect(macGalleryLinks.hasPending, isTrue);
    await _back(tester, Routes.read);
    expect(macGalleryLinks.hasPending, isFalse);
    expect(site.detailGroups, [0]);
    expect(DetailsPageLogic.current!.mainTitleText, 'Study 42');
    await _back(tester, Routes.details);
    expect(rightRouting.current, Routes.blank);
    expect(find.byKey(const ValueKey('macos-search-input')), findsOneWidget);
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('cancelled and superseded relays cannot navigate, retry belongs to the visible link', (tester) async {
    await _mount(tester, desktop: true);
    final a = imageLink(2);
    final b = imageLink(4, gid: 93);
    final slow = Completer<void>();
    site.holdImage[a.url] = slow;
    openGalleryImageLink(a);
    openGalleryImageLink(a);
    await _frames(tester);
    expect(site.imageRequests, [a.url]);
    openGalleryImageLink(b);
    await _frames(tester);
    _expectReader(tester, 4, ReadMode.online, gid: 93);
    slow.complete();
    await _frames(tester);
    expect(site.detailGids, [93]);
    await _back(tester, Routes.read);
    await _back(tester, Routes.details);
    expect(rightRouting.current, Routes.blank);

    final waiting = Completer<void>();
    site.holdDetail = waiting;
    openGalleryImageLink(a);
    await _frames(tester);
    await _back(tester, Routes.imagePage);
    waiting.complete();
    await _frames(tester);
    expect(find.byType(ReadPage), findsNothing);
    expect(rightRouting.current, Routes.blank);

    site.imageOverride = (_) => '<p>Page removed</p>';
    openGalleryImageLink(b);
    await _frames(tester);
    expect(find.text('linkedPageUnavailable'.trParams({'page': '4'})), findsOneWidget);
    site.imageOverride = null;
    await tester.tap(find.text('refresh'.tr));
    await _frames(tester);
    _expectReader(tester, 4, ReadMode.online, gid: 93);
    await _back(tester, Routes.read);
    await _back(tester, Routes.details);
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('the selected download controls the exact original index and its own page limit', (tester) async {
    await _mount(tester);
    galleryDownloadService.galleryDownloadInfos[42] = _download(3);
    await readProgressService.updateReadProgress('42', 0);
    readSetting.useThirdPartyViewer.value = true;
    readSetting.thirdPartyViewerPath.value = '/fixture/viewer';
    openGalleryImageLink(imageLink(3));
    await pumpUntil(tester, () => find.byType(ReadPage).evaluate().isNotEmpty);
    await _frames(tester);
    _expectReader(tester, 3, ReadMode.downloaded);
    expect(Get.find<ReadPageLogic>().state.readPageInfo.pageCount, 3);
    expect(Get.find<ReadPageLogic>().state.currentDownload, same(galleryDownloadService.galleryDownloadInfos[42]));
    await _back(tester, Routes.read);
    await _back(tester, Routes.details);
    openGalleryImageLink(imageLink(4));
    await _frames(tester);
    expect(find.byType(ReadPage), findsNothing);
    expect(find.text('linkedPageUnavailable'.trParams({'page': '4'})), findsOneWidget);
    expect(site.detailGroups, [0, 0]);
    await _back(tester, Routes.imagePage);
  }, variant: mac, skip: !Platform.isMacOS);

  for (final desktop in [false, true]) {
    testWidgets('switching links in the same gallery keeps only the last reader in ${desktop ? "desktop columns" : "a narrow window"}', (tester) async {
      await _mount(tester, desktop: desktop);
      await readProgressService.updateReadProgress('42', 2);
      final input = desktop ? find.byKey(const ValueKey('macos-search-input')) : find.byType(TextField).first;
      final originalSearch = tester.element(input);
      final gate = Completer<void>();
      final superseded = imageLink(2);
      site.holdImage[superseded.url] = gate;
      openGalleryImageLink(superseded);
      await _frames(tester);
      openGalleryImageLink(imageLink(1));
      await _frames(tester);
      _expectReader(tester, 1, ReadMode.online);
      final previousReader = Get.find<ReadPageLogic>()..executor.rate = null;
      openGalleryImageLink(imageLink(5));
      gate.complete();
      await _frames(tester);
      _expectReader(tester, 5, ReadMode.online);
      expect(previousReader.isClosed, isTrue);
      expect(site.detailGroups, [0, 0]);

      // A second input can arrive after Back while the outgoing reader still owns its layout controllers.
      final closingReader = Get.find<ReadPageLogic>()..executor.rate = null;
      backRoute(currentRoute: Routes.read);
      openGalleryImageLink(imageLink(4));
      for (int frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      await _frames(tester);
      _expectReader(tester, 4, ReadMode.online);
      expect(closingReader.isClosed, isTrue);
      expect(site.detailGroups, [0, 0, 0]);
      await _back(tester, Routes.read);
      expect(DetailsPageLogic.current!.state.galleryUrl.gid, 42);
      expect(find.byType(DetailsPage), findsOneWidget);
      await _back(tester, Routes.details);
      expect(find.byType(DetailsPage), findsNothing);
      expect(tester.element(input), same(originalSearch));

      openGalleryImageLink(imageLink(6));
      await _frames(tester);
      expect(find.text('linkedPageUnavailable'.trParams({'page': '6'})), findsOneWidget);
      expect(find.byType(ReadPage), findsNothing);
      await _back(tester, Routes.imagePage);
      expect(tester.element(input), same(originalSearch));
      expect(tester.takeException(), isNull);
    }, variant: mac, skip: !Platform.isMacOS);
  }

  testWidgets('covering a resolving link and returning does not reopen its reader', (tester) async {
    await _mount(tester, desktop: true);
    final link = imageLink(3);
    final gate = Completer<void>();
    site.holdImage[link.url] = gate;
    openGalleryImageLink(link);
    await _frames(tester);
    final relay = tester.element(find.byType(GalleryImagePage));
    toRoute(Routes.singleImagePage, arguments: GalleryImage(url: 'https://example.invalid/cover.png'), offAllBefore: false);
    await _frames(tester);
    await _back(tester, Routes.singleImagePage);
    expect(tester.element(find.byType(GalleryImagePage)), same(relay));
    gate.complete();
    await _frames(tester);
    expect(find.byType(ReadPage), findsNothing);
    expect(site.detailGroups, isEmpty);
    await tester.tap(find.text('refresh'.tr));
    await _frames(tester);
    _expectReader(tester, 3, ReadMode.online);
    await _back(tester, Routes.read);
    await _back(tester, Routes.details);
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets(
      'a link resolves against the download selected before its response',
      (tester) => withDatabaseClock(tester, () async {
            await _mount(tester);
            final original = galleryDownloadService.galleryDownloadInfos[42] = _download(3);
            final gate = site.holdDetail = Completer<void>();
            openGalleryImageLink(imageLink(3));
            await _frames(tester);
            expect(site.detailGroups, [0]);
            final replacement = galleryDownloadService.galleryDownloadInfos[42] = _download(3)..evictImages();
            gate.complete();
            final unavailable = find.text('linkedPageUnavailable'.trParams({'page': '3'}));
            await pumpUntil(tester, () => unavailable.evaluate().isNotEmpty || find.byType(ReadPage).evaluate().isNotEmpty);
            expect(unavailable, findsOneWidget);
            expect(find.byType(ReadPage), findsNothing);
            expect(original.images, isNotNull);

            await tester.tap(find.text('refresh'.tr));
            await pumpUntil(tester, () => find.byType(ReadPage).evaluate().isNotEmpty);
            await _frames(tester);
            _expectReader(tester, 3, ReadMode.downloaded);
            final state = Get.find<ReadPageLogic>().state;
            expect(state.currentDownload, same(replacement));
            expect(state.images[2]!.path, 'page-3.png');
            await _back(tester, Routes.read);
            await _back(tester, Routes.details);
            expect(replacement.images, isNull);
          }),
      variant: mac,
      skip: !Platform.isMacOS);

  testWidgets('a linked download detects a changed original or a missing file and can open a paused original', (tester) async {
    await _mount(tester);
    readSetting.useThirdPartyViewer.value = true;
    readSetting.thirdPartyViewerPath.value = '/fixture/viewer';
    for (final failure in ['hash', 'href', 'file', 'empty']) {
      final gallery = galleryDownloadService.galleryDownloadInfos[42] = _download(3);
      final image = gallery.images![2]!;
      switch (failure) {
        case 'hash':
          image.imageHash = imageHash(2);
        case 'href':
          image.imageHash = null;
          gallery.imageHrefs[2] = GalleryThumbnail(href: imageLink(2).url, isLarge: true, thumbUrl: 'https://example.invalid/thumb');
        case 'file':
          image.path = 'removed.png';
        case 'empty':
          File('${pathService.appDocDir!.path}/empty.png').writeAsBytesSync([]);
          image.path = 'empty.png';
      }
      openGalleryImageLink(imageLink(3));
      final message = find.text('linkedPageUnavailable'.trParams({'page': '3'}));
      await pumpUntil(tester, () => message.evaluate().isNotEmpty || find.byType(ReadPage).evaluate().isNotEmpty);
      await _frames(tester);
      expect(message, findsWidgets, reason: failure);
      expect(Get.currentRoute, Routes.details);
      expect(find.byType(ReadPage), findsNothing);
      await _back(tester, Routes.details);
      await tester.pump(const Duration(seconds: 4));
      await _frames(tester);
      expect(message, findsNothing);
    }

    final paused = galleryDownloadService.galleryDownloadInfos[42] = _download(3);
    paused.downloadProgress.downloadStatus = DownloadStatus.paused;
    paused.images![2] = null;
    openGalleryImageLink(imageLink(3));
    await _frames(tester);
    _expectReader(tester, 3, ReadMode.downloaded);
    expect(Get.find<ReadPageLogic>().state.currentDownload, same(paused));
    await _back(tester, Routes.read);
    await _back(tester, Routes.details);
    expect(tester.takeException(), isNull);
  }, variant: mac, skip: !Platform.isMacOS);

  test('a removed, redirected or changed page never resolves as a different image', () async {
    final link = imageLink(3);
    for (final html in [
      '<p>Image removed</p>',
      imagePageHtml(link).replaceFirst('src="https://example.invalid/image-3.png"', 'src=""'),
      imagePageHtml(link, shownPage: 1),
      imagePageHtml(link, galleryGid: 19),
      imagePageHtml(link, hashPage: 2),
    ]) {
      site.imageOverride = (_) => html;
      expect(await resolveGalleryImageLink(link, CancelToken()), isNull);
    }
    expect(site.detailGroups, isEmpty);
    site.imageOverride = null;
    site.detailGid = 91;
    expect(await resolveGalleryImageLink(link, CancelToken()), isNull);
    site.detailGid = null;
    site.replacedPage = 3;
    expect(await resolveGalleryImageLink(link, CancelToken()), isNull);
    site.pages = 45;
    site.replacedPage = 32;
    expect(await resolveGalleryImageLink(imageLink(32), CancelToken()), isNull);
    expect(site.detailGroups, [0, 0, 0, 1]);
    expect(await resolveGalleryImageLink(imageLink(0), CancelToken()), isNull);
    expect(GalleryImagePageUrl.tryParse('https://e-hentai.org/s/0000000003/42-99999999999999999999999'), isNull);
    final mpv = GalleryThumbnail(href: 'https://e-hentai.org/mpv/42/$galleryToken/#page3', originImageHash: imageHash(3), isLarge: true, thumbUrl: '');
    expect(link.matchesThumbnail(mpv), isTrue);
    expect(link.matchesThumbnail(mpv.copyWith(href: 'https://e-hentai.org/mpv/42/$galleryToken/#page2')), isFalse);
    expect(link.matchesThumbnail(mpv.copyWith(originImageHash: 'bad')), isFalse);
  });

  test('EX preference and signed-in EH fallback retain the linked gallery and page', () async {
    final oldLogin = userSetting.ipbMemberId.value;
    final oldRedirect = ehSetting.redirect2Eh.value;
    addTearDown(() {
      userSetting.ipbMemberId.value = oldLogin;
      ehSetting.redirect2Eh.value = oldRedirect;
    });
    ehSetting.redirect2Eh.value = true;
    var detail = await resolveGalleryImageLink(imageLink(2, isEH: false), CancelToken());
    expect(detail!.galleryUrl.isEH, isFalse);
    expect(detail.detailsPageInfo!.galleryDetails.galleryUrl.isEH, isTrue);
    expect(detail.pendingRead!.page.pageNo, 2);
    userSetting.ipbMemberId.value = 42;
    site.rejectEh = true;
    detail = await resolveGalleryImageLink(imageLink(4), CancelToken());
    expect(detail!.galleryUrl.isEH, isTrue);
    expect(detail.detailsPageInfo!.galleryDetails.galleryUrl.isEH, isFalse);
    expect(detail.pendingRead!.page.pageNo, 4);
    expect(site.detailSites, [true, true, false]);
  });
}

Future<void> _mount(WidgetTester tester, {bool desktop = false, bool homePage = false}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(desktop ? 1240 : 420, 760);
  addTearDown(tester.view.reset);
  preferenceSetting.defaultTab.value = desktop ? TabBarIconNameEnum.search : TabBarIconNameEnum.home;
  styleSetting.actualLayout = desktop ? LayoutMode.desktop : LayoutMode.mobileV2;
  await tester.pumpWidget(GetMaterialApp(
    locale: const Locale('en', 'US'),
    translations: LocaleText(),
    navigatorObservers: [FullScreenPageObserver()],
    initialRoute: Routes.home,
    getPages: [
      GetPage(
          name: Routes.home,
          page: () => homePage
              ? const HomePage()
              : desktop
                  ? DesktopLayoutPage()
                  : const Scaffold()),
      ...Routes.pages.where((p) => p.name != Routes.home),
    ],
  ));
  await _frames(tester);
  if (!desktop) {
    toRoute(Routes.mobileV2Search);
    await _frames(tester);
  }
}

Future<void> _frames(WidgetTester tester) async {
  for (int i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 160));
  }
}

Future<void> _back(WidgetTester tester, String route) async {
  if (route == Routes.read) {
    // The production executor spaces requests using wall time; finish pending offline reads before disposing the test clock.
    Get.find<ReadPageLogic>().executor.rate = null;
    await tester.pump();
  }
  backRoute(currentRoute: route);
  await _frames(tester);
}

void _expectReader(WidgetTester tester, int page, ReadMode mode, {int gid = 42}) {
  expect(find.byType(ReadPage), findsOneWidget);
  final reader = Get.find<ReadPageLogic>();
  expect(reader.state.readPageInfo.gid, gid);
  expect(reader.state.readPageInfo.mode, mode);
  expect(reader.state.readPageInfo.currentImageIndex, page - 1);
  expect(Get.find<HorizontalPageLayoutLogic>().pageController.page, (page - 1).toDouble());
}

GalleryDownloadInfo _download(int pages, {int gid = 42, bool isEH = true, String title = 'Downloaded study'}) => GalleryDownloadInfo(
      gid: gid,
      token: galleryToken,
      title: title,
      category: 'Non-H',
      pageCount: pages,
      galleryUrl: GalleryUrl(isEH: isEH, gid: gid, token: galleryToken).url,
      thumbnailsCountPerPage: 20,
      cancelToken: CancelToken(),
      downloadProgress: GalleryDownloadProgress(curCount: pages, totalCount: pages, downloadStatus: DownloadStatus.downloaded),
      imageHrefs: List.filled(pages, null),
      images: List.generate(
          pages,
          (i) => GalleryImage(
              url: 'https://example.invalid/${i + 1}.png', path: 'page-${i + 1}.png', imageHash: imageHash(i + 1), downloadStatus: DownloadStatus.downloaded)),
      priority: 1,
      sortOrder: 0,
      group: '',
      downloadOriginalImage: false,
      tags: '',
      tagRefreshTime: null,
      publishTime: '2026-01-01 00:00',
      insertTime: '2026-01-01 00:00:00',
      onSpeedUpdate: () {},
    );

class _OfflineSite extends EHRequest {
  String Function(GalleryUrl, int)? detailOverride;
  int pages = 5;
  int? detailGid;
  int? replacedPage;
  bool rejectEh = false;
  final imageRequests = <String>[];
  final detailSites = <bool>[];
  final detailGroups = <int>[];
  final detailCacheReads = <bool>[];
  final detailGids = <int>[];
  final holdImage = <String, Completer<void>>{};
  Completer<void>? holdDetail;
  String Function(GalleryImagePageUrl)? imageOverride;

  @override
  Future<T> requestImagePage<T>(String href,
      {String? reloadKey, CancelToken? cancelToken, bool useCacheIfAvailable = true, required HtmlParser<T> parser}) async {
    final link = GalleryImagePageUrl.parse(href);
    imageRequests.add(href);
    final gate = holdImage[href];
    if (gate != null) {
      await gate.future;
    }
    return parser(Headers(), imageOverride?.call(link) ?? imagePageHtml(link));
  }

  @override
  Future<T> requestDetailPage<T>(
      {required String galleryUrl,
      int thumbnailsPageIndex = 0,
      bool useCacheIfAvailable = true,
      CancelToken? cancelToken,
      required HtmlParser<T> parser}) async {
    final gallery = GalleryUrl.parse(galleryUrl);
    detailSites.add(gallery.isEH);
    detailGroups.add(thumbnailsPageIndex);
    detailCacheReads.add(useCacheIfAvailable);
    detailGids.add(gallery.gid);
    if (rejectEh && gallery.isEH) {
      throw EHSiteException(type: EHSiteExceptionType.galleryDeleted, message: 'Unavailable on EH');
    }
    if (holdDetail != null) {
      await holdDetail!.future;
    }
    final edition = gallery.copyWith(gid: detailGid);
    return parser(Headers(),
        detailOverride?.call(edition, thumbnailsPageIndex) ?? detailPageHtml(edition, pages: pages, group: thumbnailsPageIndex, replacedPage: replacedPage));
  }
}

class _MemoryConfig extends LocalConfigService {
  final _values = <(ConfigEnum, String), String>{};
  final _heldReads = <ConfigEnum, Completer<void>>{};
  Completer<void> holdRead(ConfigEnum key) => _heldReads[key] = Completer<void>();
  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async {
    if (_heldReads[configKey] case final gate?) {
      await gate.future;
    }
    if (configKey == ConfigEnum.readIndexRecord && _gate != null) {
      final gate = _gate!;
      _gate = null;
      await gate.future;
    }
    return _values[(configKey, subConfigKey)];
  }

  Completer<void>? _gate;
  Completer<void> holdProgress() => _gate = Completer<void>();

  @override
  Future<Map<String, String>> readValues(AppDb db, ConfigEnum configKey, Iterable<String> subConfigKeys) async {
    return {
      for (final key in subConfigKeys)
        if (await read(configKey: configKey, subConfigKey: key) case final value?) key: value
    };
  }

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async {
    _values[(configKey, subConfigKey)] = value;
    return 1;
  }
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
  @override
  void debug(Object msg, [bool withStack = false]) {}
  @override
  void trace(Object msg, [bool withStack = false]) {}
  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}

class _Wake extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}
}
