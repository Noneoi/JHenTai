import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/routes/eh_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/gallery_download/mac_download_notification_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/style_setting.dart';

import '../config/ui_config.dart';
import '../model/jh_layout.dart';
import '../pages/details/details_page_logic.dart';
import '../pages/details/mac_detail_tabs.dart';
import '../pages/layout/desktop/desktop_layout_page_logic.dart';

export 'package:jhentai/src/routes/routes.dart' show popRightRoute;

// These Mac lists are desktop tabs, but the drawer opens standalone routes
// in mobile and tablet layouts. Resolve the side again after a resize.
bool _isLocalDesktopTab(String? name) =>
    (name == Routes.readLater || name == Routes.localTagSubscriptions) && UIConfig.isMacOS && styleSetting.isInDesktopLayout;

extension on EHPage {
  Side get layoutSide => _isLocalDesktopTab(name) ? Side.left : side;
}

/// adaptive to different layout
Future<T?>? toRoute<T>(
  String routeName, {
  dynamic arguments,
  bool preventDuplicates = true,
  bool? offAllBefore,
  Map<String, String>? parameters,
  int? id,
}) {
  EHPage page = Routes.pages.firstWhere((page) => page.name == routeName);

  /// only one [Route]
  if (styleSetting.isInMobileLayout || page.side == Side.fullScreen || id == fullScreen) {
    return Get.toNamed(
      routeName,
      arguments: arguments,
      preventDuplicates: preventDuplicates,
      parameters: parameters,
    );
  }

  if (page.layoutSide == Side.left) {
    if (styleSetting.isInDesktopLayout) {
      DesktopLayoutPageLogic logic = Get.find<DesktopLayoutPageLogic>();

      int? tabIndex = logic.state.icons.firstIndexWhereOrNull((icon) => icon.routeName == routeName);
      if (tabIndex != null) {
        logic.handleTapTabBarButton(tabIndex);
        return Future.value(null);
      } else {
        return Get.toNamed(
          routeName,
          arguments: arguments,
          id: left,
          parameters: parameters,
          preventDuplicates: preventDuplicates,
        );
      }
    }

    /// left [Route]
    return Get.toNamed(
      routeName,
      arguments: arguments,
      id: styleSetting.isInV2Layout ? leftV2 : left,
      preventDuplicates: preventDuplicates,
      parameters: parameters,
    );
  }

  if (offAllBefore ?? page.offAllBefore) {
    Get.until(
      (route) => route.settings.name == Routes.blank,
      id: styleSetting.isInV2Layout ? rightV2 : right,
    );

    Get.engine.addPostFrameCallback((_) {
      Get.toNamed(
        routeName,
        arguments: arguments,
        id: styleSetting.isInV2Layout ? rightV2 : right,
        parameters: parameters,
        preventDuplicates: preventDuplicates,
      );
    });

    return null;
  }

  /// right [Route]
  if (preventDuplicates && isRouteAtTop(routeName)) {
    return null;
  }

  return Get.toNamed(
    routeName,
    arguments: arguments,
    id: styleSetting.isInV2Layout ? rightV2 : right,
    parameters: parameters,
    preventDuplicates: preventDuplicates,
  );
}

Route<dynamic>? get currentRightRoute => (styleSetting.isInMobileLayout ? Get.routing : rightRouting).route;

/// A nested route can still be current in its column while a root page covers it.
bool isRouteVisible(Route<dynamic> route) => route.isCurrent && (ModalRoute.of(route.navigator!.context)?.isCurrent ?? true);

/// Cancel asynchronous navigation as soon as its source route or enclosing column is covered.
class RouteDepartureObserver extends NavigatorObserver {
  static final _departures = Expando<List<VoidCallback>>();
  static final _topPages = Expando<ValueNotifier<Route<dynamic>?>>();

  static ValueNotifier<Route<dynamic>?> _topPage(NavigatorState navigator) => _topPages[navigator] ??= ValueNotifier(null);

