import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/widget/eh_favorite_sort_order_dialog.dart';

import '../../config/ui_config.dart';
import '../../enum/config_enum.dart';
import '../../exception/eh_site_exception.dart';
import '../../model/gallery.dart';
import '../../model/search_config.dart';
import '../../service/favorite_write_service.dart';
import '../../service/local_config_service.dart';
import '../../service/log.dart';
import '../../setting/user_setting.dart';
import '../../utils/eh_spider_parser.dart';
import '../../utils/file_util.dart';
import '../../utils/snack_util.dart';
import '../../utils/uuid_util.dart';
import '../../widget/eh_search_config_dialog.dart';
import '../../widget/loading_state_indicator.dart';
import '../base/base_page_logic.dart';
import 'favorite_page_state.dart';

typedef _DateJump = ({DateTime date, String? prevGid, String? nextGid});

class FavoritePageLogic extends BasePageLogic {
  @override
  bool get useSearchConfig => true;

  @override
  bool get supportsGallerySelection => UIConfig.isMacOS;

  @override
  bool get autoLoadNeedLogin => true;

  @override
  final FavoritePageState state = FavoritePageState();

  Worker? _sessionWorker;
  StreamSubscription<FavoriteGalleryChange>? _favoriteChanges;
  int _ignoreOperationsThrough = 0;
  final _loadedByAddress = <String, Gallery>{};
  final _confirmed = <String, FavoriteWriteItem>{};
  final _changedDuringPage = <String>{};
  // Keep the original site slots for cursors, duplicate pages and checked-row snapshots.
  final _excluded = Set<Gallery>.identity();
  int _membershipRevision = 0;

  // Both home layouts edit this draft while sharing the same committed query.
  TextEditingController? _keywordInput;
  Future<void>? _settlingSiteSort;
  FavoriteSortOrder? _lastSiteSortOrder;
  _DateJump? _dateJump;
  int _loadedPageCount = 0;
  int _scannedGalleryCount = 0;
  int _viewRevision = 0;

  String? _localGalleryCategory;
  bool _sortLoadedByTitle = false;
  Comparator<String>? _compareTitles;
  ({List<Gallery> rows, Map<Gallery, int> positions})? _projection;
  List<Gallery>? _randomCandidates;

  @override
  int get galleryMembershipRevision => _membershipRevision;

  int get loadedPageCount => _loadedPageCount;
  int get scannedGalleryCount => _scannedGalleryCount;
  int get loadedGalleryCount => state.galleries.length - _excluded.length;
  bool get hasPreviousPage => loadedPageCount > 0 && state.prevGid != null;
  bool get hasNextPage => loadedPageCount > 0 && state.nextGid != null;
  bool get isLoadedRangeComplete => loadedPageCount > 0 && !hasPreviousPage && !hasNextPage;

  String? get localGalleryCategory => _localGalleryCategory;
  bool get sortLoadedByTitle => _sortLoadedByTitle;
  TextEditingController get keywordInput => _keywordInput ??= TextEditingController(text: state.searchConfig.keyword);

  bool get _usesProjection => localGalleryCategory != null || sortLoadedByTitle || _excluded.isNotEmpty;

  /// A gesture can continue only the same ready, site-ordered range it started on.
  @override
  int? get scrollPagingRevision => localGalleryCategory == null &&
          !sortLoadedByTitle &&
          hasNextPage &&
          loadedGalleryCount > 0 &&
          state.loadingState == LoadingState.idle &&
          state.refreshState != LoadingState.loading
      ? _viewRevision
      : null;

  @override
  List<Gallery> get visibleGalleries => _usesProjection ? _visibleProjection.rows : super.visibleGalleries;

  ({List<Gallery> rows, Map<Gallery, int> positions}) get _visibleProjection => _projection ??= _projectLoadedGalleries();

