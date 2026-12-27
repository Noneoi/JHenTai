import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/thumbnails/thumbnails_page.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/download_search/download_search_page.dart';
import 'package:jhentai/src/pages/gallery_image/gallery_image_page.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page.dart';
import 'package:jhentai/src/pages/history/history_page.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_home_page.dart';
import 'package:jhentai/src/pages/lock_page.dart';
import 'package:jhentai/src/pages/popular/popular_page.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/pages/search/quick_search/quick_search_page.dart';
import 'package:jhentai/src/pages/setting/about/setting_about_page.dart';
import 'package:jhentai/src/pages/setting/account/cookie/cookie_page.dart';
import 'package:jhentai/src/pages/setting/account/login/login_page.dart';
import 'package:jhentai/src/pages/setting/advanced/setting_advanced_page.dart';
import 'package:jhentai/src/pages/setting/cloud/config_sync/config_sync_page.dart';
import 'package:jhentai/src/pages/setting/cloud/setting_cloud_page.dart';
import 'package:jhentai/src/pages/setting/download/extra_gallery_scan_path/extra_gallery_scan_path_page.dart';
import 'package:jhentai/src/pages/setting/download/setting_download_page.dart';
import 'package:jhentai/src/pages/setting/eh/setting_eh_page.dart';
import 'package:jhentai/src/pages/setting/eh/tagsets/tag_sets_page.dart';
import 'package:jhentai/src/pages/setting/keyboard_shortcuts/setting_keyboard_shortcuts_page.dart';
import 'package:jhentai/src/pages/setting/advanced/frame_rate/setting_frame_rate_page.dart';
import 'package:jhentai/src/pages/setting/read/tap_zone/setting_tap_zone_page.dart';
import 'package:jhentai/src/pages/setting/mousewheel/setting_mouse_wheel_page.dart';
import 'package:jhentai/src/pages/setting/network/proxy/setting_proxy_page.dart';
import 'package:jhentai/src/pages/setting/network/setting_network_page.dart';
import 'package:jhentai/src/pages/setting/performance/setting_performace_page.dart';
import 'package:jhentai/src/pages/setting/preference/block_rule/blocking_rule_page.dart';
import 'package:jhentai/src/pages/setting/preference/setting_preference_page.dart';
import 'package:jhentai/src/pages/setting/read/setting_read_page.dart';
import 'package:jhentai/src/pages/setting/security/setting_security_page.dart';
import 'package:jhentai/src/pages/setting/setting_page.dart';
import 'package:jhentai/src/pages/setting/style/setting_style_page.dart';
import 'package:jhentai/src/pages/watched/watched_page.dart';
import 'package:jhentai/src/pages/webview/webview_page.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_keyboard_listener.dart';
import 'package:jhentai/src/widget/eh_mouse_button_listener.dart';

import '../config/ui_config.dart';
import '../pages/blank_page.dart';
import '../pages/details/mac_detail_tabs.dart';
import '../pages/details/comment/comment_page.dart';
import '../pages/favorite/favorite_page.dart';
import '../pages/layout/mobile_v2/mobile_layout_page_v2.dart';
import '../pages/local_tag_subscriptions/local_tag_subscriptions_page.dart';
import '../pages/read_later/read_later_page.dart';
import '../pages/search/desktop/desktop_search_page.dart';
import '../pages/setting/account/setting_account_page.dart';
import '../pages/setting/advanced/loglist/log/log_page.dart';
import '../pages/setting/advanced/loglist/log_list_page.dart';
import '../pages/setting/advanced/super_resolution/setting_super_resolution_page.dart';
import '../pages/setting/download/archive_bot/archive_bot_settings_page.dart';
import '../pages/setting/preference/block_rule/add_block_rule/configure_blocking_rule_page.dart';
import '../pages/setting/style/page_list_style/setting_page_list_style_page.dart';
import '../pages/setting/style/theme_color/setting_theme_color_page.dart';
import '../pages/single_image/single_image.dart';
import 'eh_page.dart';

/// Resolve the active navigator when the back action is received.
void popRightRoute<T>({
  T? result,
  bool closeOverlays = false,
  bool canPop = true,
}) {
  return Get.back(
    result: result,
    closeOverlays: closeOverlays,
    canPop: canPop,
    id: styleSetting.isInMobileLayout
        ? null
        : styleSetting.isInV2Layout
            ? rightV2
            : right,
  );
}