  /// Observe the page in its own navigator and in each enclosing navigator.
  /// Menus and dialogs leave the underlying page visible.
  static VoidCallback watchPageVisibility(ModalRoute<dynamic> route, ValueChanged<bool> changed) {
    final pages = <(Route<dynamic>, ValueNotifier<Route<dynamic>?>)>[];
    for (ModalRoute<dynamic>? page = route; page?.navigator != null; page = ModalRoute.of(page.navigator!.context)) {
      pages.add((page!, _topPage(page.navigator!)));
    }
    void notify() => changed(pages.every((entry) => entry.$2.value == null ? entry.$1.isCurrent : identical(entry.$2.value, entry.$1)));
    for (final (_, top) in pages) {
      top.addListener(notify);
    }
    notify();
    return () {
      for (final (_, top) in pages) {
        top.removeListener(notify);
      }
    };
  }

  static VoidCallback watch(Route<dynamic> route, VoidCallback cancel) {
    final parent = ModalRoute.of(route.navigator!.context);
    final local = _departures[route] ??= [];
    final enclosing = parent == null ? null : (_departures[parent] ??= []);
    late final VoidCallback stop;
    void onLeave() {
      stop();
      cancel();
    }
    local.add(onLeave);
    enclosing?.add(onLeave);
    stop = () {
      local.remove(onLeave);
      enclosing?.remove(onLeave);
    };
    return stop;
  }

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    if (topRoute is PageRoute && topRoute.navigator != null) {
      // A nested navigator can also notify the observer of its enclosing navigator.
      _topPage(topRoute.navigator!).value = topRoute;
    }
    final callbacks = previousTopRoute == null ? null : _departures[previousTopRoute];
    if (callbacks != null && callbacks.isNotEmpty) {
      for (final cancel in callbacks.toList()) {
        cancel();
      }
    }
  }
}

/// pop current route
void backRoute<T>({
  String? currentRoute,
  T? result,
  bool closeOverlays = false,
  bool canPop = true,
}) {
  Side side = Routes.pages.firstWhereOrNull((page) => page.name == currentRoute)?.layoutSide ?? Side.fullScreen;

  return Get.back(
    result: result,
    closeOverlays: closeOverlays,
    canPop: canPop,
    id: styleSetting.isInMobileLayout
        ? null
        : side == Side.left
            ? styleSetting.isInV2Layout
                ? leftV2
                : left
            : side == Side.right
                ? styleSetting.isInV2Layout
                    ? rightV2
                    : right
                : null,
  );
}

/// pop current active route triggered by esc or fifth button or system back button
void popLeftRoute<T>({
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
            ? leftV2
            : left,
  );
}

/// pop current route and push a new route
Future<T?>? offRoute<T>(
  String routeName, {
  dynamic arguments,
  bool preventDuplicates = true,
  Map<String, String>? parameters,
}) {
  Side side = Routes.pages.firstWhereOrNull((page) => page.name == routeName)?.layoutSide ?? Side.fullScreen;

  return Get.offNamed(
    routeName,
    arguments: arguments,
    id: styleSetting.isInMobileLayout
        ? null
        : side == Side.left
            ? styleSetting.isInV2Layout
                ? leftV2
                : left
            : side == Side.right
                ? styleSetting.isInV2Layout
                    ? rightV2
                    : right
                : null,
    preventDuplicates: preventDuplicates,
    parameters: parameters,
  );
}

/// pop routes until [predicate] match
void untilRoute({String? currentRoute, required RoutePredicate predicate}) {
  Side side = Routes.pages.firstWhereOrNull((page) => page.name == currentRoute)?.layoutSide ?? Side.fullScreen;

  return Get.until(
    predicate,
    id: styleSetting.isInMobileLayout
        ? null
        : side == Side.left
            ? styleSetting.isInV2Layout
                ? leftV2
                : left
            : side == Side.right
                ? styleSetting.isInV2Layout
                    ? rightV2
                    : right
                : null,
  );
}

/// pop all pages in right screen if exists
void untilRoute2DesktopHomePage() {
  Get.until((route) => route.settings.name == Routes.desktopHome, id: left);
}

