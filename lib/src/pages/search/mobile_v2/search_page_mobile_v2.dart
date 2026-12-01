import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_state.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/uuid_util.dart';

import '../../base/base_page.dart';
import '../../layout/macos_page_scroll.dart';
import '../mixin/search_page_mixin.dart';
import '../mixin/new_search_argument.dart';
import '../mixin/search_page_state_mixin.dart';
import '../quick_search/quick_search_page.dart';
import '../search_resume_controls.dart';

class SearchPageMobileV2 extends BasePage<SearchPageMobileV2Logic, SearchPageMobileV2State>
    with SearchPageMixin<SearchPageMobileV2Logic, SearchPageMobileV2State> {
  final String tag = newUUID();
  final GlobalKey<ScaffoldState> scaffoldKey = GlobalKey();
  SearchPageMobileV2({Key? key, NewSearchArgument? argument}) : super(key: key, showJumpButton: true, showScroll2TopButton: true) {
    logic = Get.put(SearchPageMobileV2Logic(argument), tag: tag);
    state = logic.state;
  }

  @override
  late final SearchPageMobileV2Logic logic;

  @override
  late final SearchPageMobileV2State state;

  @override
  Widget build(BuildContext context) {
    return GetBuilder<SearchPageMobileV2Logic>(
      global: false,
      init: logic,
      builder: (_) => Obx(() {
        final page = Scaffold(
          key: scaffoldKey,
          appBar: buildAppBar(context),
          drawerEdgeDragWidth: preferenceSetting.drawerGestureEdgeWidth.value.toDouble(),
          endDrawer: const Drawer(width: 278, child: QuickSearchPage(inDrawer: true)),
          endDrawerEnableOpenDragGesture: preferenceSetting.enableQuickSearchDrawerGesture.isTrue,
          // The result tree becomes accessible again when a stacked manager and its drawer close.
          body: Semantics(container: UIConfig.isMacOS, child: SafeArea(child: buildBody(context))),
          floatingActionButton: buildFloatingActionButton(),
          resizeToAvoidBottomInset: false,
        );
        return UIConfig.isMacOS ? SearchResumePane(logic: logic, child: page) : page;
      }),
    );
  }

  @override
  AppBar? buildAppBar(BuildContext context) {
    return AppBar(
      leading: GestureDetector(
        child: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => backRoute(currentRoute: Routes.mobileV2Search),
        ),
        onLongPress: () => untilRoute(currentRoute: Routes.mobileV2Search, predicate: (route) => route.isFirst),
      ),
      title: state.totalCount == null ? null : Text(state.totalCount!.toPrintString()),
      titleSpacing: 0,
      titleTextStyle: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 16),
      bottom: PreferredSize(child: buildSearchField(), preferredSize: const Size(double.infinity, UIConfig.mobileV2SearchBarHeight)),
      actions: buildActionButtons(context, visualDensity: const VisualDensity(horizontal: -4)),
    );
  }

  @override
  Widget buildBody(BuildContext context) {
    return Column(
      children: [
        if (state.bodyType == SearchPageBodyType.suggestionAndHistory)
          GetBuilder<SearchPageMobileV2Logic>(
            id: logic.suggestionBodyId,
            global: false,
            init: logic,
            builder: (_) => state.inputGalleryUrl == null && state.inputGalleryImagePageUrl == null
                ? Expanded(child: buildSuggestionAndHistoryBody(context))
                : buildOpenGalleryArea(),
          )
        else if (state.hasSearched)
          Expanded(
            child: GetBuilder<SearchPageMobileV2Logic>(
              id: logic.galleryBodyId,
              global: false,
              init: logic,
              builder: (_) {
                final results = super.buildBody(context);
                return UIConfig.isMacOS && logic.isGalleryQuery
                    ? MacosPageScroll(
                        controller: state.scrollController,
                        route: state.route,
                        enabled: () => !state.searchFieldFocusNode.hasFocus,
                        onPageScroll: logic.userScrolledResults,
                        child: results,
                      )
                    : results;
              },
            ),
          ),
      ],
    );
  }
}
