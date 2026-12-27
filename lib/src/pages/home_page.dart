import 'dart:async';

import 'package:args/args.dart';
import 'package:clipboard/clipboard.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/gallery_image_page_url.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/gallery_image/gallery_image_page_logic.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page_logic.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_logic.dart';
import 'package:jhentai/src/pages/layout/tablet_v2/tablet_layout_page_v2.dart';
import 'package:jhentai/src/service/gallery_download/mac_download_notification_service.dart';
import 'package:jhentai/src/service/mac_gallery_links.dart';
import 'package:jhentai/src/service/windows_service.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:window_manager/window_manager.dart';

import '../config/ui_config.dart';
import '../mixin/window_widget_mixin.dart';
import '../mixin/login_required_logic_mixin.dart';
import '../model/jh_layout.dart';
import '../routes/routes.dart';
import '../setting/advanced_setting.dart';
import '../utils/route_util.dart';
import '../utils/snack_util.dart';
import 'mac_gallery_navigation.dart';

const int left = 1;
const int right = 2;
const int fullScreen = 3;
const int leftV2 = 4;
const int rightV2 = 5;

Routing leftRouting = Routing();
Routing rightRouting = Routing();

/// Command line arguments passed to the app when launched from outside, e.g.
/// `JHenTai.exe -g "https://e-hentai.org/g/1234567/abcdef1234/"`.
///
/// Assigned in main() before runApp, consumed in [_HomePageState._initLaunchArguments],
/// only meaningful on desktop platforms.
List<String> launchArguments = [];

