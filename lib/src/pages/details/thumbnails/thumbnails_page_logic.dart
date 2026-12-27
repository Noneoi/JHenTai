import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../extension/dio_exception_extension.dart';
import '../../../extension/get_logic_extension.dart';
import '../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../model/gallery_detail.dart';
import '../../../model/thumbnail_group.dart';
import '../../../network/eh_request.dart';
import '../../../service/gallery_download/gallery_download_service.dart';
import '../../../service/log.dart';
import '../../../utils/eh_spider_parser.dart';
import '../../../widget/jump_page_dialog.dart';
import '../../../widget/loading_state_indicator.dart';
import '../details_page_logic.dart';
import 'thumbnails_page_state.dart';

class ThumbnailsPageLogic extends GetxController with Scroll2TopLogicMixin {
  ThumbnailsPageLogic(this.detailsPageLogic, this.gallery, int index)
      : state = ThumbnailsPageState(index, gallery.pageCount > 0 ? gallery.thumbnailsPageCount : 0);

  final DetailsPageLogic detailsPageLogic;
  final GalleryDetail gallery;
  final ThumbnailsPageState state;

  // Two navigators may render the same cached group during relayout.
  final _sectionKeys = Expando<GlobalKey>();
  GlobalKey sectionKey(ThumbnailGroup group) => _sectionKeys[group] ??= GlobalKey();

  CancelToken _window = CancelToken();

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  void onReady() async {
    super.onReady();
    if (isClosed) {
      return;
    }
    final token = _window;
    final download = galleryDownloadService.galleryDownloadInfos[gallery.galleryUrl.gid];
    if (download != null) {
      try {
        await detailsPageLogic.loadThumbnailImages(download);
      } catch (error, stack) {
        if (!token.isCancelled) {
          log.error('failToGetThumbnails'.tr, error, stack);
        }
      }
    }
    if (!token.isCancelled && state.groups.isEmpty && state.nextState == LoadingState.idle) {
      loadMoreThumbnails();
    }
  }

  @override
  void onClose() {
    cancelRequests();
    super.onClose();
  }

  void cancelRequests() => _window.cancel();

  void openImage(int index, ThumbnailGroup group) {
    cancelRequests();
    _window = CancelToken();
    if (state.previousState == LoadingState.loading) {
      state.previousState = LoadingState.idle;
    }
    if (state.nextState == LoadingState.loading) {
      state.nextState = LoadingState.idle;
    }
    updateSafely();
    detailsPageLogic.goToReadPage(index, identical(gallery, detailsPageLogic.state.galleryDetails) ? group.images : null);
  }

  Future<void> loadPreviousThumbnails(int index) => _load(previous: true, expectedIndex: index);
  Future<void> loadMoreThumbnails([int? index]) => _load(previous: false, expectedIndex: index);

  Future<void> _load({required bool previous, int? expectedIndex}) async {
    if (isClosed || !detailsPageLogic.canAccess || _window.isCancelled || previous && !state.hasPrevious) {
      return;
    }
    final status = previous ? state.previousState : state.nextState;
    final int index = previous ? state.groups.first.index - 1 : state.nextIndex;
    if ((expectedIndex != null && expectedIndex != index) || (status != LoadingState.idle && status != LoadingState.error)) {
      return;
    }
    if (index < 0 || index >= state.pageCount) {
      _setStatus(previous, state.groups.isEmpty ? LoadingState.noData : LoadingState.noMore);
      updateSafely();
      return;
    }

    final token = _window;
    _setStatus(previous, LoadingState.loading);
    updateSafely();
    try {
      var group = gallery.thumbnailGroup(index);
      if (group == null) {
        final info = await ehRequest.requestDetailPage(
          galleryUrl: gallery.galleryUrl.url,
          thumbnailsPageIndex: index,
          cancelToken: token,
          parser: EHSpiderParser.detailPage2RangeAndThumbnails,
        );
        if (token.isCancelled) {
          return;
        }
        if (index >= info.pageCount) {
          state.pageCount = info.pageCount;
          _setStatus(previous, state.groups.isEmpty ? LoadingState.noData : LoadingState.noMore);
          updateSafely();
          return;
        }
        group = gallery.rememberThumbnailGroup(index, info);
        state.pageCount = math.min(state.pageCount, info.pageCount);
      }
      if (group.images.isEmpty) {
        _setStatus(previous, state.groups.isEmpty ? LoadingState.noData : LoadingState.noMore);
      } else {
        state.insertGroup(group, previous: previous);
        _setStatus(previous, LoadingState.idle);
        if (state.nextIndex >= state.pageCount) {
          state.nextState = LoadingState.noMore;
        }
      }
    } catch (error, stack) {
      if (token.isCancelled) {
        return;
      }
      log.error('failToGetThumbnails'.tr, error is DioException ? error.errorMsg : error, stack);
      _setStatus(previous, LoadingState.error);
    }
    updateSafely();
  }

  void _setStatus(bool previous, LoadingState status) {
    if (previous) {
      state.previousState = status;
    } else {
      state.nextState = status;
    }
  }

  void appendAfterScroll() {
    if (state.nextState != LoadingState.idle) {
      return;
    }
    final token = _window;
    final index = state.nextIndex;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!token.isCancelled && state.nextState == LoadingState.idle) {
        loadMoreThumbnails(index);
      }
    });
  }

  Future<void> handleTapJumpButton(int currentGroup) async {
    final int? pageIndex = await Get.dialog<int>(JumpPageDialog(
      totalPageNo: state.pageCount,
      currentNo: currentGroup + 1,
    ));
    if (pageIndex == null || pageIndex < 0 || pageIndex >= state.pageCount || isClosed || _window.isCancelled) {
      return;
    }
    if (pageIndex == state.initialPageIndex && state.groups.isEmpty && state.nextState == LoadingState.loading) {
      return;
    }
    _window.cancel();
    if (state.scrollController.hasClients) {
      state.scrollController.jumpTo(0);
    }
    _window = CancelToken();
    state.replaceWindow(pageIndex);
    await loadMoreThumbnails();
  }

  @override
  void scroll2Top() {
    if (state.scrollController.hasClients) {
      state.scrollController.animateTo(state.scrollController.position.minScrollExtent, duration: const Duration(milliseconds: 400), curve: Curves.ease);
    }
  }
}
