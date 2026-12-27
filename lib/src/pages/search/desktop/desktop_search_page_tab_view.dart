import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_tab_logic.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_tab_state.dart';

import '../../../config/ui_config.dart';
import '../../base/base_page.dart';
import '../../layout/macos_page_scroll.dart';
import '../mixin/search_page_mixin.dart';
import '../mixin/search_page_state_mixin.dart';
import '../search_resume_controls.dart';
import 'macos_search_workspace.dart';

class DesktopSearchPageTabView extends BasePage<DesktopSearchPageTabLogic, DesktopSearchPageTabState>
    with SearchPageMixin<DesktopSearchPageTabLogic, DesktopSearchPageTabState> {
  const DesktopSearchPageTabView({Key? key, required this.logic}) : super(key: key, showJumpButton: true, showScroll2TopButton: true);

  @override
  final DesktopSearchPageTabLogic logic;

  @override
  DesktopSearchPageTabState get state => logic.state;

  @override
  Widget? buildMacGalleryTools(BuildContext context) =>
      usesMacosSearchWorkspace && (state.totalCount != null || logic.canChoosePublishDateOrder) ? MacSearchResultTools(logic: logic) : null;

  @override
  AppBar? buildAppBar(BuildContext context) => null;

  @override
  Widget buildBody(BuildContext context) {
    if (usesMacosSearchWorkspace) {
      return MacosPageScroll(
        controller: state.scrollController,
        route: state.route,
        onPageScroll: logic.userScrolledResults,
        enabled: () =>
            state.hasSearched && logic.isGalleryQuery && !logic.suggestionsOpen.value && !state.searchFieldFocusNode.hasFocus && !logic.hasComposingDraft,
        child: SearchResumePane(
          logic: logic,
          child: MacosSearchWorkspace(
            logic: logic,
            results: state.hasSearched
                ? GetBuilder<DesktopSearchPageTabLogic>(
                    global: false,
                    init: logic,
                    id: logic.galleryBodyId,
                    builder: (_) => super.buildBody(context),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      );
    }
    return Column(
      children: [
        buildHeader(context),
        if (state.bodyType == SearchPageBodyType.suggestionAndHistory)
          GetBuilder<DesktopSearchPageTabLogic>(
            global: false,
            init: logic,
            id: logic.suggestionBodyId,
            builder: (_) => state.inputGalleryUrl == null && state.inputGalleryImagePageUrl == null
                ? Expanded(child: buildSuggestionAndHistoryBody(context))
                : buildOpenGalleryArea(),
          )
        else if (state.hasSearched)
          Expanded(
            child: GetBuilder<DesktopSearchPageTabLogic>(
              global: false,
              init: logic,
              id: logic.galleryBodyId,
              builder: (_) => super.buildBody(context),
            ),
          ),
      ],
    );
  }

  Widget buildHeader(BuildContext context) {
    return Container(
      height: UIConfig.desktopSearchBarHeight,
      margin: const EdgeInsets.only(left: 2, right: 2),
      child: Row(
        children: [
          Expanded(child: buildSearchField().marginOnly(left: 8)),
          ...buildActionButtons(context, compactSize: UIConfig.desktopSearchBarHeight, spacing: 4),
        ],
      ),
    );
  }
}