extension RightRouteShortcuts on Widget {
  Widget withEscOrFifthButton2BackRightRoute() {
    return EHKeyboardListener(
      keyHandlers: {LogicalKeyboardKey.escape: popRightRoute},
      child: EHMouseButtonListener(
        mouseHandlers: const {kBackMouseButton: popRightRoute},
        child: this,
      ),
    );
  }
}

class Routes {
  static const String home = "/";
  static const String lock = "/lock";
  static const String blank = "/blank";

  static const String read = "/read";
  static const String singleImagePage = "/single_image_page";

  /// left
  static const String desktopHome = "/desktop_home";
  static const String mobileLayoutV2 = "/mobile_layout_v2";
  static const String gallery = "/gallery";
  static const String dashboard = "/dashboard";
  static const String popular = "/popular";
  static const String ranklist = "/ranklist";
  static const String favorite = "/favorite";
  static const String watched = "/watched";
  static const String history = "/history";
  static const String download = "/download";
  static const String setting = "/setting";
  static const String desktopSearch = "/desktop_search";
  static const String mobileV2Search = "/mobile_v2_search";
  static const String downloadSearch = "/download_search";

  /// right
  static const String details = "/details";
  static const String readLater = "/read_later";
  static const String localTagSubscriptions = "/local_tag_subscriptions";
  static const String comment = "/comment";
  static const String thumbnails = "/thumbnails";
  static const String webview = "/webview";
  static const String quickSearch = "/qucik_search";
  static const String imagePage = "/image_page";

  static const String settingPrefix = "/setting_";
  static const String settingAccount = "/setting_account";
  static const String settingEH = "/setting_EH";
  static const String settingStyle = "/setting_style";
  static const String settingRead = "/setting_read";
  static const String settingPreference = "/setting_preference";
  static const String settingNetwork = "/setting_network";
  static const String settingDownload = "/setting_download";
  static const String settingAdvanced = "/setting_advanced";
  static const String settingFrameRate = "/setting_advanced/frameRate";
  static const String settingPerformance = "/setting_performance";
  static const String settingMouseWheel = "/setting_mouse_wheel";
  static const String settingCloud = "/setting_cloud";
  static const String settingSecurity = "/setting_security";
  static const String settingAbout = "/setting_about";
  static const String settingKeyboardShortcuts = "/setting_read/keyboard_shortcuts";
  static const String settingTapZoneStyle = "/setting_read/tapZoneStyle";

  static const String login = "/setting_account/login";
  static const String cookie = "/setting_account/cookie";

  static const String themeColor = "/setting_style/themeColor";
  static const String pageListStyle = "/setting_style/pageListStyle";

  static const String tagSets = "/setting_EH/tagSets";

  static const String blockingRules = "/setting_preference/blockingRules";
  static const String configureBlockingRules = "/setting_preference/blockRules/configureBlockingRules";

  static const String hostMapping = "/setting_network/hostMapping";
  static const String proxy = "/setting_network/proxy";

  static const String extraGalleryScanPath = "/setting_download/extraGalleryScanPath";
  static const String archiveBotSettings = '/setting/download/archive_bot';

  static const String superResolution = "/setting_advanced/superResolution";
  static const String logList = "/setting_advanced/logList";
  static const String log = "/setting_advanced/logList/log";

  static const String configSync = "/setting_cloud/configSync";

  static final Transition defaultTransition = preferenceSetting.enableSwipeBackGesture.isTrue ? Transition.cupertino : Transition.fadeIn;

  static EHPage _leftPage(String name, GetPageBuilder build) {
    return EHPage(name: name, page: build, side: Side.left, transition: defaultTransition);
  }

  static EHPage _rightPage(String name, GetPageBuilder build, {bool offAllBefore = true, Transition? transition}) {
    return EHPage(
      name: name,
      page: () => build().withEscOrFifthButton2BackRightRoute(),
      transition: transition ?? defaultTransition,
      offAllBefore: offAllBefore,
    );
  }

  static EHPage _rightChild(String name, GetPageBuilder build, {Transition? transition}) {
    return _rightPage(name, build, offAllBefore: false, transition: transition);
  }

