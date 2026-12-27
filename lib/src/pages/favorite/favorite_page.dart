import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../config/ui_config.dart';
import '../../setting/favorite_setting.dart';
import '../../setting/user_setting.dart';
import '../../widget/eh_gallery_collection.dart';
import '../base/base_page.dart';
import '../base/mac_gallery_scroll_paging.dart';
import 'favorite_page_logic.dart';
import 'favorite_page_state.dart';
import 'mac_favorite_browse.dart';

class FavoritePage extends BasePage<FavoritePageLogic, FavoritePageState> {
  const FavoritePage({
    Key? key,
    bool showMenuButton = false,
    bool showTitle = false,
    String? name,
  }) : super(
          key: key,
          showMenuButton: showMenuButton,
          showJumpButton: true,
          showFilterButton: true,
          showScroll2TopButton: true,
          showTitle: showTitle,
          name: name,
        );

  @override
  FavoritePageLogic get logic => Get.isRegistered<FavoritePageLogic>() ? Get.find<FavoritePageLogic>() : Get.put(FavoritePageLogic(), permanent: true);

  @override
  FavoritePageState get state => Get.find<FavoritePageLogic>().state;

  // Keep the filter controls in the scrollable list when scaled labels need room.
  bool _pinTools(BuildContext context) => MediaQuery.sizeOf(context).height >= MediaQuery.textScalerOf(context).scale(440);

  @override
  Widget? buildMacGalleryTools(BuildContext context) => userSetting.hasLoggedIn() && _pinTools(context) ? MacFavoriteLoadedTools(logic: logic) : null;

  @override
  AppBar? buildAppBar(BuildContext context) {
    if (!UIConfig.isMacOS) {
      return super.buildAppBar(context);
    }
    final folder = state.searchConfig.searchFavoriteCategoryIndex;
    final queryHeight = max(44.0, MediaQuery.textScalerOf(context).scale(14) * 1.5 + 24);
    final loggedIn = userSetting.hasLoggedIn();
    final order = state.favoriteSortOrder;
    return AppBar(
      leading: showMenuButton ? buildAppBarMenuButton(context) : null,
      centerTitle: false,
      toolbarHeight: 46,
      titleSpacing: showMenuButton ? 0 : 12,
      titleTextStyle: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      actionsIconTheme: IconThemeData(size: 20, color: Theme.of(context).colorScheme.onSurfaceVariant),
      title: MacFavoriteFolderTitle(
          title: folder == null || folder < 0
              ? Text('favoriteAllFolders'.tr, maxLines: 1, overflow: TextOverflow.ellipsis)
              : Obx(() => Text(favoriteSetting.favoriteTagNames.elementAtOrNull(folder) ?? 'favorite'.tr, maxLines: 1, overflow: TextOverflow.ellipsis))),
      actions: [
        IconButton(tooltip: 'jumpToDate'.tr, icon: const Icon(Icons.calendar_today_outlined), onPressed: loggedIn ? logic.handleTapJumpButton : null),
        IconButton(
          tooltip: ['favoriteSiteOrder'.tr, if (order != null) order.name.tr].join(' · '),
          icon: const Icon(Icons.sort),
          onPressed: loggedIn ? logic.handleChangeSortOrder : null,
        ),
        IconButton(tooltip: 'filter'.tr, icon: const Icon(Icons.filter_alt_outlined), onPressed: logic.handleTapFilterButton),
      ],
      bottom: PreferredSize(
        preferredSize: Size.fromHeight(queryHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
          child: MacFavoriteQueryField(logic: logic, enabled: loggedIn),
        ),
      ),
    );
  }

  @override
  Widget buildGalleryResults(BuildContext context, {GalleryCardBuilder? decorateCard}) {
    if (!UIConfig.isMacOS) {
      return super.buildGalleryResults(context, decorateCard: decorateCard);
    }
    final scrollView = buildScrollView([
      buildPullDownIndicator(),
      if (userSetting.hasLoggedIn())
        SliverToBoxAdapter(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (!_pinTools(context)) Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: MacFavoriteLoadedTools(logic: logic)),
            MacFavoriteRange(logic: logic),
          ]),
        ),
      if (logic.visibleGalleries.isNotEmpty) Obx(() => buildGallerySliver(context, logic.visibleGalleries, null, decorateCard: decorateCard)),
      SliverToBoxAdapter(
        child: GetBuilder<FavoritePageLogic>(
          init: logic,
          global: false,
          id: logic.loadingStateId,
          builder: (_) => MacFavoritePageNavigation(logic: logic),
        ),
      ),
    ]);
    return MacGalleryScrollPaging(logic: logic, child: scrollView);
  }

  @override
  List<Widget> buildAppBarActions() {
    return [
      if (state.galleries.isNotEmpty) IconButton(icon: Icon(Icons.send, size: 20), onPressed: logic.handleTapJumpButton),
      if (state.galleries.isNotEmpty) IconButton(icon: const Icon(Icons.sort), onPressed: logic.handleChangeSortOrder),
      IconButton(icon: const Icon(Icons.filter_alt_outlined, size: 28), onPressed: logic.handleTapFilterButton),
    ];
  }
}
