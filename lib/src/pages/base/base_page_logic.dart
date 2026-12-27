import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../config/ui_config.dart';
import '../../exception/eh_site_exception.dart';
import '../../mixin/scroll_to_top_logic_mixin.dart';
import '../../mixin/scroll_to_top_state_mixin.dart';
import '../../model/gallery.dart';
import '../../model/gallery_url.dart';
import '../../model/search_resume_position.dart';
import '../../network/eh_request.dart';
import '../../routes/routes.dart';
import '../../service/local_block_rule_service.dart';
import '../../service/read_later_service.dart';
import '../../service/tag_translation_service.dart';
import '../../setting/style_setting.dart';
import '../../setting/user_setting.dart';
import '../../utils/eh_spider_parser.dart';
import '../../service/log.dart';
import '../../utils/route_util.dart';
import '../../utils/snack_util.dart';
import '../../utils/toast_util.dart';
import '../../utils/uuid_util.dart';
import '../../widget/eh_context_menu.dart';
import '../../widget/loading_state_indicator.dart';
import '../details/details_page_logic.dart';
import '../details/mac_detail_tabs.dart';
import '../layout/home_tab_scope.dart';
import 'base_page_state.dart';

enum _PageLoad { refresh, before, more, replace }

abstract class BasePageLogic extends GetxController with Scroll2TopLogicMixin {
  BasePageState get state;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  final String appBarId = 'appBarId';
  final String bodyId = 'bodyId';
  final String refreshStateId = 'refreshStateId';
  final String loadingStateId = 'loadingStateId';

  bool get useSearchConfig;

  bool get editsCurrentSearch => false;

  /// Search and personal favorites can own a selection of the currently loaded rows on macOS.
  bool get supportsGallerySelection => false;
  late final gallerySelectionEpoch = ValueNotifier(0);
  int _resultGeneration = 0;
  final _consumedNextCursors = <String>{};
  SearchConfig? _refreshingQuery;
  final _favoriteFoldersByPage = Expando<int>();
  int? _listedFavoriteFolder;

  /// The explicit folder used to fetch these results, including a saved favorites search.
  int? get listedFavoriteFolder => _listedFavoriteFolder;

  List<Gallery> get visibleGalleries => state.galleries;

  /// A scroll may load one more page only while this revision stays current.
  int? get scrollPagingRevision => null;

  /// Changes when checked rows can leave the current range without a new query.
  int get galleryMembershipRevision => 0;

  /// Stable source positions survive a page being inserted above the selection.
  int? gallerySelectionPosition(Gallery row, int visibleIndex) {
    final position = state.firstGalleryIndex + visibleIndex;
    return isCurrentGalleryAt(position, row) ? position : null;
  }

  bool isCurrentGalleryAt(int position, Gallery row) => isLoadedGalleryAt(position, row);

  /// The original site row behind a confirmation, including one just moved out of a folder.
  bool isLoadedGalleryAt(int position, Gallery row) {
    final index = position - state.firstGalleryIndex;
    final loaded = state.galleries;
    return index >= 0 && index < loaded.length && identical(loaded[index], row) && !row.blockedByLocalRules;
  }

  void leaveGallerySelection() {
    if (UIConfig.isMacOS) {
      gallerySelectionEpoch.value++;
    }
  }

  @protected
  int replaceGalleryResultSource() {
    leaveGallerySelection();
    _consumedNextCursors.clear();
    state.refreshState = LoadingState.idle;
    return ++_resultGeneration;
  }

  @protected
  int get resultGeneration => _resultGeneration;

  @protected
  bool acceptsResultGeneration(int generation) => generation == _resultGeneration && acceptsGalleryPage;

  @protected
  void didLoadGalleryPage(GalleryPageInfo page, List<Gallery> added, {required bool replacesResults}) {
    if (UIConfig.isMacOS) {
      _listedFavoriteFolder = _favoriteFoldersByPage[page];
    }
  }

  String get searchConfigKey => runtimeType.toString();

  bool get autoLoadForFirstTime => true;

