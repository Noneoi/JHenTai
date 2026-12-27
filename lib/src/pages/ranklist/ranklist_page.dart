import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/base/base_page.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';

import '../../config/ui_config.dart';
import '../../setting/style_setting.dart';
import '../../utils/route_util.dart';
import '../../widget/loading_state_indicator.dart';
import 'ranklist_scan_status.dart';
import 'ranklist_scroll_intent.dart';
import 'ranklist_filter_bar.dart';

class RanklistPage extends BasePage<RanklistPageLogic, RanklistPageState> {
  /// Null when the ranking is a route of its own.
  final ValueListenable<bool>? tabSelected;

  const RanklistPage({
    Key? key,
    this.tabSelected,
    bool showMenuButton = false,
    bool showTitle = false,
    bool showScroll2TopButton = true,
  }) : super(
          key: key,
          showMenuButton: showMenuButton,
          showTitle: showTitle,
          showJumpButton: true,
          showScroll2TopButton: showScroll2TopButton,
        );

  @override
  RanklistPageLogic get logic => Get.isRegistered<RanklistPageLogic>() ? Get.find<RanklistPageLogic>() : Get.put(RanklistPageLogic(), permanent: true);

  @override
  RanklistPageState get state => Get.find<RanklistPageLogic>().state;

  bool get _macFilters => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  String _periodLabel(RanklistType type) => switch (type) {
        RanklistType.day => 'rankDaily'.tr,
        RanklistType.month => 'rankMonthly'.tr,
        RanklistType.year => 'rankYearly'.tr,
        RanklistType.allTime => 'rankAllTime'.tr,
      };

