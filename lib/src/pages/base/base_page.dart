import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/notification/tap_menu_button_notification.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';

import '../../config/ui_config.dart';
import '../../mixin/scroll_to_top_logic_mixin.dart';
import '../../mixin/scroll_to_top_page_mixin.dart';
import '../../mixin/scroll_to_top_state_mixin.dart';
import '../../model/gallery.dart';
import '../../routes/routes.dart';
import '../../widget/eh_gallery_collection.dart';
import '../../widget/eh_gallery_list_card_.dart';
import '../../widget/gallery_viewport.dart';
import '../../widget/loading_state_indicator.dart';
import 'mac_gallery_selection_picker.dart';
import 'mac_gallery_favorites.dart';
import 'base_page_logic.dart';
import 'base_page_state.dart';

abstract class BasePage<L extends BasePageLogic, S extends BasePageState> extends StatelessWidget with Scroll2TopPageMixin {
  /// For mobile layout v2
  final bool showMenuButton;
  final bool showJumpButton;
  final bool showFilterButton;
  final bool showScroll2TopButton;
  final bool showTitle;
  final String? name;

  const BasePage({
    Key? key,
    this.showMenuButton = false,
    this.showJumpButton = false,
    this.showFilterButton = false,
    this.showScroll2TopButton = false,
    this.showTitle = false,
    this.name,
  }) : super(key: key);

  L get logic;

  S get state;

  GalleryCoverBuilder? get decorateGalleryCover => null;

  GalleryCardBuilder? get decorateGalleryCard => null;

  GalleryViewportController? get galleryViewport => null;

  Widget? buildMacGalleryTools(BuildContext context) => null;

  bool get hasAppBar => showFilterButton || showJumpButton || showMenuButton || showTitle;

  VoidCallback? get autoLoadMore {
    final source = logic;
    final load = source.autoLoadNextPage;
    if (load != null && source.state.galleries.isEmpty && source.state.nextGid != null) {
      // There is no last card to request the next page.
      WidgetsBinding.instance.addPostFrameCallback((_) => load());
    }
    return load;
  }

  @override
  Scroll2TopLogicMixin get scroll2TopLogic => logic;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  Widget build(BuildContext context) {
    return GetBuilder<L>(
      global: false,
      init: logic,
      builder: (_) => Scaffold(
        backgroundColor: UIConfig.backGroundColor(context),
        appBar: hasAppBar ? buildAppBar(context) : null,
        body: SafeArea(child: buildBody(context)),
        floatingActionButton: showScroll2TopButton ? buildFloatingActionButton() : null,
      ),
    );
  }

  AppBar? buildAppBar(BuildContext context) {
    return AppBar(
      leading: showMenuButton ? buildAppBarMenuButton(context) : null,
      title: showTitle ? Text(name!) : null,
      centerTitle: true,
      actions: buildAppBarActions(),
    );
  }

  Widget buildAppBarMenuButton(BuildContext context) {
    return IconButton(
      icon: Icon(Icons.menu, size: 20),
      onPressed: () => TapMenuButtonNotification().dispatch(context),
    );
  }

  List<Widget> buildAppBarActions() {
    return [
      if (showJumpButton && state.galleries.isNotEmpty)
        IconButton(icon: Icon(Icons.send, size: 20), onPressed: logic.handleTapJumpButton),
      if (showFilterButton) IconButton(icon: const Icon(Icons.filter_alt_outlined, size: 28), onPressed: logic.handleTapFilterButton),
    ];
  }

  Widget buildBody(BuildContext context) {
    return buildListBody(context);
  }

  Widget buildListBody(BuildContext context) {
    return GetBuilder<L>(
      id: logic.bodyId,
      global: false,
      init: logic,
      builder: (_) {
        Widget results(GalleryCardBuilder? decorateCard) => buildGalleryResults(context, decorateCard: decorateCard);
        return logic.supportsGallerySelection ? MacGallerySelectionPicker(logic: logic, tools: buildMacGalleryTools(context), results: results) : results(null);
      },
    );
  }

  Widget buildGalleryResults(BuildContext context, {GalleryCardBuilder? decorateCard}) {
    return state.galleries.isEmpty && state.loadingState != LoadingState.idle
        ? buildCenterStatusIndicator()
        : buildScrollView([buildPullDownIndicator(), buildGalleryCollection(context, decorateCard: decorateCard), buildLoadMoreIndicator()]);
  }

