import 'package:flutter/foundation.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../service/log.dart';
import '../base/old_base_page_logic.dart';
import 'ranklist_filter.dart';

class RanklistPageLogic extends OldBasePageLogic {
  @override
  final RanklistPageState state = RanklistPageState();

  @override
  bool get useSearchConfig => false;

  @override
  bool get canRequestIndexedPage => super.canRequestIndexedPage && state.refreshState != LoadingState.loading;

  @override
  void onIndexedResultsChanged() => state.invalidateVisibleGalleries();

  RanklistFilterAddResult addFilter(String input, {bool exclude = false}) {
    final filter = RanklistFilter.parse(input, exclude: exclude);
    if (filter == null) {
      return RanklistFilterAddResult.invalid;
    }
    if (!state.addFilter(filter)) {
      return RanklistFilterAddResult.duplicate;
    }
    updateSafely();
    return RanklistFilterAddResult.added;
  }

  void removeFilter(RanklistFilter filter) {
    if (state.removeFilter(filter)) {
      updateSafely();
    }
  }

  void clearFilters() {
    if (state.filters.isEmpty) {
      return;
    }
    state.clearFilters();
    updateSafely();
  }

  Future<void> handleAutomaticLoadMore() async {
    if (state.filters.isEmpty && state.loadingState == LoadingState.idle) {
      await loadMore();
    }
  }

  Future<void> handleChangeRanklist(RanklistType newType) async {
    if (!canRequestIndexedPage || state.loadingState == LoadingState.loading || newType == state.ranklistType) {
      return;
    }

    state.ranklistType = newType;
    state.refreshState = LoadingState.idle;
    await handleClearAndRefresh();
  }

  @override
  Future<void> handleRefresh({String? updateId}) async {
    if (state.loadingState != LoadingState.loading) {
      await super.handleRefresh(updateId: updateId);
    }
  }

  @override
  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex) async {
    final type = state.ranklistType;
    log.info('Get ranklist data, type:${type.name}, pageIndex:$pageIndex');
    final page = await requestRanklistPage(type, pageIndex);
    if (acceptsGalleryPage) {
      state.registerRanks(page.ranks);
    }
    return [page.galleries, page.pageCount, page.prevPageIndex, page.nextPageIndex];
  }

  @protected
  Future<RanklistPageInfo> requestRanklistPage(RanklistType type, int pageIndex) =>
      ehRequest.requestRanklistPage(ranklistType: type, pageNo: pageIndex, parser: EHSpiderParser.ranklistPageWithRanks);
}
