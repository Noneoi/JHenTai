import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/base/base_page.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';

import '../../widget/loading_state_indicator.dart';
import 'ranklist_filter_bar.dart';

class RanklistPage extends BasePage<RanklistPageLogic, RanklistPageState> {
  const RanklistPage({
    Key? key,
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
              Flexible(child: Text(_periodLabel(state.ranklistType), maxLines: 1, overflow: TextOverflow.ellipsis)),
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
  Widget buildListBody(BuildContext context) {
    if (!_macFilters) {
      return super.buildListBody(context);
    }
    return GetBuilder<RanklistPageLogic>(
      global: false,
      init: logic,
      id: logic.bodyId,
      builder: (_) {
        final filtering = state.filters.isNotEmpty;
        final waitingForPage =
            state.galleries.isEmpty && (state.pageCount <= 0 || state.loadingState == LoadingState.loading || state.loadingState == LoadingState.error);
        return buildScrollView([
          buildPullDownIndicator(),
          SliverToBoxAdapter(child: RanklistFilterBar(logic: logic)),
          if (waitingForPage)
            SliverFillRemaining(hasScrollBody: false, child: buildCenterStatusIndicator())
          else ...[
            if (filtering && state.visibleGalleries.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 20, 12, 8),
                  child: Text('rankNoMatches'.tr, textAlign: TextAlign.center),
                ),
              )
            else
              // The list anchors prepended pages to their old first gallery. A filter edit starts a new result sequence.
              Obx(
                () => buildGallerySliver(context, state.visibleGalleries, filtering ? null : logic.handleAutomaticLoadMore, rankOf: state.rankOf),
                key: ValueKey(state.filters.length),
              ),
            filtering ? _buildRankingPageButtons() : buildLoadMoreIndicator(),
          ],
        ]);
      },
    );
  }

  Widget _buildRankingPageButtons() {
    return SliverToBoxAdapter(
      child: GetBuilder<RanklistPageLogic>(
        global: false,
        init: logic,
        id: logic.loadingStateId,
        builder: (_) {
          final loading = state.loadingState == LoadingState.loading;
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 44),
            child: Column(
              children: [
                if (loading) const LinearProgressIndicator(),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  children: [
                    if (state.prevPageIndexToLoad != null)
                      TextButton.icon(
                        onPressed: loading ? null : logic.loadBefore,
                        icon: const Icon(Icons.chevron_left),
                        label: Text('rankPreviousPage'.tr),
                      ),
                    if (state.nextPageIndexToLoad != null)
                      TextButton.icon(
                        onPressed: loading ? null : logic.loadMore,
                        icon: const Icon(Icons.chevron_right),
                        label: Text('rankNextPage'.tr),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
