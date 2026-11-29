import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import '../../exception/eh_site_exception.dart';
import '../../mixin/scroll_to_top_state_mixin.dart';
import '../../model/gallery.dart';
import '../../service/log.dart';
import '../../utils/snack_util.dart';
import '../../utils/uuid_util.dart';
import '../../widget/jump_page_dialog.dart';
import '../../widget/loading_state_indicator.dart';
import 'old_base_page_state.dart';

/// load pages by page index, not by nextGid or prevGid, to deal with EHentai's old search rule
abstract class OldBasePageLogic extends BasePageLogic {
  @override
  OldBasePageState get state;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @protected
  bool get canRequestIndexedPage => acceptsGalleryPage;

  @protected
  void onIndexedResultsChanged() {}

  /// pull-down
  @override
  Future<void> handlePullDown() async {
    if (state.prevPageIndexToLoad == null) {
      return handleRefresh();
    }

    return loadBefore();
  }

  /// clear current data first, then refresh
  @override
  Future<void> handleClearAndRefresh() async {
    if (!canRequestIndexedPage || state.loadingState == LoadingState.loading) {
      return;
    }

    state.loadingState = LoadingState.loading;

    state.galleries.clear();
    state.prevPageIndexToLoad = null;
    state.nextPageIndexToLoad = 0;
    state.pageCount = -1;
    onIndexedResultsChanged();

    jump2Top();

    updateSafely();

    return loadMore(checkLoadingState: false);
  }

  /// not clear current data before refresh
  /// updateId is for subclass to override
  @override
  Future<void> handleRefresh({String? updateId}) async {
    if (!canRequestIndexedPage || state.refreshState == LoadingState.loading) {
      return;
    }

    state.refreshState = LoadingState.loading;
    updateSafely([refreshStateId]);

    List<dynamic> galleriesAndPageInfo;
    List<Gallery> galleries;
    try {
      final result = await _fetchIndexedPage(0, cleanDuplicate: false);
      if (result == null || !acceptsGalleryPage) {
        return;
      }
      (galleriesAndPageInfo, galleries) = result;
    } catch (error) {
      notifyIndexedFailure('refreshGalleryFailed'.tr, error);
      state.refreshState = LoadingState.error;
      updateSafely([refreshStateId]);
      return;
    }

    state.galleries = galleries;
    state.pageCount = galleriesAndPageInfo[1];
    state.prevPageIndexToLoad = galleriesAndPageInfo[2];
    state.nextPageIndexToLoad = galleriesAndPageInfo[3];
    state.galleryCollectionKey = Key(newUUID());
    onIndexedResultsChanged();

    state.refreshState = LoadingState.idle;
    if (state.pageCount == 0) {
      state.loadingState = LoadingState.noData;
      state.nextPageIndexToLoad = 0;
    } else if (state.nextPageIndexToLoad == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }

    if (updateId != null) {
      updateSafely([updateId]);
    } else {
      updateSafely();
    }
  }

  /// pull-down to load page before(after jumping to a certain page), after load, we must restore [state.downloadState]
  /// to [prevState] in case of [prevState] is [noMore]
  @override
  Future<void> loadBefore() async {
    final pageIndex = state.prevPageIndexToLoad;
    if (!canRequestIndexedPage || pageIndex == null || state.loadingState == LoadingState.loading) {
      return;
    }

    LoadingState prevState = state.loadingState;
    state.loadingState = LoadingState.loading;
    updateSafely([loadingStateId]);

    List<dynamic> galleriesAndPageInfo;
    List<Gallery> galleries;
    try {
      final result = await _fetchIndexedPage(pageIndex);
      if (result == null || !acceptsGalleryPage) {
        return;
      }
      (galleriesAndPageInfo, galleries) = result;
    } catch (error) {
      notifyIndexedFailure('getGalleriesFailed'.tr, error);
      state.loadingState = prevState;
      updateSafely([loadingStateId]);
      return;
    }

    state.galleries.insertAll(0, galleries);
    state.pageCount = galleriesAndPageInfo[1];
    state.prevPageIndexToLoad = galleriesAndPageInfo[2];
    onIndexedResultsChanged();

    state.loadingState = prevState;
    updateSafely();
  }