  ({List<Gallery> rows, Map<Gallery, int> positions}) _projectLoadedGalleries() {
    final rows = <Gallery>[];
    final positions = Map<Gallery, int>.identity();
    final loaded = state.galleries;
    for (int index = 0; index < loaded.length; index++) {
      final row = loaded[index];
      if (!_excluded.contains(row) && (localGalleryCategory == null || row.category == localGalleryCategory)) {
        positions[row] = state.firstGalleryIndex + index;
        rows.add(row);
      }
    }
    if (sortLoadedByTitle) {
      final compare = _compareTitles ??= FileUtil.cachedNaturalComparator((title) => title.toLowerCase());
      // Stable sorting keeps equal titles in site order, including after a prepend.
      mergeSort(rows, compare: (a, b) => compare(a.title, b.title));
    }
    return (rows: List.unmodifiable(rows), positions: positions);
  }

  @override
  int? gallerySelectionPosition(Gallery row, int visibleIndex) {
    if (!_usesProjection) {
      return super.gallerySelectionPosition(row, visibleIndex);
    }
    final position = _visibleProjection.positions[row];
    return position != null && isCurrentGalleryAt(position, row) ? position : null;
  }

  @override
  bool isCurrentGalleryAt(int position, Gallery row) =>
      !_excluded.contains(row) && (localGalleryCategory == null || row.category == localGalleryCategory) && super.isCurrentGalleryAt(position, row);

  List<Gallery> get _openableGalleries => _randomCandidates ??= visibleGalleries.where((row) => !row.blockedByLocalRules).toList(growable: false);

  bool get canOpenRandomLoadedGallery {
    if (isClosed || state.refreshState == LoadingState.loading) {
      return false;
    }
    // Most lists start with an openable row. Drawing the button need not copy the entire list.
    final rows = visibleGalleries;
    return rows.isNotEmpty && (!rows.first.blockedByLocalRules || _openableGalleries.isNotEmpty);
  }

  bool openRandomLoadedGallery({Random? random}) {
    if (!canOpenRandomLoadedGallery) {
      return false;
    }
    final rows = _openableGalleries;
    handleTapGalleryCard(rows[(random ?? Random()).nextInt(rows.length)]);
    return true;
  }

  void setLocalGalleryCategory(String? category) {
    if (!UIConfig.isMacOS || isClosed || category == localGalleryCategory) {
      return;
    }
    leaveGallerySelection();
    _localGalleryCategory = category;
    _updateLocalView();
  }

  void setSortLoadedByTitle(bool enabled) {
    if (!UIConfig.isMacOS || isClosed || enabled == sortLoadedByTitle) {
      return;
    }
    _sortLoadedByTitle = enabled;
    _updateLocalView();
  }

  void _invalidateLocalView() {
    _viewRevision++;
    _projection = null;
    _randomCandidates = null;
  }

  void _updateLocalView() {
    _invalidateLocalView();
    jump2Top();
    state.galleryCollectionKey = Key(newUUID());
    updateSafely();
  }

  @override
  Future<void> onInit() async {
    if (UIConfig.isMacOS) {
      _ignoreOperationsThrough = ehRequest.favoriteWrites.lastStartedOperation;
      _favoriteChanges = ehRequest.favoriteWrites.changes.listen(_onFavoriteChange);
      _sessionWorker = ever(ehRequest.favoriteSessionRevision, (_) {
        _showKeyword(state.searchConfig.keyword);
        _settlingSiteSort = null;
        _lastSiteSortOrder = null;
        final generation = clearGalleryResults();
        state.loadingState = userSetting.hasLoggedIn() ? LoadingState.idle : LoadingState.noData;
        updateSafely();
        // Login can update several values synchronously. Load only the latest session.
        scheduleMicrotask(() {
          if (acceptsResultGeneration(generation) && userSetting.hasLoggedIn()) {
            unawaited(loadMore());
          }
        });
      });
    }
    await super.onInit();
    if (UIConfig.isMacOS) {
      await state.searchConfigInitCompleter.future;
      if (!isClosed && _keywordInput?.text.isEmpty == true && state.searchConfig.keyword?.isNotEmpty == true) {
        _showKeyword(state.searchConfig.keyword);
      }
    }
  }