  bool get autoLoadNeedLogin => false;

  @override
  Future<void> onInit() async {
    super.onInit();

    unawaited(_initializeSearchConfig());

    if (autoLoadForFirstTime) {
      if (autoLoadNeedLogin && !userSetting.hasLoggedIn()) {
        state.loadingState = LoadingState.noData;
        updateSafely([bodyId]);
        Get.engine.addPostFrameCallback((_) => toast('needLoginToOperate'.tr));
        return;
      }

      loadMore();
    }
  }

  Future<void> _initializeSearchConfig() async {
    try {
      if (useSearchConfig) {
        final initial = state.searchConfig;
        final saved = await localConfigService.read(configKey: ConfigEnum.searchConfig, subConfigKey: searchConfigKey);
        if (saved != null && !isClosed && identical(initial, state.searchConfig)) {
          state.searchConfig = SearchConfig.fromJson(jsonDecode(saved));
        }
      }
    } catch (error) {
      // Keep this page's defaults. A decode error can contain the saved search text.
      if (!isClosed) {
        log.warning('Cannot restore search config for $searchConfigKey: ${error.runtimeType}');
      }
    } finally {
      state.searchConfigInitCompleter.complete();
    }
  }

  void _updateRefreshState() {
    // Even a failed refresh invalidated the last-card callback of the retained range.
    final failed = state.refreshState == LoadingState.error;
    updateSafely([refreshStateId, if (supportsGallerySelection || (failed && state.nextGid != null)) bodyId, if (failed) loadingStateId]);
  }

  Future<void> handlePullDown() => state.prevGid == null ? handleRefresh() : loadBefore();

  /// Refresh keeps the loaded range until the new first page succeeds.
  Future<void> handleRefresh({String? updateId}) async {
    if (!acceptsGalleryPage || state.refreshState == LoadingState.loading) {
      return;
    }

    replaceGalleryResultSource();
    return _loadGalleryPage(_PageLoad.refresh, () => _getActiveGalleryPage(cleanDuplicate: false), updateId: updateId);
  }

  /// clear current data first, then refresh
  Future<void> handleClearAndRefresh() async {
    if (!acceptsGalleryPage) {
      return;
    }
    if (state.loadingState == LoadingState.loading && (!supportsGallerySelection || _refreshingQuery?.isSameQueryAs(state.searchConfig) == true)) {
      leaveGallerySelection();
      return;
    }

    state.loadingState = LoadingState.loading;

    clearGalleryResults();

    jump2Top();

    updateSafely();

    final query = _refreshingQuery = supportsGallerySelection ? state.searchConfig.copyWith() : null;
    try {
      await loadMore(checkLoadingState: false);
    } finally {
      if (identical(_refreshingQuery, query)) {
        _refreshingQuery = null;
      }
    }
  }

  @protected
  int clearGalleryResults() {
    final generation = replaceGalleryResultSource();
    _listedFavoriteFolder = null;
    state.firstGalleryIndex = 0;
    state.galleries.clear();
    state.prevGid = null;
    state.nextGid = null;
    state.seek = DateTime.now();
    state.totalCount = null;
    state.favoriteSortOrder = null;
    return generation;
  }

  /// Prepending must preserve the footer state at the other end of the list.
  Future<void> loadBefore() async {
    if (!acceptsGalleryPage || state.loadingState == LoadingState.loading || state.refreshState == LoadingState.loading) {
      return;
    }

    return _loadGalleryPage(_PageLoad.before, () => _getActiveGalleryPage(prevGid: state.prevGid));
  }

  /// A last-card callback runs after layout, possibly after a refresh or failure.
  VoidCallback? get autoLoadNextPage {
    final cursor = state.nextGid;
    if (cursor == null || state.loadingState != LoadingState.idle || state.refreshState == LoadingState.loading) {
      return null;
    }
    final generation = resultGeneration;
    return () {
      if (acceptsResultGeneration(generation) && state.loadingState == LoadingState.idle && state.nextGid == cursor) {
        loadMore();
      }
    };
  }

