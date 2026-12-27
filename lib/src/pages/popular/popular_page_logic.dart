import 'package:flutter/foundation.dart';
import 'package:get/get.dart';

import '../../config/ui_config.dart';
import '../../extension/get_logic_extension.dart';
import '../../model/gallery.dart';
import '../../model/gallery_page.dart';
import '../../setting/preference_setting.dart';
import '../../utils/toast_util.dart';
import '../../widget/loading_state_indicator.dart';
import '../base/base_page_logic.dart';
import 'popular_page_state.dart';

class PopularPageLogic extends BasePageLogic {
  @override
  final PopularPageState state = PopularPageState();

  @override
  bool get useSearchConfig => false;

  late Set<String> _hidden = UIConfig.isMacOS ? preferenceSetting.hiddenPopularCategories : const {};
  Set<String> get hiddenCategories => _hidden;
  ({List<Gallery> rows, List<int> indexes})? _projection;
  int _revision = 0;
  bool _saving = false;

  @override
  int? get scrollPagingRevision =>
      state.nextGid != null && state.loadingState == LoadingState.idle && state.refreshState != LoadingState.loading ? _revision : null;

  @override
  List<Gallery> get visibleGalleries => _hidden.isEmpty ? state.galleries : (_projection ??= _project()).rows;

  ({List<Gallery> rows, List<int> indexes}) _project() {
    final rows = <Gallery>[];
    final indexes = <int>[];
    for (final (index, row) in state.galleries.indexed) {
      if (row.blockedByLocalRules || !_hidden.contains(row.category)) {
        rows.add(row);
        indexes.add(index);
      }
    }
    return (rows: rows, indexes: indexes);
  }

  void _invalidateProjection() {
    _projection = null;
    _revision++;
  }

  @override
  void didLoadGalleryPage(GalleryPageInfo page, List<Gallery> added, {required bool replacesResults}) {
    super.didLoadGalleryPage(page, added, replacesResults: replacesResults);
    _invalidateProjection();
  }

  @override
  int clearGalleryResults() {
    _invalidateProjection();
    return super.clearGalleryResults();
  }

  @override
  int? gallerySelectionPosition(Gallery row, int visibleIndex) {
    if (_hidden.isEmpty) {
      return super.gallerySelectionPosition(row, visibleIndex);
    }
    if (!identical(visibleGalleries.elementAtOrNull(visibleIndex), row)) {
      return null;
    }
    return super.gallerySelectionPosition(row, _projection!.indexes[visibleIndex]);
  }

  @override
  bool isCurrentGalleryAt(int position, Gallery row) => !_hidden.contains(row.category) && super.isCurrentGalleryAt(position, row);

  @override
  void handleTapGalleryCard(Gallery gallery) {
    if (_hidden.isEmpty || visibleGalleries.contains(gallery)) {
      super.handleTapGalleryCard(gallery);
    }
  }

  Future<void> hideCategories(Set<String> categories) async {
    if (!UIConfig.isMacOS || isClosed || _saving || setEquals(_hidden, categories)) {
      return;
    }
    _saving = true;
    try {
      await preferenceSetting.saveHiddenPopularCategories(categories);
    } catch (_) {
      if (!isClosed) {
        toast('saveFailed'.tr);
      }
      return;
    } finally {
      _saving = false;
    }
    if (!isClosed) {
      leaveGallerySelection();
      _hidden = preferenceSetting.hiddenPopularCategories;
      _invalidateProjection();
      state.galleryCollectionKey = UniqueKey();
      jump2Top();
      updateSafely();
    }
  }

  void loadNextPage() {
    if (!isClosed && scrollPagingRevision != null) {
      loadMore();
    }
  }
}
