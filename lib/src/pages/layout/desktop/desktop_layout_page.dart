import 'package:flutter/material.dart';
import 'package:flutter_resizable_container/flutter_resizable_container.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_home_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page_state.dart';

import '../../../config/ui_config.dart';
import '../../../routes/routes.dart';
import '../../../service/windows_service.dart';
import '../../../setting/preference_setting.dart';
import '../../../utils/route_util.dart';
import '../../blank_page.dart';
import 'desktop_layout_page_logic.dart';

class DesktopLayoutPage extends StatelessWidget {
  final DesktopLayoutPageLogic logic = Get.put(DesktopLayoutPageLogic(), permanent: true);
  final DesktopLayoutPageState state = Get.find<DesktopLayoutPageLogic>().state;

  DesktopLayoutPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _leftTabBar(context),
        VerticalDivider(width: 1, color: UIConfig.layoutDividerColor(context)),
        Expanded(
          child: _buildDoubleColumn(context),
        ),
      ],
    );
  }

  Widget _leftTabBar(BuildContext context) {
    return Material(
      color: UIConfig.isMacOS ? Theme.of(context).colorScheme.surfaceContainerLow : UIConfig.backGroundColor(context),

      /// tab bar touches the left screen edge, e.g. display cutout in landscape
      child: SafeArea(
        top: false,
        bottom: false,
        right: false,
        child: SizedBox(
          width: UIConfig.desktopLeftTabBarWidth,
          child: GetBuilder<DesktopLayoutPageLogic>(
            id: logic.tabBarId,
            builder: (_) => ScrollConfiguration(
              behavior: UIConfig.scrollBehaviourWithoutScrollBarWithMouse,
              child: ListView.builder(
                controller: state.leftTabBarScrollController,
                itemCount: state.icons.length,
                padding: UIConfig.isMacOS ? const EdgeInsets.symmetric(vertical: 6) : null,
                itemExtent: UIConfig.desktopLeftTabBarItemHeight,
                itemBuilder: _tabBarIcon,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _macTabBarIcon(BuildContext context, int index) {
    final item = state.icons[index];
    final selected = state.selectedTabIndex == index;
    final colors = Theme.of(context).colorScheme;
    final label = item.name.name.tr;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Semantics(
        selected: selected,
        child: IconButton(
          onPressed: () => logic.handleTapTabBarButton(index),
          style: IconButton.styleFrom(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
            backgroundColor: selected ? colors.primaryContainer : Colors.transparent,
            foregroundColor: selected ? colors.onPrimaryContainer : colors.onSurfaceVariant,
            hoverColor: colors.onSurface.withValues(alpha: 0.07),
            focusColor: colors.primary.withValues(alpha: 0.16),
            iconSize: 22,
          ),
          icon: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              selected ? Icon(item.selectedIcon.icon) : item.unselectedIcon,
              const SizedBox(height: 3),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 116),
                    child: Text(
                      label,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.1,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        color: selected ? colors.onPrimaryContainer : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tabBarIcon(BuildContext context, int index) {
    if (UIConfig.isMacOS) {
      return _macTabBarIcon(context, index);
    }
    return MouseRegion(
      onEnter: (_) => logic.updateHoveringTabIndex(index),
      onExit: (_) => logic.updateHoveringTabIndex(null),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Expanded(
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: state.selectedTabIndex == index ? Border(left: BorderSide(width: 3, color: UIConfig.desktopLeftTabIconColor(context))) : null,
                ),
                child: IconButton(
                  tooltip: state.icons[index].enterNewRoute ? state.icons[index].name.name.tr : null,
                  onPressed: () => logic.handleTapTabBarButton(index),
                  icon: state.selectedTabIndex == index ? state.icons[index].selectedIcon : state.icons[index].unselectedIcon,
                  color: UIConfig.desktopLeftTabIconColor(context),
                ),
              ),
            ),
          ),
          SizedBox(
            height: UIConfig.desktopLeftTabBarTextHeight,
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: child),
                child: state.hoveringTabIndex != index
                    ? null
                    : Text(
                        state.icons[index].name.name.tr,
                        style: const TextStyle(fontSize: 12),
                        maxLines: 2,
                        overflow: TextOverflow.visible,
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDoubleColumn(BuildContext context) {
    return Scaffold(
      backgroundColor: UIConfig.backGroundColor(context),
      body: ResizableContainer(
        direction: Axis.horizontal,
        controller: logic.resizableController,
        children: [
          /// same as tablet layout, each column only keeps the safe area of the screen edge it touches,
          /// and the left column is next to the tab bar instead of the screen edge
          ResizableChild(
            child: MediaQuery.removePadding(context: context, removeLeft: true, removeRight: true, child: _leftColumn()),
            size: ResizableSize.ratio(windowService.leftColumnWidthRatio),
            minSize: 100,
          ),
          ResizableChild(
            child: MediaQuery.removePadding(context: context, removeLeft: true, child: _rightColumn()),
            size: ResizableSize.ratio(1 - windowService.leftColumnWidthRatio),
            minSize: 100,
          ),
        ],
        divider: ResizableDivider(
          thickness: 1.5,
          size: 7.5,
          color: UIConfig.layoutDividerColor(context),
        ),
      ),
    );
  }

  Widget _leftColumn() {
    return Navigator(
      key: Get.nestedKey(left),
      observers: [GetObserver(null, leftRouting), RouteDepartureObserver()],
      onGenerateInitialRoutes: (_, __) => [
        GetPageRoute(
          settings: const RouteSettings(name: Routes.desktopHome),
          page: () => DesktopHomePage(),
          popGesture: false,
          transition: Transition.fadeIn,
          showCupertinoParallax: false,
        ),
      ],
      onGenerateRoute: (settings) {
        Get.routing.args = settings.arguments;
        Get.parameters = Get.routeTree.matchRoute(settings.name!).parameters;
        return GetPageRoute(
          settings: settings,

          /// setting name may include path params
          page: Routes.pages.firstWhere((page) => settings.name!.split('?')[0] == page.name).page,

          popGesture: preferenceSetting.enableSwipeBackGesture.isTrue,
          transition: Transition.fadeIn,
          transitionDuration: UIConfig.defaultPageRouteTransitionDuration,
        );
      },
    );
  }

  Widget _rightColumn() {
    return Navigator(
      key: Get.nestedKey(right),
      observers: [GetObserver(null, rightRouting), RouteDepartureObserver()],
      onGenerateInitialRoutes: (_, __) => [
        GetPageRoute(
          settings: const RouteSettings(name: Routes.blank),
          page: () => const BlankPage(),
          popGesture: false,
          transition: Transition.fadeIn,
          showCupertinoParallax: false,
        ),
      ],
      onGenerateRoute: (settings) {
        Get.routing.args = settings.arguments;
        Get.parameters = Get.routeTree.matchRoute(settings.name!).parameters;
        return GetPageRoute(
          settings: settings,

          /// setting name may include path params
          page: Routes.pages.firstWhere((page) => settings.name!.split('?')[0] == page.name).page,

          /// do not use swipe back in tablet layout!
          popGesture: false,
          transition: Transition.fadeIn,
          transitionDuration: UIConfig.defaultPageRouteTransitionDuration,
          showCupertinoParallax: false,
        );
      },
    );
  }
}
