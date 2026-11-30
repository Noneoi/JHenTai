import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/gallery_image_page_url.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_history.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_state_mixin.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/utils/check_util.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:throttling/throttling.dart';

import '../../../config/ui_config.dart';
import '../../../exception/eh_site_exception.dart';
import '../../../model/gallery.dart';
import '../../../model/gallery_page.dart';
import '../../../model/search_config.dart';
import '../../../model/search_resume_position.dart';
import '../../../network/eh_request.dart';
import '../../../service/local_config_service.dart';
import '../../../service/search_resume_service.dart';
import '../../../service/tag_translation_service.dart';
import '../../../utils/eh_spider_parser.dart';
import '../../../service/log.dart';
import '../../../utils/snack_util.dart';
import '../../../widget/eh_alert_dialog.dart';
import '../../../widget/loading_state_indicator.dart';
import 'gallery_search_results.dart';

mixin SearchPageLogicMixin on BasePageLogic {
  @override
  SearchPageStateMixin get state;

  @override
  bool get supportsGallerySelection => UIConfig.isMacOS;

  bool get isGalleryQuery => state.redirectUrl == null && state.searchConfig.searchType == SearchType.gallery;

  @override
  bool get autoLoadForFirstTime => false;

  @override
  bool get useSearchConfig => true;

  @override
  String get searchConfigKey => searchPageConfigKey;
  static const searchPageConfigKey = 'search';

  final String suggestionBodyId = 'suggestionBodyId';
  final String galleryBodyId = 'galleryBodyId';
  final String searchFieldId = 'searchFieldId';

  GallerySearchResults? _gallerySearch;
  SearchResumePosition? _resumeTarget;
  final _searchResumeResult = ValueNotifier<SearchResumeResult?>(null);
  bool _resumeScrollStarted = false;

  ValueListenable<SearchResumeResult?> get searchResumeResult => _searchResumeResult;

  bool get waitingForResumeScroll => _resumeTarget != null && !_resumeScrollStarted;

  void startResumeScroll() {
    if (waitingForResumeScroll && _searchResumeResult.value != null) {
      _resumeScrollStarted = true;
      // A short restored page may already have its last card in the cache.
      updateSafely([bodyId]);
    }
  }

  Future<void> returnToResumeQuery() async {
    final position = _resumeTarget;
    if (position == null || !acceptsGalleryPage) {
      return;
    }
    state.searchConfig = position.config;
    await refreshSearchResults(recordHistory: false, keepGallerySite: true);
  }

  @protected
  bool get hasSearchResumeTarget => _resumeTarget != null;

  @protected
  bool get gallerySearchUsesCurrentSite => _gallerySearch == null || _gallerySearch!.site == SearchResumeSite.current;

  bool get canSaveSearchResumePosition =>
      UIConfig.isMacOS &&
      acceptsGalleryPage &&
      isGalleryQuery &&
      state.bodyType == SearchPageBodyType.galleries &&
      state.refreshState != LoadingState.loading &&
      state.galleries.isNotEmpty &&
      _gallerySearch?.hasLoadedPages == true;

  /// The caller supplies the currently visible row selected by an explicit action.
  Future<SearchResumePosition?> saveSearchResumePosition(Gallery gallery) async {
    if (!canSaveSearchResumePosition || gallery.gid <= 0 || !GalleryUrl.isValidToken(gallery.token)) {
      return null;
    }
    final index = state.firstGalleryIndex + state.galleries.indexOf(gallery);
    final search = _gallerySearch!;
    final request = search.requestAt(index);
    if (!isLoadedGalleryAt(index, gallery) || request == null) {
      return null;
    }

    final position = SearchResumePosition.capture(config: search.config, site: search.site, target: gallery, request: request);
    await searchResumeService.savePosition(position);
    return position;
  }

  Future<void> restoreSearchResumePosition(SearchResumePosition position) async {
    if (!UIConfig.isMacOS) {
      return;
    }
    if (!state.searchConfigInitCompleter.isCompleted) {
      await state.searchConfigInitCompleter.future;
    }
    if (!acceptsGalleryPage) {
      return;
    }
    state.searchFieldFocusNode.unfocus();
    return _loadSearchResume(position);
  }

  Future<void> retrySearchResume() {
    final target = _resumeTarget;
    return target == null || state.loadingState == LoadingState.loading ? Future.value() : restoreSearchResumePosition(target);
  }

  Future<void> _loadSearchResume(SearchResumePosition position) async {
    state.searchConfig = position.config;
    _resumeTarget = position;
    state.shownResumeLocation = null;
    _resumeScrollStarted = false;
    _searchResumeResult.value = null;
    _prepareSearchResults(recordHistory: false);
    final search = _gallerySearch = GallerySearchResults(state.searchConfig, position.site);

    var atQueryStart = false;
    final loading = loadGalleryPageReplacingResults(() async {
      final page = await search.resume(
        position,
        _sitePageFetcher(search, resultGeneration, parser: EHSpiderParser.resumeSearchPage2GalleryPageInfo),
      );
      atQueryStart = page.atQueryStart;
      return page.page;
    }, reportFailure: false);
    final generation = resultGeneration;
    await loading;
    if (!acceptsResultGeneration(generation) || !identical(search, _gallerySearch) || !identical(position, _resumeTarget)) {
      return;
    }
    _searchResumeResult.value = state.loadingState == LoadingState.error
        ? (outcome: SearchResumeOutcome.unavailable, gallery: null)
        : searchResumeResultFor(state.galleries, position, atQueryStart: atQueryStart);
  }

  void _forgetSearchResume() {
    _resumeTarget = null;
    state.shownResumeLocation = null;
    _searchResumeResult.value = null;
  }

  @override
  Future<void> loadMore({bool checkLoadingState = true}) {
    final target = _resumeTarget;
    if (checkLoadingState && target != null && state.loadingState == LoadingState.error && _searchResumeResult.value?.outcome == SearchResumeOutcome.unavailable) {
      return _loadSearchResume(target);
    }
    return super.loadMore(checkLoadingState: checkLoadingState);
  }

  @override
  Future<void> handleRefresh({String? updateId}) {
    _forgetSearchResume();
    return super.handleRefresh(updateId: updateId);
  }

  @override
  int clearGalleryResults() {
    _gallerySearch?.clearLoadedPages();
    _searchResumeResult.value = null;
    return super.clearGalleryResults();
  }

  @override
  void didLoadGalleryPage(GalleryPageInfo page, List<Gallery> added, {required bool replacesResults}) {
    super.didLoadGalleryPage(page, added, replacesResults: replacesResults);
    _gallerySearch?.pageLoaded(
      page,
      count: added.length,
      firstIndex: state.firstGalleryIndex,
      total: state.galleries.length,
      replacesResults: replacesResults,
    );
  }

  final Debouncing suggestDebouncing = Debouncing(duration: const Duration(milliseconds: 300));
  final Debouncing recordDebouncing = Debouncing(duration: const Duration(milliseconds: 1000));

  @override
  Future<void> onInit() async {
    await super.onInit();

    String? configString = await localConfigService.read(configKey: ConfigEnum.enableSearchHistoryTranslation);
    if (configString != null) {
      state.enableSearchHistoryTranslation = configString == 'true';
    }
    state.enableSearchHistoryTranslationCompleter.complete();
  }

  @override
  void onClose() {
    leaveGallerySelection();
    state.searchFieldFocusNode.dispose();
    suggestDebouncing.close();
    recordDebouncing.close();
    _searchResumeResult.dispose();
  }

  @override
  Future<void> handleClearAndRefresh() async {
    state.searchFieldFocusNode.unfocus();
    return refreshSearchResults();
  }

  @protected
  Future<void> refreshSearchResults({bool recordHistory = true, bool keepGallerySite = false}) {
    final wasResuming = _resumeTarget != null;
    _forgetSearchResume();
    _prepareSearchResults(recordHistory: recordHistory);

    if (UIConfig.isMacOS && isGalleryQuery) {
      final previous = _gallerySearch;
      final site = (keepGallerySite ? previous?.site : null) ?? SearchResumeSite.current;
      final loading = state.loadingState == LoadingState.loading;
      // The base refresh coalesces an identical in-flight query. Retain its own result source.
      if (wasResuming || !loading || previous == null || previous.site != site || !previous.config.isSameQueryAs(state.searchConfig)) {
        _gallerySearch = GallerySearchResults(state.searchConfig, site, lastGid: keepGallerySite ? previous?.lastGid : null);
      }
      if (loading && (wasResuming || (previous != null && previous.site != site))) {
        state.loadingState = LoadingState.idle;
      }
    } else {
      _gallerySearch = null;
    }
    return super.handleClearAndRefresh();
  }

  void _prepareSearchResults({required bool recordHistory}) {
    state.hasSearched = true;
    if (state.bodyType == SearchPageBodyType.suggestionAndHistory) {
      toggleBodyType();
    }
    state.redirectUrl = null;

    if (recordHistory) {
      writeHistory();
    }

    state.pageStorageKey = PageStorageKey('$runtimeType::${Random().nextInt(9999999)}');
  }

  Future<void> handleFileSearch() async {
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowCompression: false,
        compressionQuality: 0,
      );
    } on Exception catch (e) {
      log.error('Pick file failed', e);
      return;
    }

    if (result == null || isClosed) {
      return;
    }

    return searchFile(result.files.first);
  }

  Future<void> searchFile(PlatformFile file) async {
    if (!state.searchConfigInitCompleter.isCompleted) {
      await state.searchConfigInitCompleter.future;
    }
    if (isClosed) {
      return;
    }
    log.info('File search');
    _forgetSearchResume();
    _gallerySearch = null;

    state.hasSearched = true;

    if (state.bodyType == SearchPageBodyType.suggestionAndHistory) {
      toggleBodyType();
    }

    final generation = replaceGalleryResultSource();
    state.galleries.clear();
    state.firstGalleryIndex = 0;
    state.prevGid = null;
    state.nextGid = null;
    state.totalCount = null;
    state.favoriteSortOrder = null;

    state.loadingState = LoadingState.loading;
    state.searchConfig.keyword = null;
    updateSafely();

    try {
      final redirectUrl = await ehRequest.requestLookup(
        imagePath: file.path!,
        imageName: file.name,
        parser: EHSpiderParser.imageLookup2RedirectUrl,
      );
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      state.redirectUrl = redirectUrl;
    } on DioException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('fileSearchFailed'.tr, e.errorMsg);
      snack('fileSearchFailed'.tr, e.errorMsg ?? '');
      state.hasSearched = false;
      state.loadingState = LoadingState.idle;
      updateSafely();
      return;
    } on EHSiteException catch (e) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      log.error('fileSearchFailed'.tr, e.message);
      snack('fileSearchFailed'.tr, e.message);
      state.hasSearched = false;
      state.loadingState = LoadingState.idle;
      updateSafely();
      return;
    } on CheckException catch (_) {
      if (!acceptsResultGeneration(generation)) {
        return;
      }
      state.hasSearched = false;
      state.loadingState = LoadingState.idle;
      updateSafely();
      rethrow;
    }

    log.info('Get redirect url success:${state.redirectUrl}');
    return loadMore(checkLoadingState: false);
  }

  Future<void> onInputChanged(String text) async {
    await state.searchConfigInitCompleter.future;
    state.searchConfig.keyword = text;

    GalleryUrl? galleryUrl = GalleryUrl.tryParse(text);
    if (galleryUrl != null) {
      state.inputGalleryUrl = galleryUrl;
      state.inputGalleryImagePageUrl = null;
      updateSafely([suggestionBodyId]);
      return;
    }

    GalleryImagePageUrl? galleryImagePageUrl = GalleryImagePageUrl.tryParse(text);
    if (galleryImagePageUrl != null) {
      state.inputGalleryUrl = null;
      state.inputGalleryImagePageUrl = galleryImagePageUrl;
      updateSafely([suggestionBodyId]);
      return;
    }

    state.inputGalleryUrl = null;
    state.inputGalleryImagePageUrl = null;
    waitAndSearchTags();
  }

  /// search only if there's no timer active (300ms)
  Future<void> waitAndSearchTags() async {
    if (state.searchConfig.keyword?.trim().isEmpty ?? true) {
      return;
    }

    /// only search after 300ms
    suggestDebouncing.debounce(searchTags);
  }

  Future<void> searchTags() async {
    String keyword = state.searchConfig.keyword!;
    if (keyword.isEmpty) {
      return;
    }

    state.suggestions = await fetchTagSuggestions(keyword);

    if (state.bodyType == SearchPageBodyType.suggestionAndHistory) {
      updateSafely([suggestionBodyId]);
    }

    if (state.suggestions.isNotEmpty && !state.hideSearchHistory) {
      state.hideSearchHistory = true;
      updateSafely([suggestionBodyId]);
    }
  }

  Future<List<TagAutoCompletionMatch>> fetchTagSuggestions(String keyword) => fetchSearchTagSuggestions(keyword);

  @override
  Future<void> jumpPage(DateTime dateTime) async {
    _forgetSearchResume();
    final search = _gallerySearch;
    final fromDraft = search != null &&
        state.bodyType == SearchPageBodyType.suggestionAndHistory &&
        !search.config.isSameQueryAs(state.searchConfig);
    if (state.bodyType == SearchPageBodyType.suggestionAndHistory) {
      toggleBodyType();
    }
    state.hasSearched = true;
    if (fromDraft) {
      _gallerySearch = GallerySearchResults(state.searchConfig, SearchResumeSite.current);
      return loadGalleryPageAtDate(dateTime, clearCursors: true);
    }
    return super.jumpPage(dateTime);
  }

  @override
  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek}) async {
    if (state.redirectUrl != null) {
      log.info('Get galleries data with file search, prevGid:$prevGid, nextGid:$nextGid');
      return ehRequest.requestGalleryPage(
        prevGid: prevGid,
        nextGid: nextGid,
        seek: seek,
        url: state.redirectUrl,
        parser: EHSpiderParser.galleryPage2GalleryPageInfo,
      );
    }
    if (!UIConfig.isMacOS || !isGalleryQuery) {
      return super.getGalleryPage(prevGid: prevGid, nextGid: nextGid, seek: seek);
    }

    final generation = resultGeneration;
    await state.searchConfigInitCompleter.future;
    if (!acceptsResultGeneration(generation)) {
      throw StateError('Search is no longer active');
    }
    final search = _gallerySearch ??= GallerySearchResults(state.searchConfig, SearchResumeSite.current);
    return search.fetchPage(_sitePageFetcher(search, generation), prevGid: prevGid, nextGid: nextGid, seek: seek);
  }

  Future<GalleryPageInfo> Function(GalleryPageRequest) _sitePageFetcher(
    GallerySearchResults search,
    int generation, {
    HtmlParser<GalleryPageInfo>? parser,
  }) {
    void checkActive() {
      if (!acceptsResultGeneration(generation) || !identical(search, _gallerySearch)) {
        throw StateError('Search is no longer active');
      }
    }

    return (request) async {
      checkActive();
      final site = search.site.indexUrl;
      final page = await getGalleryPageForConfig(
        search.config,
        url: site == search.config.toPath() ? null : site,
        prevGid: request.prevGid,
        nextGid: request.nextGid,
        seek: request.seek,
        parser: parser,
      );
      checkActive();
      return page;
    };
  }

  @override
  void handleTapGalleryCard(Gallery gallery) async {
    state.searchFieldFocusNode.unfocus();
    super.handleTapGalleryCard(gallery);
  }

  Future<void> handleTapClearButton() async {
    await state.searchConfigInitCompleter.future;

    if (isEmptyOrNull(state.searchConfig.keyword)) {
      state.searchConfig.tags?.clear();
    } else {
      state.searchConfig.keyword = '';
    }
    update([searchFieldId]);
  }

  void toggleDeleteSearchHistoryMode() {
    state.inDeleteSearchHistoryMode = !state.inDeleteSearchHistoryMode;
    update([suggestionBodyId]);

    if (state.inDeleteSearchHistoryMode) {
      toast('tapChip2Delete'.tr);
    }
  }

  Future<void> handleClearAllSearchHistories() async {
    bool? result = await Get.dialog(EHDialog(title: 'deleteAll'.tr + '?'));

    if (result == true) {
      await searchHistoryService.clearHistory();
      update([suggestionBodyId]);
    }
  }

  Future<void> handleDeleteSearchHistory(SearchHistory history) async {
    await searchHistoryService.deleteHistory(history);

    /// exit delete mode if there's no history
    if (searchHistoryService.histories.isEmpty) {
      state.inDeleteSearchHistoryMode = false;
    }
    update([suggestionBodyId]);
  }

  void writeHistory() {
    /// do not record file search
    if (state.redirectUrl != null) {
      return;
    }

    String searchPhrase = state.searchConfig.computeFullKeywords();
    if (searchPhrase.isEmpty) {
      return;
    }

    searchHistoryService.writeHistory(searchPhrase);
  }

  void toggleBodyType() {
    leaveGallerySelection();
    state.bodyType = (state.bodyType == SearchPageBodyType.galleries ? SearchPageBodyType.suggestionAndHistory : SearchPageBodyType.galleries);
    update();
  }

  void toggleHideSearchHistory() {
    state.hideSearchHistory = !state.hideSearchHistory;
    update([suggestionBodyId]);
  }

  Future<void> toggleEnableSearchHistoryTranslation() async {
    await state.enableSearchHistoryTranslationCompleter.future;
    
    state.enableSearchHistoryTranslation = !state.enableSearchHistoryTranslation;
    await localConfigService.write(configKey: ConfigEnum.enableSearchHistoryTranslation, value: state.enableSearchHistoryTranslation.toString());
    update([suggestionBodyId]);
  }
}