  static List<EHPage> pages = <EHPage>[
    EHPage(
      name: home,
      page: () => const HomePage(),
      transition: Transition.fade,
      side: Side.fullScreen,
    ),
    EHPage(
      name: lock,
      page: () => const LockPage(),
      transition: Transition.fade,
      side: Side.fullScreen,
      popGesture: false,
    ),
    EHPage(
      name: blank,
      page: () => const BlankPage(),
      transition: defaultTransition,
      side: Side.right,
    ),
    EHPage(
      name: read,
      page: () => const ReadPage(),
      transition: defaultTransition,
      side: Side.fullScreen,
    ),
    _leftPage(gallery, () => const GalleryPage()),
    _leftPage(dashboard, () => const DashboardPage()),
    _leftPage(desktopHome, DesktopHomePage.new),
    _leftPage(mobileLayoutV2, MobileLayoutPageV2.new),
    EHPage(
      name: details,
      page: () => UIConfig.isMacOS ? const MacDetailTabs() : DetailsPage().withEscOrFifthButton2BackRightRoute(),
      transition: defaultTransition,
      extendIntoVerticalBar: true,
    ),
    _rightChild(readLater, () => const ReadLaterPage()),
    _rightChild(localTagSubscriptions, () => const LocalTagSubscriptionsPage()),
    _rightPage(imagePage, () => const GalleryImagePage()),
    _leftPage(popular, () => PopularPage(showTitle: true, name: 'popular'.tr)),
    _leftPage(ranklist, () => const RanklistPage()),
    _leftPage(favorite, () => const FavoritePage()),
    _leftPage(setting, () => const SettingPage()),
    _leftPage(watched, () => const WatchedPage()),
    _leftPage(history, HistoryPage.new),
    _leftPage(download, () => const DownloadPage()),
    _leftPage(desktopSearch, () => const DesktopSearchPage()),
    _leftPage(
      mobileV2Search,
      () => Builder(builder: (context) {
        final argument = ModalRoute.settingsOf(context)?.arguments;
        return SearchPageMobileV2(argument: argument is NewSearchArgument ? argument : null);
      }),
    ),
    _leftPage(downloadSearch, DownloadSearchPage.new),
    _rightChild(singleImagePage, () => const SingleImagePage(), transition: Transition.noTransition),
    EHPage(
      name: webview,
      page: () => const WebviewPage(),
      transition: defaultTransition,
      offAllBefore: false,
    ),
    _rightChild(quickSearch, () => const QuickSearchPage(automaticallyImplyLeading: true)),
    _rightPage(settingAccount, () => const SettingAccountPage()),
    _rightPage(settingEH, () => const SettingEHPage()),
    _rightPage(settingStyle, () => const SettingStylePage()),
    _rightPage(settingRead, () => const SettingReadPage()),
    EHPage(
      name: settingKeyboardShortcuts,
      page: () => const SettingKeyboardShortcutsPage(),
      transition: defaultTransition,
      offAllBefore: false,
    ),
    _rightChild(settingTapZoneStyle, () => const SettingTapZonePage()),
    _rightPage(settingPreference, () => const SettingPreferencePage()),
    _rightPage(settingNetwork, SettingNetworkPage.new),
    _rightPage(settingDownload, () => const SettingDownloadPage()),
    _rightPage(settingPerformance, SettingPerformancePage.new),
    _rightPage(settingMouseWheel, () => const SettingMouseWheelPage()),
    _rightPage(settingAdvanced, () => const SettingAdvancedPage()),
    _rightChild(settingFrameRate, () => const SettingFrameRatePage()),
    _rightPage(settingCloud, () => const SettingCloudPage()),
    _rightPage(configSync, () => const ConfigSyncPage()),
    _rightPage(settingSecurity, () => const SettingSecurityPage()),
    _rightPage(settingAbout, () => const SettingAboutPage()),
    _rightChild(login, LoginPage.new),
    _rightChild(cookie, () => const CookiePage()),
    _rightChild(themeColor, () => const SettingThemeColorPage()),
    _rightChild(pageListStyle, SettingPageListStylePage.new),
    _rightChild(tagSets, TagSetsPage.new),
    _rightChild(blockingRules, BlockingRulePage.new),
    _rightChild(configureBlockingRules, ConfigureBlockingRulePage.new),
    _rightChild(proxy, () => const SettingProxyPage()),
    _rightChild(extraGalleryScanPath, () => const ExtraGalleryScanPathPage()),
    _rightChild(archiveBotSettings, () => const ArchiveBotSettingsPage()),
    _rightChild(superResolution, () => const SettingSuperResolutionPage()),
    _rightChild(logList, () => const LogListPage()),
    _rightChild(log, () => const LogPage()),
    _rightChild(comment, () => UIConfig.isMacOS ? MacDetailTabs.guardChild(const CommentPage()) : const CommentPage()),
    _rightChild(thumbnails, () => UIConfig.isMacOS ? MacDetailTabs.guardChild(const ThumbnailsPage()) : const ThumbnailsPage()),
  ];
}