/// check if route with [routeName] is at top
bool isRouteAtTop(String routeName) {
  Side side = Routes.pages.firstWhereOrNull((page) => page.name == routeName)?.layoutSide ?? Side.fullScreen;

  if (styleSetting.isInMobileLayout || side == Side.fullScreen) {
    return Get.currentRoute == routeName;
  }

  if (side == Side.left) {
    if (styleSetting.actualLayout == LayoutMode.desktop) {
      DesktopLayoutPageLogic logic = Get.find<DesktopLayoutPageLogic>();
      final top = leftRouting.current;
      return top == routeName || ((top == Routes.desktopHome || top.isEmpty) && logic.state.icons[logic.state.selectedTabIndex].routeName == routeName);
    }
    return leftRouting.current == routeName;
  }

  return rightRouting.current == routeName;
}

/// Switch layout mode, and move the pages opened in the old layout into the navigators of the new layout.
///
/// Pages live in different navigators in different layouts: the root navigator in mobile layout, [leftV2] & [rightV2] in tablet
/// layout, [left] & [right] in desktop layout. Switching layout only replaces the layout widget in [HomePage], so pages opened
/// before would stay where they are, e.g. setting pages opened in mobile layout would keep covering the new tablet layout in full
/// screen until they are popped. So pop them from the old navigators and push them again into the new ones, they will be rebuilt.
Future<void> switchLayoutMode(LayoutMode layoutMode) => _saveLayoutSetting(() => styleSetting.saveLayoutMode(layoutMode));

Future<void> switchLayoutFollowOrientation(bool followOrientation) =>
    _saveLayoutSetting(() => styleSetting.saveLayoutFollowOrientation(followOrientation));

Future<void> switchPortraitLayoutMode(LayoutMode layoutMode) => _saveLayoutSetting(() => styleSetting.savePortraitLayout(layoutMode));

Future<void> switchLandscapeLayoutMode(LayoutMode layoutMode) => _saveLayoutSetting(() => styleSetting.saveLandscapeLayout(layoutMode));

/// [save] updates the setting value synchronously before persisting it, so the new layout can be resolved right after it's called.
Future<void> _saveLayoutSetting(Future<void> Function() save) async {
  Future<void> saveFuture = save();
  relayout();
  await saveFuture;
}

/// Re-resolve the layout to apply, e.g. after layout settings changed or the window was resized or rotated, and move the opened
/// pages into the new layout if it changes.
///
/// Must be called before [HomePage] rebuilds, because nested navigators of the old layout are disposed then.
void relayout() {
  LayoutMode oldLayout = styleSetting.actualLayout;
  LayoutMode newLayout = resolveLayoutToApply();
  if (oldLayout == newLayout) {
    return;
  }

  log.info('Relayout from ${oldLayout.name} to ${newLayout.name}');

  List<RouteSettings> openedRoutes = _popOpenedRoutes(oldLayout);
  styleSetting.actualLayout = newLayout;
  if (openedRoutes.isNotEmpty) {
    final notifications = macDownloadNotificationService;
    _pushOpenedRoutesAfterLayoutBuilt(openedRoutes, newLayout, notifications.hasBufferedOpenRequest ? null : notifications.openRequestRevision);
  }
}

/// The layout [HomePage] should build now.
///
/// It's kept unchanged while full screen pages like read page cover [HomePage], because pages opened below them can't be moved, e.g.
/// details page would be pushed above read page when rotating from tablet layout to mobile layout. [FullScreenPageObserver] calls
/// [relayout] after they are popped.
LayoutMode resolveLayoutToApply() {
  /// always read the observable settings so that [Obx] in [HomePage] can subscribe to them
  LayoutMode layout = styleSetting.layoutForViewport(Get.size);
  return FullScreenPageObserver.hasFullScreenPage ? styleSetting.actualLayout : layout;
}

/// Track full screen pages except [Routes.home] in root navigator, see [resolveLayoutToApply].
class FullScreenPageObserver extends RouteDepartureObserver {
  static final Set<Route> _fullScreenPages = {};
  static TransitionRoute<dynamic>? _closingReader;

  /// During the exit transition the outgoing reader still owns its layout controllers.
  static Future<void>? get readerClosed => _closingReader?.completed;