/// Core widget to decide which layout to be applied
class HomePage extends StatefulWidget {
  const HomePage({Key? key}) : super(key: key);

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with LoginRequiredMixin, WindowListener, WindowWidgetMixin, WidgetsBindingObserver {
  StreamSubscription? _intentDataStreamSubscription;
  String? _lastDetectedText;

  late final AppLifecycleListener _listener;
  MacGalleryNavigation? _galleryNavigation;
  bool _checkingDownloadNotification = false;
  bool _checkDownloadNotificationAgain = false;
  int? _revealedHomeForRequest;
  GlobalKey<DownloadPageState>? _selectedDownloadTab;
  ({DownloadPageState page, VoidCallback unwatch, bool? shown})? _ordinaryBody;

  @override
  void initState() {
    super.initState();
    initToast(context);
    _initSharingIntent();
    _handleUrlInClipBoard();
    if (UIConfig.isMacOS) {
      _galleryNavigation = MacGalleryNavigation(context, showLoginToast);
    }
    _initLaunchArguments();

    _listener = AppLifecycleListener(onResume: () {
      _handleUrlInClipBoard();
      _galleryNavigation?.wake();
      _scheduleDownloadNotificationOpen();
    });
    if (macDownloadNotificationService.isListening) {
      macDownloadNotificationService.openRequests.addListener(_scheduleDownloadNotificationOpen);
    }
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (macDownloadNotificationService.isListening && (ModalRoute.isCurrentOf(context) == true || macDownloadNotificationService.hasBufferedOpenRequest)) {
      _scheduleDownloadNotificationOpen();
    }
  }

  /// Window resized or rotated, which may change the layout to apply. Called before rebuilding, when the old layout is still alive.
  @override
  void didChangeMetrics() {
    relayout();
    _galleryNavigation?.wake();
    if (macDownloadNotificationService.hasBufferedOpenRequest) {
      _scheduleDownloadNotificationOpen();
    }
  }

  @override
  void dispose() {
    _stopWatchingDownloadTab();
    _galleryNavigation?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    macDownloadNotificationService.openRequests.removeListener(_scheduleDownloadNotificationOpen);
    super.dispose();
    _intentDataStreamSubscription?.cancel();
    _listener.dispose();
  }

  void _scheduleDownloadNotificationOpen() {
    if (!mounted || !macDownloadNotificationService.isListening) {
      return;
    }
    if (_checkingDownloadNotification) {
      _checkDownloadNotificationAgain = true;
      return;
    }
    _checkingDownloadNotification = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await _openDownloadNotification();
      } finally {
        _checkingDownloadNotification = false;
        if (_checkDownloadNotificationAgain) {
          _checkDownloadNotificationAgain = false;
          _scheduleDownloadNotificationOpen();
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _openDownloadNotification() async {
    if (!mounted) {
      return;
    }
    final notifications = macDownloadNotificationService;
    final pending = await notifications.hasPendingOpenRequest();
    if (!mounted || !pending) {
      return;
    }
    if (Get.currentRoute == Routes.lock) {
      _stopWatchingDownloadTab();
      return;
    }
    // AppKit restores the saved window size after Flutter can already build a desktop home.
    final viewport = await windowService.restoredContentSize();
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) {
      return;
    }
    final home = ModalRoute.of(context);
    if (home == null || !home.isActive || !notifications.hasBufferedOpenRequest || Get.currentRoute == Routes.lock) {
      return;
    }
    final revision = notifications.openRequestRevision;
    final firstVisit = _revealedHomeForRequest != revision;
    if (!home.isCurrent || home.willHandlePopInternally) {
      if (!firstVisit) {
        _finishDownloadRequest();
        return;
      }
      home.navigator?.popUntil((route) {
        final name = route.settings.name;
        return name == Routes.lock || ((identical(route, home) || name == Routes.home) && !route.willHandlePopInternally);
      });
      // Popping a full-screen page can itself trigger a deferred layout change.
      if (home.isCurrent) {
        _revealedHomeForRequest = revision;
        _selectedDownloadTab = null;
        _scheduleDownloadNotificationOpen();
      }
      return;
    }

    final layout = styleSetting.actualLayout;
    if (viewport != null && layout != styleSetting.layoutForViewport(viewport)) {
      return; // didChangeMetrics will retry on the layout for the restored window.
    }
    final GlobalKey<DownloadPageState> tab;
    final VoidCallback selectTab;
    if (styleSetting.isInDesktopLayout) {
      if (!Get.isRegistered<DesktopLayoutPageLogic>()) {
        return;
      }
      final logic = Get.find<DesktopLayoutPageLogic>();
      final index = logic.state.icons.indexWhere((icon) => icon.routeName == Routes.download);
      if (index < 0) {
        return;
      }
      tab = logic.state.downloadTabKey;
      selectTab = () => logic.handleTapTabBarButton(index);
    } else {
      if (!Get.isRegistered<MobileLayoutPageV2Logic>()) {
        return;
      }
      final logic = Get.find<MobileLayoutPageV2Logic>();
      tab = logic.state.downloadTabKey;
      selectTab = () {
        if (styleSetting.isInTabletLayout) {
          Get.nestedKey(leftV2)?.currentState?.popUntil((route) => route.settings.name == Routes.mobileLayoutV2 && !route.willHandlePopInternally);
        }
        logic.handleTapNavigationBarButton(1);
      };
    }
    // Only a new click or a rebuilt layout can select the tab. Later wakes just check that destination.
    if (firstVisit || _selectedDownloadTab != tab) {
      _revealedHomeForRequest = revision;
      _selectedDownloadTab = tab;
      _stopWatchingDownloadTab();
      selectTab();
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted || !home.isActive || Get.currentRoute == Routes.lock) {
      return;
    }
    final downloads = tab.currentState;
    if (layout != styleSetting.actualLayout || downloads == null) {
      return; // Layout changes and the actual home tab mounting both wake a buffered request.
    }
    final route = ModalRoute.of(downloads.context)!;
    if (!downloads.widget.isActive || home.willHandlePopInternally || !isRouteVisible(route)) {
      _finishDownloadRequest();
      return;
    }
    final body = _ordinaryBody;
    if (body == null || !identical(body.page, downloads)) {
      _stopWatchingDownloadTab();
      final unwatch = RouteDepartureObserver.watch(route, () {
        if (Get.currentRoute == Routes.lock || !home.isActive || notifications.openRequestRevision != revision) {
          _stopWatchingDownloadTab();
        } else {
          _finishDownloadRequest();
        }
      });
      _ordinaryBody = (page: downloads, unwatch: unwatch, shown: null);
      // The list can keep loading while the home handles a newer native click.
      downloads.showOrdinaryDownloads().then((shown) {
        if (mounted && identical(_ordinaryBody?.unwatch, unwatch)) {
          _ordinaryBody = (page: downloads, unwatch: unwatch, shown: shown);
          _scheduleDownloadNotificationOpen();
        }
      });
    } else if (body.shown == false || downloads.galleryType != DownloadPageGalleryType.download) {
      _finishDownloadRequest();
    } else if (body.shown == true) {
      _finishDownloadRequest(displayed: true);
    }
  }

  void _stopWatchingDownloadTab() {
    _ordinaryBody?.unwatch();
    _ordinaryBody = null;
  }

  void _finishDownloadRequest({bool displayed = false}) {
    _stopWatchingDownloadTab();
    _selectedDownloadTab = null;
    if (displayed) {
      macDownloadNotificationService.consumeOpenRequest();
    } else {
      macDownloadNotificationService.cancelOpenRequest();
    }
    _galleryNavigation?.wake();
  }

  @override
  Widget build(BuildContext context) {
    final layout = buildWindow(
      child: NotificationListener<DownloadTabMounted>(
        onNotification: (_) {
          if (macDownloadNotificationService.hasBufferedOpenRequest) {
            _scheduleDownloadNotificationOpen();
          }
          return false;
        },
        child: LayoutBuilder(
          builder: (_, __) => Obx(() {
            /// Opened pages have been moved by [relayout] when the layout changes, this only keeps [StyleSetting.actualLayout] in sync.
            styleSetting.actualLayout = resolveLayoutToApply();
            if (macDownloadNotificationService.hasBufferedOpenRequest) {
              _scheduleDownloadNotificationOpen();
            }

            if (styleSetting.actualLayout == LayoutMode.mobileV2) {
              return MobileLayoutPageV2();
            }
            if (styleSetting.actualLayout == LayoutMode.tabletV2) {
              return TabletLayoutPageV2();
            }
            return DesktopLayoutPage();
          }),
        ),
      ),
    );
    // Include the window's neutral keyboard focus even when the selected
    // bottom destination has no focusable content (e.g. signed out).
    if (!UIConfig.isMacOS) {
      return layout;
    }
    return Focus(canRequestFocus: false, onKeyEvent: _onBottomBarKey, child: layout);
  }

  KeyEventResult _onBottomBarKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        styleSetting.actualLayout != LayoutMode.mobileV2 ||
        !Get.isRegistered<MobileLayoutPageV2Logic>() ||
        ModalRoute.isCurrentOf(context) != true ||
        ModalRoute.of(context)!.willHandlePopInternally ||
        FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null) {
      return KeyEventResult.ignored;
    }
    final logic = Get.find<MobileLayoutPageV2Logic>();
    if (logic.state.pinnedIndex == null) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (logic.state.selectedDestination == 3 && const SingleActivator(LogicalKeyboardKey.escape).accepts(event, keyboard)) {
      logic.handleTapNavigationBarButton(0);
      return KeyEventResult.handled;
    }
    const digits = [LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3, LogicalKeyboardKey.digit4];
    final index = digits.indexOf(event.logicalKey);
    if (index >= 0 && SingleActivator(digits[index], meta: true).accepts(event, keyboard)) {
      logic.handleTapNavigationBarButton(index);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Listen to share or open urls/text coming from outside the app while the app is in the memory or is closed
  void _initSharingIntent() {
    if (!GetPlatform.isAndroid) {
      return;
    }

    ReceiveSharingIntent.instance.getInitialMedia().then(
      (List<SharedMediaFile> files) {
        if (files.isEmpty) {
          return;
        }

        SharedMediaFile file = files.first;
        if (file.type != SharedMediaType.url && file.type != SharedMediaType.text) {
          return;
        }

        GalleryUrl? galleryUrl = GalleryUrl.tryParse(file.path);
        if (galleryUrl != null) {
          toRoute(
            Routes.details,
            arguments: DetailsPageArgument(galleryUrl: galleryUrl),
            offAllBefore: false,
            preventDuplicates: false,
          );
          return;
        }

        GalleryImagePageUrl? galleryImagePageUrl = GalleryImagePageUrl.tryParse(file.path);
        if (galleryImagePageUrl != null) {
          openGalleryImageLink(galleryImagePageUrl);
          return;
        }

        toast('Invalid jump link', isShort: false);
      },
    ).whenComplete(() {
      ReceiveSharingIntent.instance.reset();
    });

    _intentDataStreamSubscription = ReceiveSharingIntent.instance.getMediaStream().listen(
      (List<SharedMediaFile> files) {
        if (files.isEmpty) {
          return;
        }

        SharedMediaFile file = files.first;
        if (file.type != SharedMediaType.url && file.type != SharedMediaType.text) {
          return;
        }

        GalleryUrl? galleryUrl = GalleryUrl.tryParse(file.path);
        if (galleryUrl != null) {
          untilRoute(currentRoute: Routes.details, predicate: (route) => route.settings.name != Routes.read);
          toRoute(
            Routes.details,
            arguments: DetailsPageArgument(galleryUrl: galleryUrl),
            offAllBefore: false,
            preventDuplicates: false,
          );
          return;
        }

        GalleryImagePageUrl? galleryImagePageUrl = GalleryImagePageUrl.tryParse(file.path);
        if (galleryImagePageUrl != null) {
          openGalleryImageLink(galleryImagePageUrl);
          return;
        }
      },
      onError: (e) {
        log.error('ReceiveSharingIntent Error!', e);
        log.uploadError(e);
      },
    );
  }

  /// Handle command line arguments passed to the app on launch, e.g.
  /// `JHenTai.exe -g "https://e-hentai.org/g/1234567/abcdef1234/"`, so that
  /// external software can open a gallery directly (desktop only).
  void _initLaunchArguments() {
    if (!GetPlatform.isDesktop || launchArguments.isEmpty) {
      return;
    }

    final url = _parseGalleryUrlArgument();
    if (UIConfig.isMacOS) {
      launchArguments = [];
    }
    if (url == null) {
      return;
    }
    if (UIConfig.isMacOS) {
      final gallery = MacGalleryLinks.parseAddress(url);
      if (gallery != null) {
        macGalleryLinks.enqueue(gallery);
        return;
      }
      // Keep single-image launch arguments separate from the gallery-only
      // system scheme. Never extract a link embedded in an untrusted URL.
      final image = url.startsWith('https://') ? GalleryImagePageUrl.fromHref(url) : null;
      if (image != null && image.gid > 0 && image.pageNo > 0) {
        _galleryNavigation!.launchImage(image);
      }
      return;
    }

    /// Defer to after the first frame so that the navigator is ready.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      GalleryUrl? galleryUrl = GalleryUrl.tryParse(url);
      if (galleryUrl != null) {
        if (!galleryUrl.isEH && !userSetting.hasLoggedIn()) {
          showLoginToast();
          return;
        }
        toRoute(
          Routes.details,
          arguments: DetailsPageArgument(galleryUrl: galleryUrl),
          offAllBefore: false,
          preventDuplicates: false,
        );
        return;
      }

      GalleryImagePageUrl? galleryImagePageUrl = GalleryImagePageUrl.tryParse(url);
      if (galleryImagePageUrl != null) {
        openGalleryImageLink(galleryImagePageUrl);
        return;
      }

      toast('Invalid jump link', isShort: false);
    });
  }