  @override
  void onClose() {
    unawaited(_favoriteChanges?.cancel());
    _sessionWorker?.dispose();
    _keywordInput?.dispose();
    _keywordInput = null;
    super.onClose();
  }

  bool _belongsToFolder(FavoriteWriteItem item) => item.category != null && (listedFavoriteFolder == null || item.category == listedFavoriteFolder);

  void _onFavoriteChange(FavoriteGalleryChange change) {
    final item = change.item;
    if (isClosed ||
        !item.isConfirmed ||
        change.operation <= _ignoreOperationsThrough ||
        change.session != ehRequest.favoriteSession ||
        change.session.isEH != item.gallery.isEH) {
      return;
    }
    final address = item.gallery.url;
    _confirmed[address] = item;
    if (state.loadingState == LoadingState.loading || state.refreshState == LoadingState.loading) {
      _changedDuringPage.add(address);
    }
    final row = _loadedByAddress[address];
    if (row != null && row.galleryUrl.url == address && _applyFavorite(row, item)) {
      updateSafely();
    }
  }

  bool _applyFavorite(Gallery row, FavoriteWriteItem item, {bool listedBySite = false}) {
    final changed = row.favoriteTagIndex != item.category || row.favoriteTagName != item.categoryName;
    row.favoriteTagIndex = item.category;
    row.favoriteTagName = item.categoryName;
    // Restoring a row to a keyword/tag query requires another listing from the site.
    final membershipChanged = _belongsToFolder(item) ? listedBySite && _excluded.remove(row) : _excluded.add(row);
    if (membershipChanged) {
      _membershipRevision++;
      _invalidateLocalView();
    }
    return changed || membershipChanged;
  }

  void _showKeyword(String? keyword) {
    final input = _keywordInput;
    final text = keyword ?? '';
    if (input != null && input.text != text) {
      input.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    }
  }

  Future<void> submitFavoriteKeyword(String keyword) {
    final text = keyword.trim();
    _showKeyword(text);
    return _updateQuery((current) => text == (current.keyword ?? '') ? current : current.copyWith(keyword: text));
  }

  Future<void> setFavoriteFolder(int? index) => _updateQuery((current) => current.copyWith()..searchFavoriteCategoryIndex = index, persist: true);

  Future<void> applyFavoriteSearchConfig(SearchConfig config) {
    final query = config.copyWith(searchType: SearchType.favorite);
    return _updateQuery((_) => query, persist: true);
  }

  Future<void> _updateQuery(SearchConfig Function(SearchConfig) edit, {bool persist = false}) async {
    await state.searchConfigInitCompleter.future;
    if (isClosed) {
      return;
    }
    final query = edit(state.searchConfig);
    if (identical(query, state.searchConfig)) {
      return;
    }
    state.searchConfig = query;
    if (persist) {
      _showKeyword(query.keyword);
    }
    await Future.wait([handleClearAndRefresh(), if (persist) saveSearchConfig(query)]);
  }

  @override
  Future<void> handleTapFilterButton([EHSearchConfigDialogType searchConfigDialogType = EHSearchConfigDialogType.filter]) async {
    if (!UIConfig.isMacOS) {
      return super.handleTapFilterButton(searchConfigDialogType);
    }
    await state.searchConfigInitCompleter.future;
    if (isClosed) {
      return;
    }
    final original = state.searchConfig;
    final session = ehRequest.favoriteSessionRevision.value;
    final result = await Get.dialog<Map<String, dynamic>>(EHSearchConfigDialog(searchConfig: original, type: searchConfigDialogType));
    if (result != null && identical(state.searchConfig, original) && session == ehRequest.favoriteSessionRevision.value) {
      await applyFavoriteSearchConfig(result['searchConfig'] as SearchConfig);
    }
  }