Future<List<TagAutoCompletionMatch>> fetchSearchTagSuggestions(String keyword) async {
  log.info('search for $keyword');
  if (tagTranslationService.isReady) {
    return tagTranslationService.searchTags(keyword, limit: 100);
  }

  final lastPart = keyword.split(' ').last;
  final operator = lastPart.startsWith('-') || lastPart.startsWith('~') ? lastPart[0] : null;
  final effectivePart = operator == null ? lastPart : lastPart.substring(1);
  if (effectivePart.isEmpty) {
    return [];
  }

  try {
    final tags = await ehRequest.requestTagSuggestion(effectivePart, EHSpiderParser.tagSuggestion2TagList);
    return tags
        .map((tag) => (
              searchText: keyword,
              matchStart: keyword.length - lastPart.length,
              matchEnd: keyword.length,
              tagData: TagData(namespace: tag.namespace, key: tag.key),
              operator: operator,
              score: 0.0,
              namespaceMatch: tag.namespace.contains(effectivePart)
                  ? (start: tag.namespace.indexOf(effectivePart), end: tag.namespace.indexOf(effectivePart) + effectivePart.length)
                  : null,
              translatedNamespaceMatch: null,
              keyMatch: tag.key.contains(effectivePart) ? (start: tag.key.indexOf(effectivePart), end: tag.key.indexOf(effectivePart) + effectivePart.length) : null,
              tagNameMatch: null,
            ))
        .toList();
  } on DioException catch (e) {
    log.error('Request tag suggestion failed', e);
    return [];
  }
}