  Future<void> loadMore({bool checkLoadingState = true}) async {
    if (!acceptsGalleryPage || (checkLoadingState && state.loadingState == LoadingState.loading) || state.refreshState == LoadingState.loading) {
      return;
    }

    return _loadGalleryPage(_PageLoad.more, () => _getActiveGalleryPage(nextGid: state.nextGid));
  }

  Future<void> jumpPage(DateTime dateTime) async {
    if (!acceptsGalleryPage || state.loadingState == LoadingState.loading) {
      return;
    }

    return loadGalleryPageAtDate(dateTime, prevGid: state.prevGid, nextGid: state.nextGid);
  }

  @protected
  Future<void> loadGalleryPageAtDate(DateTime dateTime, {String? prevGid, String? nextGid, bool clearCursors = false}) {
    log.info('Jump page to $dateTime');
    return loadGalleryPageReplacingResults(
      () => _getActiveGalleryPage(nextGid: nextGid, prevGid: prevGid, seek: dateTime),
      clearCursors: clearCursors,
      date: dateTime,
    );
  }

  @protected
  Future<void> loadGalleryPageReplacingResults(
    Future<(GalleryPageInfo, List<Gallery>)?> Function() loadPage, {
    bool clearCursors = true,
    DateTime? date,
    bool reportFailure = true,
    bool Function()? isCurrent,
  }) async {
    if (!acceptsGalleryPage) {
      return;
    }
    if (clearCursors) {
      clearGalleryResults();
    } else {
      replaceGalleryResultSource();
      state.galleries.clear();
    }
    return _loadGalleryPage(_PageLoad.replace, loadPage, date: date, reportFailure: reportFailure, isCurrent: isCurrent);
  }

  Future<void> _loadGalleryPage(
    _PageLoad action,
    Future<(GalleryPageInfo, List<Gallery>)?> Function() loadPage, {
    String? updateId,
    DateTime? date,
    bool reportFailure = true,
    bool Function()? isCurrent,
  }) async {
    final generation = resultGeneration;
    bool canApply() => acceptsResultGeneration(generation) && (isCurrent?.call() ?? true);

    final previous = state.loadingState;
    final requestedNext = action == _PageLoad.more ? state.nextGid : null;
    final refresh = action == _PageLoad.refresh;
    final before = action == _PageLoad.before;
    if (refresh) {
      if (previous == LoadingState.loading) {
        state.loadingState = state.nextGid == null && state.galleries.isNotEmpty ? LoadingState.noMore : LoadingState.idle;
      }
      state.refreshState = LoadingState.loading;
      _updateRefreshState();
    } else {
      state.loadingState = LoadingState.loading;
      if (action == _PageLoad.replace) {
        updateSafely();
        jump2Top();
      } else if (!before) {
        updateSafely([loadingStateId]);
      }
    }

    final (GalleryPageInfo, List<Gallery>)? result;
    try {
      result = await loadPage();
    } catch (error) {
      if (!canApply()) {
        return;
      }
      if (reportFailure) {
        notifyGalleryFailure(refresh ? 'refreshGalleryFailed'.tr : 'getGalleriesFailed'.tr, error);
      }
      finishGalleryPageFailure(refresh: refresh, restore: before ? previous : null);
      return;
    }
    if (result == null || !canApply()) {
      return;
    }

    final (page, galleries) = result;
    final replace = refresh || action == _PageLoad.replace;
    if (replace) {
      state.firstGalleryIndex = 0;
      state.galleries = galleries;
      state.prevGid = page.prevGid;
      state.nextGid = page.nextGid;
      state.galleryCollectionKey = Key(newUUID());
    } else if (before) {
      state.firstGalleryIndex -= galleries.length;
      state.galleries.insertAll(0, galleries);
      state.prevGid = page.prevGid;
    } else {
      state.galleries.addAll(galleries);
      state.nextGid = page.nextGid;
    }
    state.totalCount = page.totalCount;
    state.favoriteSortOrder = page.favoriteSortOrder;
    didLoadGalleryPage(page, galleries, replacesResults: replace);

    if (refresh) {
      state.refreshState = LoadingState.idle;
    }
    if (date != null) {
      state.seek = date;
    }
    if (before) {
      state.loadingState = previous;
    } else if (state.nextGid == null) {
      _consumedNextCursors.clear();
      state.loadingState = state.prevGid == null && state.galleries.isEmpty ? LoadingState.noData : LoadingState.noMore;
    } else {
      // A page may add no rows yet advance. Only a previously requested cursor
      // stops automatic loading. Keep the response and its cursor for retry.
      if (previous == LoadingState.error) {
        _consumedNextCursors.clear();
      }
      if (requestedNext != null) {
        _consumedNextCursors.add(requestedNext);
      }
      state.loadingState = _consumedNextCursors.contains(state.nextGid) ? LoadingState.error : LoadingState.idle;
    }
    updateSafely(updateId == null ? null : [updateId]);
  }

