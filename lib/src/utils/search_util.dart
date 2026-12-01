import 'package:get/get.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../config/ui_config.dart';
import '../model/jh_layout.dart';
import '../model/search_config.dart';
import '../model/search_resume_position.dart';
import '../pages/search/desktop/desktop_search_page_logic.dart';
import '../pages/search/desktop/desktop_search_page_tab_logic.dart';
import '../pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import '../routes/routes.dart';
import '../setting/eh_setting.dart';
import '../setting/preference_setting.dart';
import '../setting/style_setting.dart';
import '../widget/eh_search_config_dialog.dart';

Future<void> newSearch({
  String? keyword,
  SearchConfig? rewriteSearchConfig,
  bool forceNewRoute = false,
  String? savedSearchName,
  SearchResumeSite? searchSite,
}) async {
  assert(searchSite == null || forceNewRoute);
  assert(keyword != null || rewriteSearchConfig != null);

  switch (styleSetting.actualLayout) {
    case LayoutMode.desktop:
      if (!isRouteAtTop(Routes.desktopSearch)) {
        toRoute(Routes.desktopSearch);
      }

      DesktopSearchPageLogic desktopSearchPageLogic = Get.find<DesktopSearchPageLogic>();
      if (usesMacosSearchWorkspace && savedSearchName != null && rewriteSearchConfig != null) {
        await desktopSearchPageLogic.openSavedSearch(savedSearchName, rewriteSearchConfig);
      } else if (forceNewRoute) {
        desktopSearchPageLogic.addNewTab(keyword: keyword, rewriteSearchConfig: rewriteSearchConfig, searchSite: searchSite);
      } else if (usesMacosSearchWorkspace) {
        await desktopSearchPageLogic.currentTabLogic.searchFromLink(keyword: keyword, config: rewriteSearchConfig);
      } else {
        await desktopSearchPageLogic.currentTabLogic.state.searchConfigInitCompleter.future;
        if (rewriteSearchConfig != null) {
          desktopSearchPageLogic.currentTabLogic.state.searchConfig = rewriteSearchConfig;
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritAll) {
          desktopSearchPageLogic.currentTabLogic.state.searchConfig.keyword = keyword;
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritPartially) {
          desktopSearchPageLogic.currentTabLogic.state.searchConfig.keyword = keyword;
          desktopSearchPageLogic.currentTabLogic.state.searchConfig.tags?.clear();
          desktopSearchPageLogic.currentTabLogic.state.searchConfig.language = null;
          desktopSearchPageLogic.currentTabLogic.state.searchConfig.enableAllCategories();
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.none) {
          desktopSearchPageLogic.currentTabLogic.state.searchConfig = SearchConfig(keyword: keyword);
        }
        desktopSearchPageLogic.handleClearAndRefresh();
      }
      return;
    case LayoutMode.mobileV2:
    case LayoutMode.tabletV2:
      if (SearchPageMobileV2Logic.current == null) {
        toRoute(
          Routes.mobileV2Search,
          arguments: NewSearchArgument(
            keyword: keyword,
            keywordSearchBehaviour: preferenceSetting.searchBehaviour.value,
            rewriteSearchConfig: rewriteSearchConfig,
            searchSite: searchSite,
          ),
        );
        return;
      }

      // A new Mac search owns its controller, even while the previous page is waiting.
      if (SearchPageMobileV2Logic.current!.state.loadingState == LoadingState.loading && !(UIConfig.isMacOS && forceNewRoute)) {
        return;
      }

      if (isRouteAtTop(Routes.mobileV2Search) && !forceNewRoute) {
        final logic = SearchPageMobileV2Logic.current!;
        await logic.state.searchConfigInitCompleter.future;
        if (logic.isClosed || SearchPageMobileV2Logic.current != logic) {
          return;
        }
        logic.endTemporarySearchFiltersForReplacement();
        if (rewriteSearchConfig != null) {
          logic.state.searchConfig = rewriteSearchConfig;
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritAll) {
          logic.state.searchConfig.keyword = keyword;
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritPartially) {
          logic.state.searchConfig.keyword = keyword;
          logic.state.searchConfig.tags?.clear();
          logic.state.searchConfig.language = null;
          logic.state.searchConfig.enableAllCategories();
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.none) {
          logic.state.searchConfig = SearchConfig(keyword: keyword);
        }
        logic.handleClearAndRefresh();
        return;
      }

      toRoute(
        Routes.mobileV2Search,
        arguments: NewSearchArgument(
          keyword: keyword,
          keywordSearchBehaviour: preferenceSetting.searchBehaviour.value,
          rewriteSearchConfig: rewriteSearchConfig,
          searchSite: searchSite,
        ),
        preventDuplicates: false,
      );
      return;
    default:
      return;
  }
}

void openSearchResumePosition(SearchResumePosition position) {
  if (!UIConfig.isMacOS) {
    return;
  }
  switch (styleSetting.actualLayout) {
    case LayoutMode.desktop:
      if (!isRouteAtTop(Routes.desktopSearch)) {
        toRoute(Routes.desktopSearch);
      }
      final workspace = Get.find<DesktopSearchPageLogic>();
      workspace.addNewTab(resumePosition: position);
      workspace.currentTabLogic.workspaceFocus.requestFocus();
    case LayoutMode.mobileV2:
    case LayoutMode.tabletV2:
      toRoute(
        Routes.mobileV2Search,
        arguments: NewSearchArgument(resumePosition: position, resumeSiteRevision: ehSetting.siteRevision),
        preventDuplicates: false,
      );
    default:
      return;
  }
}

Future<void> handleAddQuickSearch() async {
  SearchConfig? originalConfig;
  if (styleSetting.actualLayout == LayoutMode.desktop) {
    final tab = Get.find<DesktopSearchPageLogic>().currentTabLogic;
    if (usesMacosSearchWorkspace) {
      await tab.initialQueryReady;
      if (tab.isClosed) {
        return;
      }
      originalConfig = tab.quickSearchSnapshot;
    } else {
      originalConfig = tab.state.searchConfig;
    }
  }
  if (styleSetting.isInV2Layout) {
    originalConfig = SearchPageMobileV2Logic.current?.state.searchConfig;
  }

  Map<String, dynamic>? result = await Get.dialog(
    EHSearchConfigDialog(quickSearchName: originalConfig?.computeFullKeywords(), searchConfig: originalConfig, type: EHSearchConfigDialogType.add),
  );

  if (result == null) {
    return;
  }

  String quickSearchName = result['quickSearchName'];
  SearchConfig searchConfig = result['searchConfig'];
  await quickSearchService.addQuickSearch(quickSearchName, searchConfig);
}