  @override
  AppBar? buildAppBar(BuildContext context) {
    if (_macFilters) {
      return AppBar(
        toolbarHeight: 46,
        leading: showMenuButton ? buildAppBarMenuButton(context) : null,
        centerTitle: true,
        title: PopupMenuButton<RanklistType>(
          tooltip: 'rankPeriod'.tr,
          initialValue: state.ranklistType,
          position: PopupMenuPosition.under,
          onSelected: logic.handleChangeRanklist,
          itemBuilder: (_) => [
            for (final type in RanklistType.values.reversed) PopupMenuItem(value: type, child: Text(_periodLabel(type))),
          ],
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                  child: Text(_periodLabel(state.ranklistType), style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
              const Icon(Icons.arrow_drop_down),
            ],
          ),
        ),
        actions: [
          GetBuilder<RanklistPageLogic>(
            global: false,
            init: logic,
            id: logic.refreshStateId,
            builder: (_) => IconButton(
              tooltip: 'refresh'.tr,
              onPressed: state.refreshState == LoadingState.loading ? null : logic.handleRefresh,
              icon: state.refreshState == LoadingState.loading
                  ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh, size: 20),
            ),
          ),
          if (state.pageCount > 0) IconButton(tooltip: 'jumpPageTo'.tr, icon: const Icon(Icons.send, size: 20), onPressed: logic.handleTapJumpButton),
        ],
      );
    }
    return AppBar(
      title: Text('${state.ranklistType.name.tr} ${'ranklist'.tr}'),
      centerTitle: true,
      leading: showMenuButton ? super.buildAppBarMenuButton(context) : null,
      actions: [
        ...super.buildAppBarActions(),
        PopupMenuButton(
          tooltip: '',
          initialValue: state.ranklistType,
          onSelected: logic.handleChangeRanklist,
          itemBuilder: (BuildContext context) => <PopupMenuEntry<RanklistType>>[
            PopupMenuItem<RanklistType>(value: RanklistType.allTime, child: Center(child: Text('allTime'.tr))),
            PopupMenuItem<RanklistType>(value: RanklistType.year, child: Center(child: Text('year'.tr))),
            PopupMenuItem<RanklistType>(value: RanklistType.month, child: Center(child: Text('month'.tr))),
            PopupMenuItem<RanklistType>(value: RanklistType.day, child: Center(child: Text('day'.tr))),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => _macFilters ? _MacRanklist(page: this, logic: logic) : super.build(context);
}

class _MacRanklist extends StatefulWidget {
  const _MacRanklist({required this.page, required this.logic});

  final RanklistPage page;
  final RanklistPageLogic logic;

  @override
  State<_MacRanklist> createState() => _MacRanklistState();
}

class _MacRanklistState extends State<_MacRanklist> {
  final _owner = Object();
  ModalRoute<dynamic>? _route;
  VoidCallback? _unwatchRoute;
  bool _pageVisible = false;
  bool? _visible;
  (int, int, Object)? _measurement;

  RanklistPageLogic get logic => widget.logic;
  RanklistPageState get state => logic.state;

  @override
  void initState() {
    super.initState();
    widget.page.tabSelected?.addListener(_syncVisibility);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route) {
      _unwatchRoute?.call();
      _route = route;
      if (route != null) {
        _unwatchRoute = RouteDepartureObserver.watchPageVisibility(route, (visible) {
          _pageVisible = visible;
          _syncVisibility();
        });
      }
    }
  }

  @override
  void didUpdateWidget(_MacRanklist oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page.tabSelected != widget.page.tabSelected) {
      oldWidget.page.tabSelected?.removeListener(_syncVisibility);
      widget.page.tabSelected?.addListener(_syncVisibility);
      _syncVisibility();
    }
  }

  void _syncVisibility() {
    // A queued send can be due before Flutter rebuilds the newly selected tab.
    final visible = (widget.page.tabSelected?.value ?? true) && _pageVisible;
    if (_visible == visible) {
      return;
    }
    _visible = visible;
    _measurement = null;
    if (!visible) {
      logic.setRanklistVisibility(_owner, visible: false);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _visible == true) {
        logic.setRanklistVisibility(_owner, visible: true);
      }
    });
  }

  @override
  void dispose() {
    widget.page.tabSelected?.removeListener(_syncVisibility);
    _unwatchRoute?.call();
    logic.setRanklistVisibility(_owner, visible: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    return GetBuilder<RanklistPageLogic>(
      global: false,
      init: logic,
      builder: (_) => LayoutBuilder(builder: (context, constraints) {
        return Scaffold(
          backgroundColor: UIConfig.backGroundColor(context),
          appBar: page.buildAppBar(context),
          body: SafeArea(child: _buildResults(context)),
          floatingActionButton: page.showScroll2TopButton ? page.buildFloatingActionButton() : null,
          bottomNavigationBar: GetBuilder<RanklistPageLogic>(
            init: logic,
            global: false,
            id: logic.scanProgressId,
            builder: (_) => TickerMode(
              enabled: page.tabSelected?.value ?? true,
              child: RanklistScanStatus(logic: logic, owner: _owner, maxHeight: constraints.maxHeight * 0.45),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildResults(BuildContext context) {
    final page = widget.page;
    final filtering = state.filters.isNotEmpty;
    final revision = state.filterRevision;
    final firstPagePending = state.galleries.isEmpty && state.scannedPageCount == 0;
    final results = state.visibleGalleries;
    final emptyMessage = filtering
        ? (state.filterStatus == RanklistFilterStatus.complete ? 'rankNoMatchesComplete' : 'rankNoMatches')
        : (state.galleries.isEmpty ? 'noData' : 'rankAllHidden');
    final gallerySliver = results.isEmpty
        ? SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 20, 12, 8),
              child: Text(emptyMessage.tr, textAlign: TextAlign.center),
            ),
          )
        : Obx(
            () => page.buildGallerySliver(
              context,
              results,
              filtering ? null : () => logic.handleAutomaticLoadMore(owner: _owner, revision: revision),
              rankOf: state.rankOf,
            ),
            key: ValueKey(state.filters.length),
          );
    return RanklistScrollIntent(
      logic: logic,
      owner: _owner,
      child: page.buildScrollView([
        page.buildPullDownIndicator(),
        SliverToBoxAdapter(child: RanklistFilterBar(logic: logic)),
        if (firstPagePending)
          SliverFillRemaining(hasScrollBody: false, child: page.buildCenterStatusIndicator())
        else ...[
          if (filtering) _measureResults(gallerySliver, revision) else gallerySliver,
          if (filtering || results.isEmpty || (logic.automaticLoadPaused && state.loadingState == LoadingState.idle))
            _buildPageButtons()
          else
            page.buildLoadMoreIndicator(),
        ],
      ]),
    );
  }

  // The preceding slivers consume only the part of the viewport where they are
  // still painted. Scrolling the filter bar offscreen frees that space for cards.
  Widget _measureResults(Widget gallerySliver, int revision) {
    return Obx(() {
      final mode = styleSetting.pageListMode[state.route] ?? styleSetting.listMode.value;
      final fixedColumns = styleSetting.crossAxisCountInWaterFallFlow.value;
      return SliverLayoutBuilder(builder: (context, constraints) {
        final height = constraints.remainingPaintExtent;
        var columns = 1;
        double rowHeight;
        switch (mode) {
          case ListMode.listWithTags:
          case ListMode.flat:
            rowHeight = UIConfig.galleryCardHeight + 10;
          case ListMode.listWithoutTags:
          case ListMode.flatWithoutTags:
            rowHeight = UIConfig.galleryCardHeightWithoutTags + 10;
          default:
            final big = mode == ListMode.waterfallFlowBig;
            final width = max(1.0, constraints.crossAxisExtent - 20);
            final maxWidth = big ? UIConfig.waterFallFlowCardWidthBig : UIConfig.waterFallFlowCardWidthSmall;
            columns = fixedColumns ?? max(1, (width / (maxWidth + 5)).ceil());
            final tileWidth = max(1.0, (width - (columns - 1) * 5) / columns - 8);
            final cover = state.visibleGalleries.firstOrNull?.cover;
            final ratio = (cover?.height ?? 200) / max(1.0, cover?.width ?? 150);
            final coverHeight = min(tileWidth * ratio, big ? UIConfig.waterFallFlowCardMaxHeightBig : UIConfig.waterFallFlowCardMaxHeightSmall);
            rowHeight = coverHeight +
                (big
                    ? UIConfig.waterFallFlowCardInfoHeight
                    : mode == ListMode.waterfallFlowMedium
                        ? 20
                        : 0) +
                (big ? 18 : 13);
        }
        final count = columns * max<int>(1, (height / rowHeight).ceil());
        final results = state.visibleGalleries;
        final measurement = (revision, count, results);
        if (_visible == true && _measurement != measurement) {
          _measurement = measurement;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !context.mounted || _visible != true || _measurement != measurement || !identical(results, state.visibleGalleries)) {
              return;
            }
            var demand = count;
            final sliver = context.findRenderObject() as RenderSliver;
            final extent = sliver.geometry?.scrollExtent;
            if (results.isNotEmpty && extent != null && extent > 0) {
              // Use the laid-out cards when the estimate misses a tall cover or wrapped text.
              demand = extent >= height ? min(count, max(columns, results.length)) : max(count, results.length + 1);
            }
            logic.reportRanklistViewport(_owner, minimumMatches: demand, revision: revision);
          });
        }
        return gallerySliver;
      });
    });
  }

  Widget _buildPageButtons() {
    final busy = state.loadingState == LoadingState.loading || state.refreshState == LoadingState.loading;
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 44),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            if (state.prevPageIndexToLoad != null)
              TextButton.icon(onPressed: busy ? null : logic.loadBefore, icon: const Icon(Icons.chevron_left), label: Text('rankPreviousPage'.tr)),
            if (state.nextPageIndexToLoad != null)
              TextButton.icon(onPressed: busy ? null : logic.loadMore, icon: const Icon(Icons.chevron_right), label: Text('rankNextPage'.tr)),
          ],
        ),
      ),
    );
  }
}