  @protected
  void finishGalleryPageFailure({required bool refresh, LoadingState? restore}) {
    if (refresh) {
      state.refreshState = LoadingState.error;
      // If refresh superseded the first load, there is no other request left to finish it.
      if (state.galleries.isEmpty && state.loadingState == LoadingState.idle) {
        state.loadingState = LoadingState.error;
      }
      _updateRefreshState();
    } else {
      state.loadingState = restore ?? LoadingState.error;
      updateSafely([loadingStateId]);
    }
  }

  @protected
  void notifyGalleryFailure(String title, Object error, {bool allowReferLink = true}) {
    final message = switch (error) {
      DioException() => error.errorMsg,
      EHSiteException() => error.message,
      _ => error.toString(),
    };
    log.error(title, message);
    if (Get.context != null) {
      final link = allowReferLink && error is EHSiteException ? error.referLink : null;
      snack(
        title,
        message ?? '',
        isShort: true,
        onPressed: link == null ? null : () => launchUrlString(link, mode: LaunchMode.externalApplication),
      );
    }
  }

  Future<void> handleTapJumpButton() async {
    DateTime? dateTime = await showDatePicker(
      context: Get.context!,
      initialDate: state.seek,
      currentDate: DateTime.now(),
      firstDate: DateTime(2007),
      lastDate: DateTime.now(),
      initialEntryMode: DatePickerEntryMode.calendarOnly,
    );

    if (dateTime != null) {
      jumpPage(dateTime);
    }
  }

  Future<void> handleTapFilterButton([EHSearchConfigDialogType searchConfigDialogType = EHSearchConfigDialogType.filter]) async {
    await state.searchConfigInitCompleter.future;
    if (isClosed) {
      return;
    }
    final original = state.searchConfig;
    Map<String, dynamic>? result = await Get.dialog(
      EHSearchConfigDialog(searchConfig: original, type: searchConfigDialogType, currentSearch: editsCurrentSearch),
    );

    if (result == null || isClosed || !identical(original, state.searchConfig)) {
      return;
    }

    await applySearchFilters(result['searchConfig'] as SearchConfig);
  }

  Future<void> applySearchFilters(SearchConfig searchConfig) async {
    if (isClosed) {
      return;
    }
    // A changed filter must supersede an outstanding page before persistence
    // can yield. Keep coalescing identical submissions while loading.
    if (state.loadingState == LoadingState.loading && !state.searchConfig.isSameQueryAs(searchConfig)) {
      state.loadingState = LoadingState.idle;
    }
    state.searchConfig = searchConfig;
    await Future.wait([handleClearAndRefresh(), if (useSearchConfig) saveSearchConfig(searchConfig)]);
  }

  @protected
  DetailsSearchSource? detailsSearchSource(Gallery gallery) => useSearchConfig
      ? (config: state.searchConfig.copyWith(), site: gallery.galleryUrl.isEH ? SearchResumeSite.eh : SearchResumeSite.ex)
      : null;

  late final _addingToReadLater = <String>{};