  /// has scrolled to bottom, so need to load more data.
  @override
  Future<void> loadMore({bool checkLoadingState = true}) async {
    final pageIndex = state.nextPageIndexToLoad;
    if (!canRequestIndexedPage || pageIndex == null || (checkLoadingState && state.loadingState == LoadingState.loading)) {
      return;
    }

    state.loadingState = LoadingState.loading;
    final wasEmpty = state.galleries.isEmpty;

    if (wasEmpty) {
      /// for [CenterStatusIndicator]
      updateSafely([bodyId]);
    } else {
      /// for [LoadMoreIndicator]
      updateSafely([loadingStateId]);
    }

    List<dynamic> galleriesAndPageInfo;
    List<Gallery> galleries;
    try {
      final result = await _fetchIndexedPage(pageIndex);
      if (result == null || !acceptsGalleryPage) {
        return;
      }
      (galleriesAndPageInfo, galleries) = result;
    } catch (error) {
      notifyIndexedFailure('getGalleriesFailed'.tr, error);
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    }

    state.galleries.addAll(galleries);
    state.pageCount = galleriesAndPageInfo[1];
    if (wasEmpty) {
      state.prevPageIndexToLoad = galleriesAndPageInfo[2];
    }
    state.nextPageIndexToLoad = galleriesAndPageInfo[3];
    onIndexedResultsChanged();

    if (state.pageCount == 0) {
      state.loadingState = LoadingState.noData;
      state.nextPageIndexToLoad = 0;
    } else if (state.nextPageIndexToLoad == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }

    updateSafely();
  }

  Future<void> jumpPageByIndex(int pageIndex) async {
    if (!canRequestIndexedPage || state.pageCount <= 0 || state.loadingState == LoadingState.loading) {
      return;
    }

    pageIndex = max(pageIndex, 0);
    pageIndex = min(pageIndex, state.pageCount - 1);

    state.galleries.clear();
    state.loadingState = LoadingState.loading;
    state.prevPageIndexToLoad = null;
    state.nextPageIndexToLoad = pageIndex;
    onIndexedResultsChanged();
    jump2Top();
    updateSafely();

    List<dynamic> galleriesAndPageInfo;
    List<Gallery> galleries;
    try {
      final result = await _fetchIndexedPage(pageIndex);
      if (result == null || !acceptsGalleryPage) {
        return;
      }
      (galleriesAndPageInfo, galleries) = result;
    } catch (error) {
      notifyIndexedFailure('refreshGalleryFailed'.tr, error);
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    }

    state.galleries.addAll(galleries);
    state.pageCount = galleriesAndPageInfo[1];
    state.prevPageIndexToLoad = galleriesAndPageInfo[2];
    state.nextPageIndexToLoad = galleriesAndPageInfo[3];
    onIndexedResultsChanged();

    if (state.pageCount == 0) {
      state.loadingState = LoadingState.noData;
      state.nextPageIndexToLoad = 0;
    } else if (state.nextPageIndexToLoad == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }

    updateSafely();
  }

  @override
  Future<void> handleTapJumpButton() async {
    int? pageIndex = await Get.dialog(
      JumpPageDialog(
        totalPageNo: state.pageCount,
        currentNo: state.nextPageIndexToLoad ?? state.pageCount,
      ),
    );

    if (pageIndex != null) {
      jumpPageByIndex(pageIndex);
    }
  }

  Future<(List<dynamic>, List<Gallery>)?> _fetchIndexedPage(int pageIndex, {bool cleanDuplicate = true}) async {
    final page = await getGalleriesAndPageInfoByPage(pageIndex);
    if (!acceptsGalleryPage) {
      return null;
    }
    final galleries = await postHandleNewGalleries(page[0], cleanDuplicate: cleanDuplicate);
    return (page, galleries);
  }

  @protected
  void notifyIndexedFailure(String title, Object error) {
    if (!acceptsGalleryPage) {
      return;
    }
    final message = switch (error) {
      DioException() => error.errorMsg ?? '',
      EHSiteException() => error.message,
      _ => error.toString(),
    };
    log.error(title, message);
    if (Get.context != null) {
      snack(title, message, isShort: true);
    }
  }

  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex);
}