  /// Extract the url following `-g`/`--gallery` from launch arguments. Returns
  /// null when the argument is absent or malformed.
  String? _parseGalleryUrlArgument() {
    ArgParser parser = ArgParser()..addOption('gallery', abbr: 'g');
    String? url;
    try {
      url = parser.parse(launchArguments)['gallery'];
    } on ArgParserException {
      /// Flutter injects engine flags (e.g. `--enable-dart-profiling`) into the
      /// argument list in debug mode, which ArgParser rejects. Tolerate unknown
      /// options by falling back to a manual scan.
      for (int i = 0; i < launchArguments.length; i++) {
        String arg = launchArguments[i];
        if ((arg == '-g' || arg == '--gallery') && i + 1 < launchArguments.length) {
          url = launchArguments[i + 1];
          break;
        }
        if (arg.startsWith('--gallery=')) {
          url = arg.substring('--gallery='.length);
          break;
        }
      }
    }

    if (url == null || url.trim().isEmpty) {
      return null;
    }
    return url.trim();
  }

  /// a gallery url exists in clipboard, show dialog to check whether enter detail page
  void _handleUrlInClipBoard() async {
    if (advancedSetting.enableCheckClipboard.isFalse) {
      return;
    }

    String rawText = await FlutterClipboard.paste();
    GalleryUrl? galleryUrl = GalleryUrl.tryParse(rawText);
    GalleryImagePageUrl? galleryImagePageUrl = GalleryImagePageUrl.tryParse(rawText);

    if (galleryUrl == null && galleryImagePageUrl == null) {
      return;
    }

    /// show snack only once
    if (rawText == _lastDetectedText) {
      return;
    }

    _lastDetectedText = rawText;
    if (galleryUrl != null) {
      snack(
        'galleryUrlDetected'.tr,
        '${'galleryUrlDetectedHint'.tr}: ${galleryUrl.url}',
        onPressed: () {
          if (!galleryUrl.isEH && !userSetting.hasLoggedIn()) {
            showLoginToast();
            return;
          }
          toRoute(
            Routes.details,
            arguments: DetailsPageArgument(galleryUrl: galleryUrl),
            offAllBefore: false,
            preventDuplicates: false,
          );
        },
        isShort: true,
      );
    } else if (galleryImagePageUrl != null) {
      snack(
        'galleryUrlDetected'.tr,
        '${'galleryUrlDetectedHint'.tr}: ${galleryImagePageUrl.url}',
        onPressed: () {
          if (!galleryImagePageUrl.isEH && !userSetting.hasLoggedIn()) {
            showLoginToast();
            return;
          }
          openGalleryImageLink(galleryImagePageUrl);
        },
        isShort: true,
      );
    }
  }
}