  Future<void> handleAddToReadLater(BuildContext context, Gallery row, int index) async {
    final tab = HomeTabScope.of(context);
    final route = ModalRoute.of(context);
    bool active() => context.mounted && !isClosed && (tab == null || tab.value == state.route) && (route == null || isRouteVisible(route));

    if (!active() || row.blockedByLocalRules || state.refreshState == LoadingState.loading || !identical(visibleGalleries.elementAtOrNull(index), row)) {
      return;
    }
    final url = row.galleryUrl.url;
    if (!_addingToReadLater.add(url)) {
      return;
    }
    String feedback;
    try {
      await readLaterService.add(galleryUrl: url, title: row.title, gallery: row);
      feedback = 'inReadLater';
    } catch (_) {
      feedback = 'readLaterUpdateFailed';
    } finally {
      _addingToReadLater.remove(url);
    }
    if (active()) {
      toast(feedback.tr);
    }
  }

  DetailsPageArgument _details(Gallery gallery) => DetailsPageArgument(
        galleryUrl: gallery.galleryUrl,
        gallery: gallery,
        searchSource: UIConfig.isMacOS ? detailsSearchSource(gallery) : null,
      );

  void handleTapGalleryCard(Gallery gallery) {
    if (UIConfig.isMacOS && !styleSetting.isInMobileLayout) {
      MacDetailTabs.open(_details(gallery), newTab: false);
    } else {
      toRoute(Routes.details, arguments: _details(gallery));
    }
  }

  // Home selection changes before the frame that removes focus from an
  // offstage card. Recheck the source at activation time as well.
  bool isGalleryPageVisible(BuildContext context) {
    if (!context.mounted || isClosed) {
      return false;
    }
    final tab = HomeTabScope.of(context);
    final route = ModalRoute.of(context);
    return (tab == null || tab.value == state.route) && (route == null || isRouteVisible(route));
  }

  void openGalleryTab(BuildContext context, Gallery gallery) {
    if (!isGalleryPageVisible(context) || gallery.blockedByLocalRules || !visibleGalleries.contains(gallery)) {
      return;
    }
    MacDetailTabs.open(_details(gallery), newTab: true);
  }

  EHContextMenuAction? newTabAction(BuildContext context, Gallery gallery) {
    if (!UIConfig.isMacOS || styleSetting.isInMobileLayout || gallery.blockedByLocalRules) {
      return null;
    }
    final generation = resultGeneration;
    return EHContextMenuAction(
      text: 'openInNewDetailTab'.tr,
      icon: const Icon(Icons.tab_outlined, size: 18),
      onTap: () {
        if (acceptsResultGeneration(generation)) {
          openGalleryTab(context, gallery);
        }
      },
    );
  }

  void handleLongPressCard(BuildContext context, Gallery gallery, {Offset? position}) async {}

  void handleSecondaryTapCard(BuildContext context, Gallery gallery, {Offset? position}) {
    final action = newTabAction(context, gallery);
    if (action != null) {
      showEHContextMenu(context, position: position, actions: [action]);
    }
  }

  /// A tab can be closed or switch queries while a page or its translations are in flight.
  @protected
  bool get acceptsGalleryPage => !isClosed;