  Widget buildScrollView(List<Widget> slivers) {
    return NotificationListener<UserScrollNotification>(
      onNotification: logic.onUserScroll,
      child: EHWheelSpeedController(
        controller: state.scrollController,
        child: CustomScrollView(
          key: state.pageStorageKey,
          controller: state.scrollController,
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          scrollBehavior: UIConfig.scrollBehaviourWithScrollBarWithMouse,
          slivers: slivers,
        ),
      ),
    );
  }

  Widget buildCenterStatusIndicator() {
    return Center(
      child: GetBuilder<L>(
        id: logic.loadingStateId,
        global: false,
        init: logic,
        builder: (_) => LoadingStateIndicator(
          loadingState: state.loadingState,
          errorTapCallback: () {
            log.info('CenterStatusIndicator errorTapCallback => loadMore');
            logic.loadMore();
          },
          noDataTapCallback: () {
            log.info('CenterStatusIndicator noDataTapCallback => loadMore');
            logic.loadMore();
          },
        ),
      ),
    );
  }

  Widget buildPullDownIndicator() {
    return CupertinoSliverRefreshControl(
      refreshTriggerPullDistance: UIConfig.refreshTriggerPullDistance,
      onRefresh: logic.handlePullDown,
    );
  }

  Widget buildLoadMoreIndicator() {
    return SliverPadding(
      padding: const EdgeInsets.only(top: 16, bottom: 40),
      sliver: SliverToBoxAdapter(
        child: GetBuilder<L>(
          id: logic.loadingStateId,
          global: false,
          init: logic,
          builder: (_) => LoadingStateIndicator(
            loadingState: state.loadingState,
            errorTapCallback: () {
              log.info('LoadMoreIndicator errorTapCallback => loadMore');
              logic.loadMore();
            },
          ),
        ),
      ),
    );
  }

  Widget buildGalleryCollection(BuildContext context, {GalleryCardBuilder? decorateCard}) {
    return Obx(() => buildGallerySliver(context, logic.visibleGalleries, autoLoadMore, decorateCard: decorateCard));
  }

  Widget buildGallerySliver(BuildContext context, List<Gallery> galleries, VoidCallback? handleLoadMore, {int? Function(Gallery)? rankOf, GalleryCardBuilder? decorateCard}) {
    final source = logic;
    final showCardAction = UIConfig.isMacOS && decorateCard == null && state.route != Routes.history;
    final allowTabs = UIConfig.isMacOS && decorateCard == null && !styleSetting.isInMobileLayout;
    final decorate = decorateCard ?? decorateGalleryCard;
    return EHGalleryCollection(
      key: state.galleryCollectionKey,
      context: context,
      galleries: galleries,
      listMode: styleSetting.pageListMode[state.route] ?? styleSetting.listMode.value,
      loadingState: state.loadingState,
      rankOf: rankOf,
      handleTapCard: (row) {
        if (allowTabs && HardwareKeyboard.instance.isMetaPressed) {
          source.openGalleryTab(context, row);
        } else if (!UIConfig.isMacOS || source.isGalleryPageVisible(context)) {
          source.handleTapGalleryCard(row);
        }
      },
      decorateCover: decorateCard == null ? decorateGalleryCover : null,
      decorateCard: !allowTabs
          ? decorate
          : (row, index, card) => GestureDetector(
                onTertiaryTapUp: (_) => source.openGalleryTab(context, row),
                child: decorate?.call(row, index, card) ?? card,
              ),
      viewport: galleryViewport,
      addToReadLater: showCardAction && state.route != Routes.favorite ? (row, index) => source.handleAddToReadLater(context, row, index) : null,
      chooseFavorite: showCardAction && state.route == Routes.favorite
          ? (row, index, {required remove}) {
              final position = source.supportsGallerySelection ? source.gallerySelectionPosition(row, index) : null;
              if (source.supportsGallerySelection && position == null) {
                return;
              }
              showGalleryFavorites(
                context,
                logic: source,
                initialAction: remove ? GalleryFavoriteAction.remove : GalleryFavoriteAction.setCategory,
                selection: [(row: row, address: row.galleryUrl, title: row.title, position: position)],
              );
            }
          : null,
      handleLongPressCard: (gallery, position) => source.handleLongPressCard(context, gallery, position: position),
      handleSecondaryTapCard: (gallery, position) => source.handleSecondaryTapCard(context, gallery, position: position),
      handleLoadMore: handleLoadMore,
    );
  }
}