  @override
  int replaceGalleryResultSource() {
    if (UIConfig.isMacOS) {
      _ignoreOperationsThrough = ehRequest.favoriteWrites.lastStartedOperation;
      _confirmed.clear();
      _changedDuringPage.clear();
    }
    return super.replaceGalleryResultSource();
  }

  @override
  int clearGalleryResults() {
    final generation = super.clearGalleryResults();
    _loadedByAddress.clear();
    _excluded.clear();
    _loadedPageCount = 0;
    _scannedGalleryCount = 0;
    _dateJump = null;
    _compareTitles = null;
    _invalidateLocalView();
    if (UIConfig.isMacOS) {
      state.favoriteSortOrder = _lastSiteSortOrder;
    }
    return generation;
  }

  @override
  void didLoadGalleryPage(GalleryPageInfo page, List<Gallery> added, {required bool replacesResults}) {
    super.didLoadGalleryPage(page, added, replacesResults: replacesResults);
    if (!UIConfig.isMacOS) {
      return;
    }
    if (replacesResults || loadedPageCount == 0) {
      _loadedByAddress.clear();
      _excluded.clear();
      _loadedPageCount = 0;
      _scannedGalleryCount = 0;
      _compareTitles = null;
      state.prevGid = page.prevGid;
    }
    for (final row in added) {
      _loadedByAddress[row.galleryUrl.url] = row;
    }
    if (_confirmed.isNotEmpty) {
      for (final received in page.galleries) {
        final address = received.galleryUrl.url;
        final item = _confirmed[address];
        final row = _loadedByAddress[address];
        if (item != null && row != null && row.galleryUrl.url == address) {
          _applyFavorite(row, item, listedBySite: !_changedDuringPage.contains(address));
        }
      }
    }
    _loadedPageCount++;
    _scannedGalleryCount += page.galleries.length;
    state.favoriteSortOrder = _lastSiteSortOrder = page.favoriteSortOrder ?? _lastSiteSortOrder;
    _dateJump = null;
    _invalidateLocalView();
  }

