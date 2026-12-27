import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_context_menu.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../model/gallery.dart';
import '../../service/history_service.dart';
import '../../service/log.dart';
import '../../utils/convert_util.dart';
import '../base/old_base_page_logic.dart';
import 'history_page_state.dart';

class HistoryPageLogic extends OldBasePageLogic {
  @override
  final HistoryPageState state = HistoryPageState();

  @override
  bool get useSearchConfig => false;

  // Removing a visible row shifts every unread SQLite offset by one. Re-read
  // the boundary page on demand and let ordinary page deduplication skip overlap.
  int _removedFromRange = 0;

  @override
  int? get nextIndexedPage {
    final next = super.nextIndexedPage;
    if (next == null || _removedFromRange == 0) {
      return next;
    }
    final offset = next * HistoryService.pageSize - _removedFromRange;
    return offset <= 0 ? 0 : offset ~/ HistoryService.pageSize;
  }

  @override
  set nextIndexedPage(int? index) {
    _removedFromRange = 0;
    super.nextIndexedPage = index;
  }

  @override
  Future<List<Gallery>> Function(int) get localPageReader => _readPage;

  Future<List<Gallery>> _readPage(int index) async {
    final rows = await historyService.getByPageIndex(index);
    return rows.map(galleryHistoryModel2Gallery).toList();
  }

  @override
  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex) async {
    log.info('Get history by page index $pageIndex');

    final generation = resultGeneration;
    final pageCount = await historyService.getPageCount();
    if (!acceptsResultGeneration(generation)) {
      throw StateError('History page was replaced');
    }
    // A deletion can have removed the last page since the jump dialog opened.
    pageIndex = pageCount == 0 ? 0 : pageIndex.clamp(0, pageCount - 1);
    final galleries = await _readPage(pageIndex);

    return [
      galleries,
      pageCount,
      pageIndex >= 1 ? pageIndex - 1 : null,
      pageIndex < pageCount - 1 ? pageIndex + 1 : null,
    ];
  }

  Future<void> handleTapDeleteButton() async {
    bool? result = await Get.dialog(EHDialog(title: 'delete'.tr + '?'));

    if (result == true && await _deleteHistory(historyService.deleteAll)) {
      await handleClearAndRefresh();
    }
  }

  @override
  void handleLongPressCard(BuildContext context, Gallery gallery, {Offset? position}) {
    showEHContextMenu(
      context,
      position: position,
      actions: [
        if (newTabAction(context, gallery) case final action?) action,
        EHContextMenuAction(
          text: 'delete'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => delete(gallery.gid),
        ),
      ],
    );
  }

  @override
  void handleSecondaryTapCard(BuildContext context, Gallery gallery, {Offset? position}) {
    handleLongPressCard(context, gallery, position: position);
  }

  Future<bool> _deleteHistory(Future<bool> Function() remove) async {
    if (isClosed) {
      return false;
    }
    try {
      if (await remove()) {
        return !isClosed;
      }
      notifyIndexedFailure('delete'.tr, 'failed'.tr);
    } catch (error) {
      notifyIndexedFailure('delete'.tr, error);
    }
    return false;
  }

  Future<void> delete(int gid) async {
    if (!await _deleteHistory(() => historyService.delete(gid)) || isClosed) {
      return;
    }

    // A read that began before the deletion can still contain this row.
    invalidateIndexedRequests();
    final previousSize = state.galleries.length;
    state.galleries.removeWhere((g) => g.gid == gid);
    if (state.galleries.length < previousSize && state.nextPageIndexToLoad != null) {
      _removedFromRange++;
    }
    if (state.galleries.isEmpty) {
      if (state.pageCount > 0 && (state.nextPageIndexToLoad != null || state.prevPageIndexToLoad != null)) {
        if (state.nextPageIndexToLoad == null) {
          nextIndexedPage = state.prevPageIndexToLoad;
        }
        return loadMore();
      }
      state.loadingState = LoadingState.noData;
      nextIndexedPage = 0;
    }
    updateSafely([bodyId]);
  }
}