  /// The last full screen page has been popped but [relayout] hasn't run yet.
  ///
  /// [HomePage] becomes onstage and is laid out again in the frame the page is popped, before the post frame callback calling [relayout].
  /// If the window was resized or rotated while the page was open, [HomePage] would rebuild with the new layout then, disposing the
  /// nested navigators of the old layout together with the pages opened in them, e.g. details page. So keep the old layout until
  /// [relayout] has moved them.
  static bool _relayoutPending = false;

  /// Bumped after [_relayoutPending] is reset to rebuild [HomePage], not changing [_relayoutPending] directly because observer callbacks
  /// may be called while building.
  static final RxInt _relayoutCount = 0.obs;

  static bool get hasFullScreenPage {
    /// let [Obx] in [HomePage] subscribe to it
    _relayoutCount.value;
    return _relayoutPending || _fullScreenPages.isNotEmpty;
  }

  @override
  void didPush(Route route, Route? previousRoute) => _add(route);

  @override
  void didPop(Route route, Route? previousRoute) {
    if (route is TransitionRoute && route.settings.name == Routes.read) {
      _closingReader = route;
      route.completed.then((_) {
        if (identical(_closingReader, route)) {
          _closingReader = null;
        }
      });
    }
    _remove(route);
  }

  @override
  void didRemove(Route route, Route? previousRoute) => _remove(route);

  @override
  void didReplace({Route? newRoute, Route? oldRoute}) {
    if (newRoute != null) {
      _add(newRoute);
    }
    if (oldRoute != null) {
      _remove(oldRoute);
    }
  }

  void _add(Route route) {
    if (route is PageRoute && route.settings.name?.split('?')[0] != Routes.home && _sideOfRoute(route.settings.name) == Side.fullScreen) {
      _fullScreenPages.add(route);
    }
  }

  void _remove(Route route) {
    if (_fullScreenPages.remove(route) && _fullScreenPages.isEmpty && !_relayoutPending) {
      _relayoutPending = true;

      /// navigator is locked in observer callbacks
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _relayoutPending = false;

        /// another full screen page has been pushed in the meantime, it will relayout after that page is popped
        if (_fullScreenPages.isEmpty) {
          relayout();
        }

        /// [relayout] only updates [StyleSetting.actualLayout], rebuild [HomePage] to apply it
        _relayoutCount.value++;
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }
}

/// Pop pages opened in [layout], return their settings in the order they were pushed, left side pages first.
List<RouteSettings> _popOpenedRoutes(LayoutMode layout) {
  if (layout == LayoutMode.mobileV2 || layout == LayoutMode.mobile) {
    return _popRoutesAbove(Routes.home);
  }
  if (layout == LayoutMode.tabletV2 || layout == LayoutMode.tablet) {
    return [..._popRoutesAbove(Routes.mobileLayoutV2, id: leftV2), ..._popRoutesAbove(Routes.blank, id: rightV2)];
  }
  final tab = Get.isRegistered<DesktopLayoutPageLogic>() ? Get.find<DesktopLayoutPageLogic>().state.selectedHomeRoute.value : null;
  return [
    if (_isLocalDesktopTab(tab)) RouteSettings(name: tab),
    ..._popRoutesAbove(Routes.desktopHome, id: left),
    ..._popRoutesAbove(Routes.blank, id: right),
  ];
}

/// Pop pages above [baseRouteName] in navigator [id], return their settings in the order they were pushed.
List<RouteSettings> _popRoutesAbove(String baseRouteName, {int? id}) {
  if (id != null && Get.keys[id]?.currentState == null) {
    return [];
  }

  List<RouteSettings> routes = [];
  bool reachedBase = false;
  Get.until(
    (route) {
      if (route.isFirst || route.settings.name == baseRouteName) {
        reachedBase = true;
        return true;
      }

      Side? side = _sideOfRoute(route.settings.name);

      /// full screen pages like read page stay in the root navigator in every layout
      if (side == Side.fullScreen) {
        return true;
      }

      /// routes that are not pages, e.g. dialogs, are just popped
      if (side != null) {
        if (UIConfig.isMacOS && route.settings.name == Routes.details) {
          final child = routes.firstOrNull?.name;
          final hasChild = child == Routes.comment || child == Routes.thumbnails;
          final owner = DetailsPageLogic.forRoute(route);
          if (hasChild && (owner == null || !owner.canAccess || owner.state.galleryDetails == null)) {
            routes.removeAt(0);
          }
          final settings = MacDetailTabs.settingsForRelayout(route, hasChild: hasChild);
          if (settings != null) {
            routes.insert(0, settings);
          }
        } else {
          routes.insert(0, route.settings);
        }
      }
      return false;
    },
    id: id,
  );

  /// they were opened above a full screen page which can't be moved, so put them back
  if (!reachedBase) {
    _pushRoutesOneByOne(routes, (route) => Get.toNamed(route.name!, arguments: route.arguments, id: id, preventDuplicates: false));
    return [];
  }

  return routes;
}

/// Push [routes] into the navigators of [layout] after [HomePage] has built it.
void _pushOpenedRoutesAfterLayoutBuilt(List<RouteSettings> routes, LayoutMode layout, int? notificationRevision, {int retry = 0}) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_isLayoutBuilt(layout)) {
      _pushOpenedRoutes(routes, layout, notificationRevision);
    } else if (retry < 10) {
      _pushOpenedRoutesAfterLayoutBuilt(routes, layout, notificationRevision, retry: retry + 1);
    } else if (_isLayoutBuilt(styleSetting.actualLayout)) {
      /// layout changed again in the meantime, e.g. window resized
      _pushOpenedRoutes(routes, styleSetting.actualLayout, notificationRevision);
    }
  });
  WidgetsBinding.instance.ensureVisualUpdate();
}