  Future<(GalleryPageInfo, List<Gallery>)?> _getActiveGalleryPage({
    String? prevGid,
    String? nextGid,
    bool cleanDuplicate = true,
    DateTime? seek,
  }) async {
    final generation = resultGeneration;
    final page = await getGalleryPage(prevGid: prevGid, nextGid: nextGid, seek: seek);
    if (!acceptsResultGeneration(generation)) {
      return null;
    }
    return (page, await postHandleNewGalleries(page.galleries, cleanDuplicate: cleanDuplicate));
  }

  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek}) async {
    final generation = resultGeneration;
    await state.searchConfigInitCompleter.future;
    if (!acceptsResultGeneration(generation)) {
      throw StateError('Gallery query was replaced');
    }
    return getGalleryPageForConfig(state.searchConfig, prevGid: prevGid, nextGid: nextGid, seek: seek);
  }

  @protected
  HtmlParser<GalleryPageInfo> get galleryPageParser => EHSpiderParser.galleryPage2GalleryPageInfo;

  @protected
  Future<GalleryPageInfo> getGalleryPageForConfig(
    SearchConfig config, {
    String? url,
    String? prevGid,
    String? nextGid,
    DateTime? seek,
    HtmlParser<GalleryPageInfo>? parser,
  }) {
    log.info('$runtimeType get data, prevGid:$prevGid, nextGid:$nextGid');
    final folder = config.searchFavoriteCategoryIndex;
    final request = ehRequest.requestGalleryPage(
      url: url,
      prevGid: prevGid,
      nextGid: nextGid,
      seek: seek,
      searchConfig: config,
      parser: parser ?? galleryPageParser,
    );
    if (!UIConfig.isMacOS || config.searchType != SearchType.favorite || folder == null || folder < 0) {
      return request;
    }
    return request.then((page) {
      _favoriteFoldersByPage[page] = folder;
      return page;
    });
  }

  Future<void> saveSearchConfig(SearchConfig searchConfig) async {
    await localConfigService.write(
      configKey: ConfigEnum.searchConfig,
      subConfigKey: searchConfigKey,
      value: jsonEncode(searchConfig),
    );
  }

  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) async {
    final generation = resultGeneration;
    final rows = cleanDuplicate ? distinctPageGalleries(galleries) : galleries;
    await translateGalleryTagsIfNeeded(rows);
    final filteredGalleries = await _filterByBlockingRules(rows);
    if (acceptsResultGeneration(generation)) {
      preloadGalleryCoversIfEnabled(rows);
    }
    return filteredGalleries;
  }

  @protected
  void preloadGalleryCoversIfEnabled(List<Gallery> galleries) {
    if (preferenceSetting.preloadGalleryCover.isTrue) {
      for (Gallery gallery in galleries) {
        getNetworkImageData(gallery.cover.url, useCache: true);
      }
    }
  }

  /// Only the desktop gallery search also coalesces repeats inside one response.
  @protected
  bool get deduplicateWithinPage => false;

  /// Preserve the source page for cursor and selection bookkeeping.
  @protected
  List<Gallery> distinctPageGalleries(List<Gallery> incoming) {
    final withinPage = deduplicateWithinPage;
    final loaded = state.galleries;
    if (incoming.isEmpty || (loaded.isEmpty && !withinPage)) {
      return incoming;
    }
    final addresses = HashSet<GalleryUrl>(
      equals: (a, b) => a.isEH == b.isEH && a.gid == b.gid && a.token == b.token,
      hashCode: (url) => Object.hash(url.isEH, url.gid, url.token),
    );
    if (loaded.length <= incoming.length) {
      addresses.addAll(loaded.map((row) => row.galleryUrl));
      return incoming.where((row) => withinPage ? addresses.add(row.galleryUrl) : !addresses.contains(row.galleryUrl)).toList();
    }

    // Keep only the new page's candidates when the loaded range is long.
    addresses.addAll(incoming.map((row) => row.galleryUrl));
    for (final row in loaded) {
      if (addresses.remove(row.galleryUrl) && addresses.isEmpty) {
        return [];
      }
    }
    return incoming.where((row) => withinPage ? addresses.remove(row.galleryUrl) : addresses.contains(row.galleryUrl)).toList();
  }

  Future<List<Gallery>> _filterByBlockingRules(List<Gallery> newGalleries) async {
    if (newGalleries.isEmpty) {
      return [];
    }

    // if all galleries are filtered, we keep the first one to indicate it
    List<Gallery> filteredGalleries = await localBlockRuleService.executeRules(newGalleries);
    if (filteredGalleries.isNotEmpty) {
      return filteredGalleries;
    } else {
      return newGalleries.sublist(0, 1).map((g) => g..blockedByLocalRules = true).toList();
    }
  }

  @protected
  Future<void> translateGalleryTagsIfNeeded(List<Gallery> galleries) =>
      tagTranslationService.translateTagsInBatchIfNeeded(galleries.map((gallery) => gallery.tags));
}