  @override
  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) {
    if (!UIConfig.isMacOS) {
      return super.postHandleNewGalleries(galleries, cleanDuplicate: cleanDuplicate);
    }
    // Page counts use the received rows. The view collapses repeated addresses.
    final seen = <String>{};
    final unique = galleries.where((row) {
      final address = row.galleryUrl.url;
      return (!cleanDuplicate || !_loadedByAddress.containsKey(address)) && seen.add(address);
    }).toList();
    return super.postHandleNewGalleries(unique, cleanDuplicate: false);
  }

  @override
  HtmlParser<GalleryPageInfo> get galleryPageParser => UIConfig.isMacOS ? EHSpiderParser.favoriteGalleryPage2GalleryPageInfo : super.galleryPageParser;

  @override
  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek}) async {
    if (!UIConfig.isMacOS) {
      return super.getGalleryPage(prevGid: prevGid, nextGid: nextGid, seek: seek);
    }
    final generation = resultGeneration;
    await state.searchConfigInitCompleter.future;
    await _settlingSiteSort;
    if (!acceptsResultGeneration(generation)) {
      throw StateError('Favorites query was replaced');
    }
    _changedDuringPage.clear();
    return getGalleryPageForConfig(state.searchConfig, prevGid: prevGid, nextGid: nextGid, seek: seek);
  }

  @override
  Future<void> loadMore({bool checkLoadingState = true}) async {
    if (UIConfig.isMacOS) {
      if (isClosed || (loadedPageCount > 0 && !hasNextPage)) {
        return;
      }
      if (!userSetting.hasLoggedIn()) {
        state.loadingState = LoadingState.noData;
        updateSafely();
        return;
      }
      final retry = _dateJump;
      if (retry != null && state.loadingState == LoadingState.error) {
        return _loadAtDate(retry);
      }
    }
    return super.loadMore(checkLoadingState: checkLoadingState);
  }

  @override
  Future<void> loadBefore() async {
    if (UIConfig.isMacOS && (!hasPreviousPage || isClosed)) {
      return;
    }
    final request = super.loadBefore();
    if (UIConfig.isMacOS) {
      updateSafely([loadingStateId]);
    }
    return request;
  }

  @override
  Future<void> handleRefresh({String? updateId}) async {
    if (UIConfig.isMacOS) {
      if (isClosed || !userSetting.hasLoggedIn()) {
        return;
      }
      _dateJump = null;
    }
    return super.handleRefresh(updateId: updateId);
  }

  @override
  Future<void> jumpPage(DateTime dateTime) async {
    if (!UIConfig.isMacOS) {
      return super.jumpPage(dateTime);
    }
    if (isClosed || !userSetting.hasLoggedIn()) {
      return;
    }
    return _loadAtDate((date: dateTime, prevGid: _dateJump?.prevGid ?? state.prevGid, nextGid: _dateJump?.nextGid ?? state.nextGid));
  }

  Future<void> _loadAtDate(_DateJump jump) {
    final request = loadGalleryPageAtDate(jump.date, prevGid: jump.prevGid, nextGid: jump.nextGid, clearCursors: true);
    _dateJump = jump;
    return request;
  }

  Future<void> handleChangeSortOrder() async {
    if (!UIConfig.isMacOS && state.refreshState == LoadingState.loading) {
      return;
    }

    final session = ehRequest.favoriteSessionRevision.value;
    FavoriteSortOrder? result = await Get.dialog(EHFavoriteSortOrderDialog(init: state.favoriteSortOrder));
    if (result != null && session == ehRequest.favoriteSessionRevision.value) {
      await setFavoriteSortOrder(result);
    }
  }

  Future<void> setFavoriteSortOrder(FavoriteSortOrder order) async {
    if (isClosed || (UIConfig.isMacOS ? !userSetting.hasLoggedIn() : state.refreshState == LoadingState.loading)) {
      return;
    }

    state.loadingState = LoadingState.loading;
    final generation = clearGalleryResults();
    jump2Top();
    updateSafely();

    try {
      if (UIConfig.isMacOS) {
        await _queueSiteSort(order);
      } else {
        await ehRequest.requestChangeFavoriteSortOrder(order, parser: EHSpiderParser.galleryPage2GalleryPageInfo);
      }
    } on DioException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }

      /// handle with domain fronting, manually load more
      if (e.response?.statusCode == 403 && e.response!.redirects.isNotEmpty) {
        return loadMore(checkLoadingState: false);
      }

      log.error('change favorite sort order fail', e.errorMsg);
      snack('failed'.tr, e.errorMsg ?? '');
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    } on EHSiteException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('change favorite sort order fail', e.message);
      snack('failed'.tr, e.message);
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    } catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('change favorite sort order fail', e.toString);
      snack('failed'.tr, e.toString());
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    }

    if (acceptsResultGeneration(generation)) {
      await loadMore(checkLoadingState: false);
    }
  }

  Future<void> _queueSiteSort(FavoriteSortOrder order) {
    final session = ehRequest.favoriteSessionRevision.value;
    final previous = _settlingSiteSort;
    final request = () async {
      await previous;
      if (!isClosed && session == ehRequest.favoriteSessionRevision.value) {
        await ehRequest.requestChangeFavoriteSortOrder(order);
      }
    }();
    // Subsequent queries wait for the site's preference change. They still run
    // with the actual site order when a superseded change fails.
    final settled = _settlingSiteSort = request.then<void>((_) {}, onError: (Object _) {});
    unawaited(settled.then((_) {
      if (identical(_settlingSiteSort, settled)) {
        _settlingSiteSort = null;
      }
    }));
    return request;
  }

  @override
  Future<void> saveSearchConfig(SearchConfig searchConfig) async {
    await localConfigService.write(
      configKey: ConfigEnum.searchConfig,
      subConfigKey: searchConfigKey,
      value: jsonEncode(searchConfig.copyWith(keyword: '', tags: [])),
    );
  }
}