bool _isLayoutBuilt(LayoutMode layout) {
  if (styleSetting.actualLayout != layout) {
    return false;
  }
  if (layout == LayoutMode.mobileV2 || layout == LayoutMode.mobile) {
    return true;
  }
  if (layout == LayoutMode.tabletV2 || layout == LayoutMode.tablet) {
    return Get.keys[leftV2]?.currentState != null && Get.keys[rightV2]?.currentState != null;
  }
  return Get.keys[left]?.currentState != null && Get.keys[right]?.currentState != null;
}

void _pushOpenedRoutes(List<RouteSettings> routes, LayoutMode layout, int? notificationRevision) {
  bool inMobileLayout = layout == LayoutMode.mobileV2 || layout == LayoutMode.mobile;
  bool inTabletLayout = layout == LayoutMode.tabletV2 || layout == LayoutMode.tablet;
  // A cold click can be claimed after this migration has already queued multiple frame callbacks.
  bool openingDownloads() => notificationRevision != macDownloadNotificationService.openRequestRevision;

  /// setting list is a tab rather than a page in desktop layout, select it to show it beside setting pages
  if (layout == LayoutMode.desktop && routes.first.name!.startsWith(Routes.settingPrefix) && !openingDownloads()) {
    toRoute(Routes.setting);
  }

  _pushRoutesOneByOne(routes, (route) {
    if (openingDownloads() && (inMobileLayout || _sideOfRoute(route.name) != Side.right)) {
      return;
    }
    if (inMobileLayout) {
      Get.toNamed(route.name!, arguments: route.arguments, preventDuplicates: false);
    } else if (_sideOfRoute(route.name) == Side.left) {
      /// left pages may be tabs in desktop layout, which [toRoute] handles
      toRoute(route.name!, arguments: route.arguments, preventDuplicates: false);
    } else {
      /// not [toRoute], which pushes pages with [EHPage.offAllBefore] in the next frame and would break the order
      Get.toNamed(route.name!, arguments: route.arguments, id: inTabletLayout ? rightV2 : right, preventDuplicates: false);
    }
  });
}

/// Pages read global [Get.arguments] when they are built in the next frame, so push them one frame after another.
void _pushRoutesOneByOne(List<RouteSettings> routes, void Function(RouteSettings route) push) {
  if (routes.isEmpty) {
    return;
  }

  push(routes.first);

  if (routes.length > 1) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _pushRoutesOneByOne(routes.sublist(1), push));
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}

Side? _sideOfRoute(String? routeName) {
  return Routes.pages.firstWhereOrNull((page) => page.name == routeName?.split('?')[0])?.layoutSide;
}
