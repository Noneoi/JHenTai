import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_state.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/utils/route_util.dart';

import '../../../mixin/double_tap_to_refresh_logic_mixin.dart';
import '../../../setting/preference_setting.dart';
import '../../gallery/dashboard/dashboard_page_logic.dart';

class MobileLayoutPageV2Logic extends GetxController with DoubleTapToRefreshLogicMixin {
  final String bodyId = 'bodyId';
  final String tabBarId = 'tabBarId';
  final String bottomNavigationBarId = 'bottomNavigationBarId';

  @override
  final MobileLayoutPageV2State state = MobileLayoutPageV2State();

  Worker? hideBottomBarLister;
  Worker? simpleModeLister;

  @override
  void onReady() {
    super.onReady();

    /// If user hideBottomBar, reset the selected navigation index to 0
    hideBottomBarLister = ever(preferenceSetting.hideBottomBar, (_) {
      if (preferenceSetting.hideBottomBar.isTrue) {
        handleTapNavigationBarButton(0);
      }
    });

    simpleModeLister = ever(preferenceSetting.simpleDashboardMode, (_) {
      _cancelHiddenDashboardRanklist();
      update([bodyId]);
    });
  }

  @override
  void onClose() {
    super.onClose();
    hideBottomBarLister?.dispose();
    simpleModeLister?.dispose();
    state.scrollController.dispose();
    state.selectedHomeRoute.dispose();
    state.ranklistTabSelected.dispose();
  }

  void handleTapTabBarButton(int index) {
    if (state.icons[index].enterNewRoute) {
      if (Get.isRegistered<DashboardPageLogic>()) {
        Get.find<DashboardPageLogic>().cancelRanklistLoad();
      }
      MobileLayoutPageV2State.scaffoldKey.currentState?.closeDrawer();
      toRoute(state.icons[index].routeName);
      return;
    }

    // make sure we are at the home tab
    if (state.selectedNavigationIndex != 0) {
      state.selectedNavigationIndex = 0;
      updateSafely([bodyId, bottomNavigationBarId]);
    }

    state.icons[index].shouldRender = true;

    final prevIndex = state.selectedDrawerTabIndex;
    final pinned = state.pinnedIndex;
    if (index == pinned && prevIndex != index) {
      state.previousHomeIndex = prevIndex;
    }
    state.selectedDrawerTabIndex = index;
    if (prevIndex != index || pinned != null) {
      _cancelHiddenDashboardRanklist();
      MobileLayoutPageV2State.scaffoldKey.currentState?.closeDrawer();
      update([bodyId, if (pinned != null) ...[bottomNavigationBarId, tabBarId]]);
    }
  }

  void handleTapTabBarButtonByRouteName(String routeName) {
    int? index = state.icons.firstIndexWhereOrNull((icon) => icon.routeName == routeName);
    if (index == null) {
      return;
    }

    handleTapTabBarButton(index);
  }

  void handleTapNavigationBarButton(int index) {
    final pinned = state.pinnedIndex;
    if (index == 3) {
      if (pinned == null) {
        return;
      }
      if (state.selectedDestination != 3) {
        handleTapTabBarButton(pinned);
        return;
      }
      handleTap2Scroll2Top(state.icons[pinned].scrollController?.call());
      return;
    }
    if (index == 0 && state.selectedDrawerTabIndex == pinned) {
      handleTapTabBarButton(state.previousHomeIndex == pinned ? 0 : state.previousHomeIndex);
      return;
    }
    if (index != state.selectedNavigationIndex) {
      state.selectedNavigationIndex = index;
      _cancelHiddenDashboardRanklist();
      updateSafely([bodyId, bottomNavigationBarId]);
      return;
    }

    if (index == 0) {
      ScrollController? scrollController = state.icons[state.selectedDrawerTabIndex].scrollController?.call();
      handleTap2Scroll2Top(scrollController);
    }
  }

  void _cancelHiddenDashboardRanklist() {
    if ((state.selectedNavigationIndex != 0 ||
            state.icons[state.selectedDrawerTabIndex].routeName != Routes.dashboard ||
            preferenceSetting.simpleDashboardMode.isTrue) &&
        Get.isRegistered<DashboardPageLogic>()) {
      Get.find<DashboardPageLogic>().cancelRanklistLoad();
    }
  }
}
