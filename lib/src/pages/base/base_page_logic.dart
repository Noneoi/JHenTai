import 'dart:async';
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
import '../../model/search_resume_position.dart';
import '../../network/eh_request.dart';
import '../../routes/routes.dart';
import '../../service/local_block_rule_service.dart';
import '../../service/tag_translation_service.dart';
import '../../setting/user_setting.dart';
import '../../utils/eh_spider_parser.dart';
import '../../service/log.dart';
import '../../utils/route_util.dart';
import '../../utils/snack_util.dart';
import '../../utils/toast_util.dart';
import '../../utils/uuid_util.dart';
import '../../widget/loading_state_indicator.dart';
import '../details/details_page_logic.dart';
import 'base_page_state.dart';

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
  SearchConfig? _refreshingQuery;
  final _favoriteFoldersByPage = Expando<int>();
  int? _listedFavoriteFolder;

  /// The explicit folder used to fetch these results, including a saved favorites search.
  int? get listedFavoriteFolder => _listedFavoriteFolder;

  List<Gallery> get visibleGalleries => state.galleries;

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
    if (supportsGallerySelection) {
      _resultGeneration++;
      state.refreshState = LoadingState.idle;
    }
    return _resultGeneration;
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

    if (useSearchConfig) {
      localConfigService.read(configKey: ConfigEnum.searchConfig, subConfigKey: searchConfigKey).then((searchConfigString) {
        if (searchConfigString != null) {
          Map<String, dynamic> map = jsonDecode(searchConfigString);
          state.searchConfig = SearchConfig.fromJson(map);
        }
      }).whenComplete(() {
        state.searchConfigInitCompleter.complete();
      });
    } else {
      state.searchConfigInitCompleter.complete();
    }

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

  void _updateRefreshState() => updateSafely([refreshStateId, if (supportsGallerySelection) bodyId]);

  /// pull-down
  Future<void> handlePullDown() async {
    if (state.prevGid == null) {
      return handleRefresh();
    }

    return loadBefore();
  }

  /// not clear current data before refresh
  /// [updateId] is for subclass to override
  Future<void> handleRefresh({String? updateId}) async {
    if (state.refreshState == LoadingState.loading) {
      return;
    }

    final generation = replaceGalleryResultSource();
    if (supportsGallerySelection && state.loadingState == LoadingState.loading) {
      state.loadingState = state.nextGid == null && state.galleries.isNotEmpty ? LoadingState.noMore : LoadingState.idle;
    }
    state.refreshState = LoadingState.loading;
    _updateRefreshState();

    GalleryPageInfo galleryPage;
    List<Gallery> galleries;
    try {
      final result = await _getActiveGalleryPage(cleanDuplicate: false);
      if (result == null || !acceptsResultGeneration(generation)) {
        return;
      }
      (galleryPage, galleries) = result;
    } on DioException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('refreshGalleryFailed'.tr, e.errorMsg);
      snack('refreshGalleryFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.refreshState = LoadingState.error;
      _updateRefreshState();
      return;
    } on EHSiteException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('refreshGalleryFailed'.tr, e.message);
      snack(
        'refreshGalleryFailed'.tr,
        e.message,
        isShort: true,
        onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
      );
      state.refreshState = LoadingState.error;
      _updateRefreshState();
      return;
    } catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('refreshGalleryFailed'.tr, e.toString());
      snack('refreshGalleryFailed'.tr, e.toString(), isShort: true);
      state.refreshState = LoadingState.error;
      _updateRefreshState();
      return;
    }

    state.firstGalleryIndex = 0;
    state.galleries = galleries;
    state.totalCount = galleryPage.totalCount;
    state.prevGid = galleryPage.prevGid;
    state.nextGid = galleryPage.nextGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;
    state.galleryCollectionKey = Key(newUUID());
    didLoadGalleryPage(galleryPage, galleries, replacesResults: true);

    state.refreshState = LoadingState.idle;

    if (state.nextGid == null && state.prevGid == null && state.galleries.isEmpty) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null) {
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

  /// clear current data first, then refresh
  Future<void> handleClearAndRefresh() async {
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

  /// pull-down to load page before(after jumping to a certain page), after load, we must restore [state.downloadState]
  /// to [prevState] in case of [prevState] is [noMore]
  Future<void> loadBefore() async {
    if (state.loadingState == LoadingState.loading || (supportsGallerySelection && state.refreshState == LoadingState.loading)) {
      return;
    }

    final generation = _resultGeneration;
    LoadingState prevState = state.loadingState;
    state.loadingState = LoadingState.loading;

    GalleryPageInfo galleryPage;
    List<Gallery> galleries;
    try {
      final result = await _getActiveGalleryPage(prevGid: state.prevGid);
      if (result == null || !acceptsResultGeneration(generation)) {
        return;
      }
      (galleryPage, galleries) = result;
    } on DioException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('getGalleriesFailed'.tr, e.errorMsg);
      snack('getGalleriesFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.loadingState = prevState;
      updateSafely([loadingStateId]);
      return;
    } on EHSiteException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('getGalleriesFailed'.tr, e.message);
      snack(
        'getGalleriesFailed'.tr,
        e.message,
        isShort: true,
        onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
      );
      state.loadingState = prevState;
      updateSafely([loadingStateId]);
      return;
    } catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('getGalleriesFailed'.tr, e.toString());
      snack('getGalleriesFailed'.tr, e.toString(), isShort: true);
      state.loadingState = prevState;
      updateSafely([loadingStateId]);
      return;
    }

    state.firstGalleryIndex -= galleries.length;
    state.galleries.insertAll(0, galleries);
    state.totalCount = galleryPage.totalCount;
    state.prevGid = galleryPage.prevGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;
    didLoadGalleryPage(galleryPage, galleries, replacesResults: false);

    state.loadingState = prevState;

    updateSafely();
  }

  /// has scrolled to bottom, so need to load more data.
  Future<void> loadMore({bool checkLoadingState = true}) async {
    if ((checkLoadingState && state.loadingState == LoadingState.loading) || (supportsGallerySelection && state.refreshState == LoadingState.loading)) {
      return;
    }

    final generation = _resultGeneration;
    state.loadingState = LoadingState.loading;
    updateSafely([loadingStateId]);

    GalleryPageInfo galleryPage;
    List<Gallery> galleries;
    try {
      final result = await _getActiveGalleryPage(nextGid: state.nextGid);
      if (result == null || !acceptsResultGeneration(generation)) {
        return;
      }
      (galleryPage, galleries) = result;
    } on DioException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('getGalleriesFailed'.tr, e.errorMsg);
      snack('getGalleriesFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    } on EHSiteException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('getGalleriesFailed'.tr, e.message);
      snack(
        'getGalleriesFailed'.tr,
        e.message,
        isShort: true,
        onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
      );
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    } catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('getGalleriesFailed'.tr, e.toString());
      snack('getGalleriesFailed'.tr, e.toString(), isShort: true);
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    }

    state.galleries.addAll(galleries);
    state.totalCount = galleryPage.totalCount;
    state.nextGid = galleryPage.nextGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;
    didLoadGalleryPage(galleryPage, galleries, replacesResults: false);

    if (state.nextGid == null && state.prevGid == null && state.galleries.isEmpty) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }

    updateSafely();
  }

  Future<void> jumpPage(DateTime dateTime) async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    return loadGalleryPageAtDate(dateTime, prevGid: state.prevGid, nextGid: state.nextGid);
  }

  @protected
  Future<void> loadGalleryPageAtDate(DateTime dateTime, {String? prevGid, String? nextGid, bool clearCursors = false}) {
    log.info('Jump page to $dateTime');
    return loadGalleryPageReplacingResults(
      () => _getActiveGalleryPage(fetchPage: () => getGalleryPage(nextGid: nextGid, prevGid: prevGid, seek: dateTime)),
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
    final generation = clearCursors ? clearGalleryResults() : replaceGalleryResultSource();
    bool canApply() => acceptsResultGeneration(generation) && (isCurrent?.call() ?? true);

    if (!clearCursors) {
      state.galleries.clear();
    }
    state.loadingState = LoadingState.loading;
    updateSafely();

    jump2Top();

    GalleryPageInfo galleryPage;
    List<Gallery> galleries;
    try {
      final result = await loadPage();
      if (result == null || !canApply()) {
        return;
      }
      (galleryPage, galleries) = result;
    } catch (error) {
      if (!canApply()) {
        return;
      }
      if (reportFailure) {
        final message = switch (error) {
          DioException() => error.errorMsg,
          EHSiteException() => error.message,
          _ => error.toString(),
        };
        final referLink = error is EHSiteException ? error.referLink : null;
        log.error('getGalleriesFailed'.tr, message);
        snack(
          'getGalleriesFailed'.tr,
          message ?? '',
          isShort: true,
          onPressed: referLink == null ? null : () => launchUrlString(referLink, mode: LaunchMode.externalApplication),
        );
      }
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    }

    state.firstGalleryIndex = 0;
    state.galleries = galleries;
    state.totalCount = galleryPage.totalCount;
    state.prevGid = galleryPage.prevGid;
    state.nextGid = galleryPage.nextGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;
    state.galleryCollectionKey = Key(newUUID());
    didLoadGalleryPage(galleryPage, galleries, replacesResults: true);

    if (date != null) {
      state.seek = date;
    }

    if (state.nextGid == null && state.prevGid == null && state.galleries.isEmpty) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }

    updateSafely();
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

    final original = state.searchConfig;
    Map<String, dynamic>? result = await Get.dialog(
      EHSearchConfigDialog(searchConfig: original, type: searchConfigDialogType, currentSearch: editsCurrentSearch),
    );

    if (result == null || (supportsGallerySelection && (isClosed || !identical(original, state.searchConfig)))) {
      return;
    }

    await applySearchFilters(result['searchConfig'] as SearchConfig);
  }

  Future<void> applySearchFilters(SearchConfig searchConfig) async {
    state.searchConfig = searchConfig;

    if (supportsGallerySelection) {
      await Future.wait([handleClearAndRefresh(), if (useSearchConfig) saveSearchConfig(searchConfig)]);
      return;
    }

    /// No need to save at search page
    if (useSearchConfig) {
      await saveSearchConfig(searchConfig);
    }

    handleClearAndRefresh();
  }

  @protected
  DetailsSearchSource? detailsSearchSource(Gallery gallery) => useSearchConfig
      ? (config: state.searchConfig.copyWith(), site: gallery.galleryUrl.isEH ? SearchResumeSite.eh : SearchResumeSite.ex)
      : null;

  void handleTapGalleryCard(Gallery gallery) async {
    toRoute(
      Routes.details,
      arguments: DetailsPageArgument(
        galleryUrl: gallery.galleryUrl,
        gallery: gallery,
        searchSource: UIConfig.isMacOS ? detailsSearchSource(gallery) : null,
      ),
    );
  }

  void handleLongPressCard(BuildContext context, Gallery gallery, {Offset? position}) async {}

  void handleSecondaryTapCard(BuildContext context, Gallery gallery, {Offset? position}) async {}

  /// A tab can be closed or switch queries while a page or its translations are in flight.
  @protected
  bool get acceptsGalleryPage => !isClosed;

  Future<(GalleryPageInfo, List<Gallery>)?> _getActiveGalleryPage({
    String? prevGid,
    String? nextGid,
    bool cleanDuplicate = true,
    Future<GalleryPageInfo> Function()? fetchPage,
  }) async {
    final generation = _resultGeneration;
    try {
      final page = await (fetchPage?.call() ?? getGalleryPage(prevGid: prevGid, nextGid: nextGid));
      if (!acceptsResultGeneration(generation)) {
        return null;
      }
      return (page, await postHandleNewGalleries(page.galleries, cleanDuplicate: cleanDuplicate));
    } catch (_) {
      if (acceptsResultGeneration(generation)) {
        rethrow;
      }
      return null;
    }
  }

  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek}) async {
    await state.searchConfigInitCompleter.future;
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
    if (cleanDuplicate) {
      _cleanDuplicateGallery(galleries);
    }

    await translateGalleryTagsIfNeeded(galleries);
    final filteredGalleries = await _filterByBlockingRules(galleries);
    preloadGalleryCoversIfEnabled(galleries);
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

  /// deal with the first and last page
  void _cleanDuplicateGallery(List<Gallery> newGalleries) {
    newGalleries.removeWhere((newGallery) => state.galleries.firstWhereOrNull((e) => e.galleryUrl == newGallery.galleryUrl) != null);
  }

  Future<List<Gallery>> _filterByBlockingRules(List<Gallery> newGalleries) async {
    if (newGalleries.isEmpty) {
      return newGalleries;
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
  Future<void> translateGalleryTagsIfNeeded(List<Gallery> galleries) async {
    await Future.wait(galleries.map((gallery) {
      return tagTranslationService.translateTagsIfNeeded(gallery.tags);
    }).toList());
  }
}
