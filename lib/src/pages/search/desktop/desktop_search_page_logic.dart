import 'dart:math';

import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_state.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';

import '../../../config/ui_config.dart';
import '../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../setting/eh_setting.dart';
import '../../../setting/preference_setting.dart';
import '../../../utils/uuid_util.dart';
import 'desktop_search_page_tab_logic.dart';
import 'desktop_search_page_tab_view.dart';

class DesktopSearchPageLogic extends GetxController with Scroll2TopLogicMixin {
  final String pageId = 'pageId';
  final String tabBarId = 'tabBarId';
  final String tabViewId = 'tabViewId';

  final DesktopSearchPageState state = DesktopSearchPageState();

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  DesktopSearchPageTabLogic get currentTabLogic => state.tabLogics[state.currentTabIndex];

  @override
  void onClose() {
    // Each tab owns its results controller, including the one exposed by scroll2TopState.
    scroll2TopSettingWorker?.dispose();
    state.tabController.dispose();
    state.pageController.dispose();
    for (final tab in state.tabLogics) {
      tab.onDelete();
    }
  }

  void handleClearAndRefresh() {
    state.tabLogics[state.currentTabIndex].handleClearAndRefresh();
  }

  void handleTapTab(int index) {
    if (index == state.currentTabIndex) {
      return;
    }

    if (usesMacosSearchWorkspace) {
      currentTabLogic.setWorkspaceTabActive(false);
      currentTabLogic.leaveGallerySelection();
      currentTabLogic.dismissSuggestions();
      state.currentTabIndex = index;
      currentTabLogic.setWorkspaceTabActive(true);
      _showCurrentTab();
      return;
    }

    state.currentTabIndex = index;
    updateSafely([tabBarId]);
    jump2Index(state.currentTabIndex);
  }

  void onPageChanged(int index) {
    state.currentTabIndex = index;
    updateSafely([tabBarId]);
  }

  Future<void> openSavedSearch(String name, SearchConfig config) async {
    if (isClosed || currentTabLogic.isClosed) {
      return;
    }
    final snapshot = config.copyWith();
    currentTabLogic.dismissSuggestions();

    for (final tab in [currentTabLogic, ...state.tabLogics.where((tab) => tab != currentTabLogic)]) {
      if (tab.canReuseFor(snapshot)) {
        tab.restoreSavedSearch(name, snapshot);
        handleTapTab(state.tabLogics.indexOf(tab));
        tab.workspaceFocus.requestFocus();
        return;
      }
    }
    addNewTab(rewriteSearchConfig: snapshot, savedSearchName: name);
    currentTabLogic.workspaceFocus.requestFocus();
  }

  void addNewTab({
    String? keyword,
    SearchConfig? rewriteSearchConfig,
    SearchResumeSite? searchSite,
    bool loadImmediately = true,
    String? savedSearchName,
    SearchResumePosition? resumePosition,
  }) {
    if (usesMacosSearchWorkspace) {
      currentTabLogic.setWorkspaceTabActive(false);
      currentTabLogic.leaveGallerySelection();
      currentTabLogic.dismissSuggestions();
    }
    DesktopSearchPageTabLogic newTabLogic = DesktopSearchPageTabLogic(
      NewSearchArgument(
        keyword: keyword,
        keywordSearchBehaviour: preferenceSetting.searchBehaviour.value,
        rewriteSearchConfig: rewriteSearchConfig,
        searchSite: searchSite,
        resumePosition: resumePosition,
        resumeSiteRevision: resumePosition == null ? null : ehSetting.siteRevision,
      ),
      loadImmediately,
      savedSearchName: savedSearchName,
    );

    state.tabLogics.add(newTabLogic);
    state.tabs.add(DesktopSearchPageTabView(key: ValueKey(newUUID()), logic: newTabLogic));

    state.currentTabIndex = state.tabs.length - 1;
    if (usesMacosSearchWorkspace) {
      _showCurrentTab();
      return;
    }
    state.pageController = PageController(initialPage: state.currentTabIndex);
    state.tabViewKey = Key(newUUID());
    updateSafely([pageId]);

    state.tabController.jumpTo(state.tabController.position.maxScrollExtent);
  }

  void deleteTab(int index) {
    if (state.tabLogics.length == 1) {
      return;
    }

    state.tabLogics.removeAt(index).onDelete();
    state.tabs.removeAt(index);

    if (usesMacosSearchWorkspace) {
      state.currentTabIndex = index < state.currentTabIndex ? state.currentTabIndex - 1 : min(state.currentTabIndex, state.tabs.length - 1);
      currentTabLogic.setWorkspaceTabActive(true);
      _showCurrentTab();
      return;
    }

    if (index == state.currentTabIndex) {
      state.currentTabIndex = min(state.tabs.length - 1, state.currentTabIndex);
      state.pageController = PageController(initialPage: state.currentTabIndex);
      state.tabViewKey = Key(newUUID());
      updateSafely([pageId]);
    }

    if (index < state.currentTabIndex) {
      state.currentTabIndex = state.currentTabIndex - 1;
      state.pageController = PageController(initialPage: state.currentTabIndex);
      updateSafely([pageId]);
    }

    updateSafely([pageId]);
  }

  void jump2Index(int index) {
    return state.pageController.jumpToPage(index);
  }

  void _showCurrentTab() {
    updateSafely([tabBarId, tabViewId, scroll2TopButtonId]);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isClosed || !state.tabController.hasClients) {
        return;
      }
      final position = state.tabController.position;
      if (!position.hasContentDimensions) {
        return;
      }
      const width = UIConfig.desktopSearchTabWidth + UIConfig.desktopSearchTabDividerWidth;
      final start = state.currentTabIndex * width;
      final end = start + width;
      if (start < position.pixels) {
        position.jumpTo(start.clamp(0, position.maxScrollExtent));
      } else if (end > position.pixels + position.viewportDimension) {
        position.jumpTo((end - position.viewportDimension).clamp(0, position.maxScrollExtent));
      }
    });
  }
}
