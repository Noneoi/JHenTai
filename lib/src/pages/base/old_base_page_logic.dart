import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';

import '../../model/gallery.dart';
import '../../utils/uuid_util.dart';
import '../../widget/jump_page_dialog.dart';
import '../../widget/loading_state_indicator.dart';
import 'old_base_page_state.dart';

enum _IndexedLoad { refresh, before, more, jump }

/// History and the legacy ranklist use page numbers instead of gallery cursors.
abstract class OldBasePageLogic extends BasePageLogic {
  @override
  OldBasePageState get state;

  @protected
  bool get canRequestIndexedPage => acceptsGalleryPage;

  @protected
  void onIndexedResultsChanged() {}

  /// History can revisit a partial page without changing the displayed page number.
  @protected
  int? get nextIndexedPage => state.nextPageIndexToLoad;

  @protected
  set nextIndexedPage(int? index) => state.nextPageIndexToLoad = index;

  /// Only local history can continue across empty pages using the same count.
  @protected
  Future<List<Gallery>> Function(int)? get localPageReader => null;

  @override
  Future<void> handlePullDown() => state.prevPageIndexToLoad == null ? handleRefresh() : loadBefore();

  @override
  Future<void> handleClearAndRefresh() async {
    if (!canRequestIndexedPage) {
      return;
    }
    state.pageCount = -1;
    _resetToPage(0);
    return loadMore(checkLoadingState: false);
  }

  @override
  Future<void> handleRefresh({String? updateId}) async {
    if (!canRequestIndexedPage || state.refreshState == LoadingState.loading) {
      return;
    }
    invalidateIndexedRequests();
    return _loadIndexedPage(0, _IndexedLoad.refresh, updateId: updateId);
  }

  @override
  Future<void> loadBefore() async {
    final index = state.prevPageIndexToLoad;
    if (!canRequestIndexedPage || index == null || state.loadingState == LoadingState.loading || state.refreshState == LoadingState.loading) {
      return;
    }
    return _loadIndexedPage(index, _IndexedLoad.before);
  }

  @override
  VoidCallback get autoLoadNextPage => loadMore;

  @override
  Future<void> loadMore({bool checkLoadingState = true}) async {
    final index = nextIndexedPage;
    if (!canRequestIndexedPage ||
        index == null ||
        state.refreshState == LoadingState.loading ||
        (checkLoadingState && state.loadingState == LoadingState.loading)) {
      return;
    }
    return _loadIndexedPage(index, _IndexedLoad.more);
  }

  Future<void> jumpPageByIndex(int pageIndex) async {
    if (!canRequestIndexedPage || state.pageCount <= 0 || state.loadingState == LoadingState.loading) {
      return;
    }
    final index = pageIndex.clamp(0, state.pageCount - 1);
    _resetToPage(index);
    return _loadIndexedPage(index, _IndexedLoad.jump);
  }

  /// A superseded page cannot finish the loading indicator itself.
  @protected
  void invalidateIndexedRequests() {
    replaceGalleryResultSource();
    if (state.loadingState == LoadingState.loading) {
      state.loadingState = state.nextPageIndexToLoad == null ? LoadingState.noMore : LoadingState.idle;
    }
  }

  void _resetToPage(int index) {
    replaceGalleryResultSource();
    state.loadingState = LoadingState.loading;
    state.galleries.clear();
    state.prevPageIndexToLoad = null;
    nextIndexedPage = index;
    onIndexedResultsChanged();
    jump2Top();
    updateSafely();
  }

  Future<void> _loadIndexedPage(int index, _IndexedLoad action, {String? updateId}) async {
    final generation = resultGeneration;
    final previous = state.loadingState;
    final wasEmpty = state.galleries.isEmpty;
    final readLocalPage = localPageReader;
    final refresh = action == _IndexedLoad.refresh;
    final before = action == _IndexedLoad.before;
    if (refresh) {
      state.refreshState = LoadingState.loading;
      updateSafely([refreshStateId]);
    } else if (action != _IndexedLoad.jump) {
      state.loadingState = LoadingState.loading;
      updateSafely([wasEmpty && !before ? bodyId : loadingStateId]);
    }

    List<Gallery> galleries;
    final int count;
    int? prev;
    int? next;
    try {
      final page = await getGalleriesAndPageInfoByPage(index);
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      count = page[1];
      prev = page[2];
      next = page[3];
      galleries = await postHandleNewGalleries(page[0], cleanDuplicate: !refresh);

      // Empty results have no last card to request another page. Keep the
      // opposite boundary fixed and commit the whole range only on success.
      Gallery? blocked;
      var backwards = before;
      while (readLocalPage != null && (galleries.isEmpty || (galleries.length == 1 && galleries.first.blockedByLocalRules))) {
        // A jump can land on an unreadable tail with no card to pull down on.
        if (wasEmpty && next == null && blocked == null && galleries.isEmpty) {
          backwards = true;
        }
        final adjacent = backwards ? prev : next;
        if (adjacent == null || !acceptsResultGeneration(generation)) {
          break;
        }
        blocked ??= galleries.firstOrNull;
        final rows = await readLocalPage(adjacent);
        if (!acceptsResultGeneration(generation)) {
          return;
        }
        galleries = await postHandleNewGalleries(rows, cleanDuplicate: !refresh);
        if (backwards) {
          prev = adjacent > 0 ? adjacent - 1 : null;
        } else {
          next = adjacent + 1 < count ? adjacent + 1 : null;
        }
      }
      if (blocked != null && (galleries.isEmpty || !galleries.first.blockedByLocalRules)) {
        galleries = backwards ? [...galleries, blocked] : [blocked, ...galleries];
      }
    } catch (error) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      notifyIndexedFailure(refresh || action == _IndexedLoad.jump ? 'refreshGalleryFailed'.tr : 'getGalleriesFailed'.tr, error);
      finishGalleryPageFailure(refresh: refresh, restore: before ? previous : null);
      return;
    }
    if (!acceptsResultGeneration(generation)) {
      return;
    }

    if (refresh) {
      state.galleries = galleries;
      state.galleryCollectionKey = Key(newUUID());
    } else if (before) {
      state.galleries.insertAll(0, galleries);
    } else {
      state.galleries.addAll(galleries);
    }
    state.pageCount = count;
    if (refresh || before || wasEmpty) {
      state.prevPageIndexToLoad = prev;
    }
    if (!before) {
      nextIndexedPage = next;
    }
    onIndexedResultsChanged();

    if (refresh) {
      state.refreshState = LoadingState.idle;
    }
    if (before) {
      state.loadingState = previous;
    } else if (count == 0 || (readLocalPage != null && state.galleries.isEmpty && prev == null && next == null)) {
      state.loadingState = LoadingState.noData;
      nextIndexedPage = 0;
    } else {
      state.loadingState = state.nextPageIndexToLoad == null ? LoadingState.noMore : LoadingState.idle;
    }
    updateSafely(updateId == null ? null : [updateId]);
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

  @protected
  void notifyIndexedFailure(String title, Object error) {
    if (acceptsGalleryPage) {
      notifyGalleryFailure(title, error, allowReferLink: false);
    }
  }

  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex);
}
