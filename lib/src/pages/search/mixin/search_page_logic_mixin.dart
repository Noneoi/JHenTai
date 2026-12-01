import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/active_search_filter.dart';
import 'package:jhentai/src/model/gallery_image_page_url.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_state_mixin.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/utils/check_util.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:throttling/throttling.dart';

import '../../../config/ui_config.dart';
import '../../../exception/eh_site_exception.dart';
import '../../../model/gallery.dart';
import '../../../model/gallery_page.dart';
import '../../../model/search_config.dart';
import '../../../model/search_resume_position.dart';
import '../../../network/eh_request.dart';
import '../../../service/local_block_rule_service.dart';
import '../../../service/local_config_service.dart';
import '../../../service/log.dart';
import '../../../service/search_resume_service.dart';
import '../../../service/tag_translation_service.dart';
import '../../../setting/eh_setting.dart';
import '../../../utils/eh_spider_parser.dart';
import '../../../utils/snack_util.dart';
import '../../../widget/loading_state_indicator.dart';
import '../../details/details_page_logic.dart' show DetailsSearchSource;
import '../search_tag_suggestions.dart';
import 'gallery_search_results.dart';

export '../search_tag_suggestions.dart' show fetchOfficialSearchTagSuggestions, fetchSearchTagSuggestions;

typedef SearchPageAnchor = ({int generation, int position, Gallery? gallery});
typedef _SearchResumeIntent = ({SearchResumePosition position, bool fromStart, int siteRevision});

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
  bool get editsCurrentSearch => true;

  @override
  String get searchConfigKey => searchPageConfigKey;
  static const searchPageConfigKey = 'search';

  final String suggestionBodyId = 'suggestionBodyId';
  final String galleryBodyId = 'galleryBodyId';
  final String searchFieldId = 'searchFieldId';

  MacosTagSuggestionsController? _macosTagSuggestions;

  MacosTagSuggestionsController get macosTagSuggestions => _macosTagSuggestions ??= MacosTagSuggestionsController(
        automaticSiteFallback: true,
        initialLocalLimit: initialMacosTagSuggestionLimit,
        canPublish: () => !isClosed && _canUseResumePane,
      );

  @protected
  int? get initialMacosTagSuggestionLimit => null;

  void clearMacosTagSuggestions() => _macosTagSuggestions?.clear();

  TextEditingController createMacosSearchInput(String text) {
    final input = TextEditingController.fromValue(TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length)));
    final suggestions = macosTagSuggestions;
    var previous = input.value;
    input.addListener(() {
      final value = input.value;
      final sameText = previous.text == value.text;
      final wasComposing = previous.isComposingRangeValid && !previous.composing.isCollapsed;
      previous = value;
      // TextField.onChanged handles typing. The IME can also commit without changing the text.
      if (sameText && state.bodyType == SearchPageBodyType.suggestionAndHistory) {
        suggestions.setInput(value, allowAutomaticSiteFallback: wasComposing);
      }
    });
    var hadMatches = false;
    suggestions.addListener(() {
      final hasMatches = suggestions.matches.isNotEmpty;
      if (hasMatches && !hadMatches && !state.hideSearchHistory && state.bodyType == SearchPageBodyType.suggestionAndHistory) {
        state.hideSearchHistory = true;
        updateSafelyInNextFrame([suggestionBodyId]);
      }
      hadMatches = hasMatches;
    });
    return input;
  }

  void syncMacosSearchSuggestions({bool allowSiteFallback = false}) {
    final input = state.searchInputController;
    if (input != null && state.bodyType == SearchPageBodyType.suggestionAndHistory) {
      macosTagSuggestions.setInput(input.value, allowAutomaticSiteFallback: allowSiteFallback);
    }
  }

  GallerySearchResults? _gallerySearch;
  ({SearchConfig config, String url})? _nonGallerySearchSource;
  bool _keepNonGallerySearchSource = false;
  SearchConfig? _searchFiltersBeforeOverride;
  bool _searchFiltersSuspended = false;
  bool _searchExpungedOnly = false;
  int? _fileLookupGeneration;
  _SearchResumeIntent? _resumeIntent;
  Object? _pendingResume;
  Worker? _resumeSiteWatcher;
  bool _resumePaneVisible = true;
  bool _resumePaneHasDeparted = false;
  final _searchResumeResult = ValueNotifier<SearchResumeResult?>(null);
  bool _resumeScrollStarted = false;
  Object? _pageMove;
  bool _waitingForPageScroll = false;
  ({SearchPageAnchor anchor, double offset})? _pageLanding;

  ValueListenable<SearchResumeResult?> get searchResumeResult => _searchResumeResult;

  bool get searchFiltersSuspended => _searchFiltersSuspended;
  bool get searchExpungedOnly => _searchExpungedOnly;
  bool get hasTemporarySearchFilters => _searchFiltersBeforeOverride != null;

  bool get _canUseTemporarySearchFilters =>
      UIConfig.isMacOS &&
      !isClosed &&
      _canUseResumePane &&
      state.hasSearched &&
      state.bodyType == SearchPageBodyType.galleries &&
      state.redirectUrl == null &&
      _fileLookupGeneration != resultGeneration;

  bool get canSuspendSearchFilters => _canUseTemporarySearchFilters &&
      (searchFiltersSuspended ||
          ActiveSearchFilter.fromConfig(state.searchConfig).any((filter) => switch (filter.kind) {
                SearchFilterKind.tag => state.searchConfig.tags![filter.tagIndex!].namespace.isNotEmpty,
                SearchFilterKind.favoriteCategory => false,
                SearchFilterKind.onlyExpunged => !searchExpungedOnly,
                _ => true,
              }));

  bool get canSearchExpungedOnly => _canUseTemporarySearchFilters &&
      (isGalleryQuery || state.searchConfig.searchType == SearchType.watched);

  Future<void> setSearchFiltersSuspended(bool suspended) =>
      canSuspendSearchFilters ? _setTemporarySearchFilters(suspended: suspended, expungedOnly: searchExpungedOnly) : Future.value();

  Future<void> setSearchExpungedOnly(bool only) =>
      canSearchExpungedOnly ? _setTemporarySearchFilters(suspended: searchFiltersSuspended, expungedOnly: only) : Future.value();

  Future<void> restoreSearchFilters() => _setTemporarySearchFilters(suspended: false, expungedOnly: false);

  Future<void> _setTemporarySearchFilters({required bool suspended, required bool expungedOnly}) async {
    if (!_canUseTemporarySearchFilters || (suspended == searchFiltersSuspended && expungedOnly == searchExpungedOnly)) {
      return;
    }
    final previous = state.searchConfig;
    final complete = _configuredSearchWithCurrentInput();
    final effective = suspended ? complete.withoutStructuredFilters() : complete.copyWith();
    if (expungedOnly) {
      effective.onlySearchExpungedGalleries = true;
    }
    _searchFiltersBeforeOverride = suspended || expungedOnly ? complete : null;
    _searchFiltersSuspended = suspended;
    _searchExpungedOnly = expungedOnly;
    state.searchConfig = effective;
    if (previous.isSameQueryAs(effective)) {
      updateSafely();
      return;
    }
    await refreshAfterSearchFilterChange(recordHistory: false);
  }

  SearchConfig _configuredSearchWithCurrentInput() {
    final current = state.searchConfig;
    final previous = _searchFiltersBeforeOverride;
    if (previous == null) {
      return current.copyWith();
    }

    final complete = previous.copyWith(publishDateOrder: current.publishDateOrder)..keyword = current.keyword;
    // Older filter dialogs stored some manually entered text as namespace-less
    // tags. Keep their original positions unless the user clears that input.
    final raw = current.tags?.where((tag) => tag.namespace.isEmpty) ?? const <TagData>[];
    if (!const IterableEquality<TagData>().equals(raw, complete.tags?.where((tag) => tag.namespace.isEmpty) ?? const <TagData>[])) {
      complete.tags = [...?complete.tags?.where((tag) => tag.namespace.isNotEmpty), ...raw];
    }
    return complete;
  }

  /// A new linked search can inherit the ordinary filters of this pane.
  void endTemporarySearchFiltersForReplacement() {
    clearMacosTagSuggestions();
    if (hasTemporarySearchFilters) {
      state.searchConfig = _configuredSearchWithCurrentInput();
      _forgetTemporarySearchFilters();
    }
  }

  void _forgetTemporarySearchFilters() {
    _searchFiltersBeforeOverride = null;
    _searchFiltersSuspended = false;
    _searchExpungedOnly = false;
  }

  @override
  Future<void> applySearchFilters(SearchConfig searchConfig) async {
    // The narrow input may already contain an unsubmitted draft. Compare with the results on screen.
    final submitted = UIConfig.isMacOS && state.hasSearched && state.redirectUrl == null ? _gallerySearch?.config ?? _nonGallerySearchSource?.config : null;
    if (submitted?.isSameQueryAs(searchConfig) == true) {
      _forgetTemporarySearchFilters();
      state.searchConfig = searchConfig;
      if (state.bodyType == SearchPageBodyType.suggestionAndHistory) {
        state.searchFieldFocusNode.unfocus();
        toggleBodyType();
      } else {
        updateSafely();
      }
      return;
    }
    final wasTemporary = hasTemporarySearchFilters;
    if (!wasTemporary && submitted == null) {
      return super.applySearchFilters(searchConfig);
    }
    _forgetTemporarySearchFilters();
    state.searchConfig = searchConfig;
    await Future.wait([
      refreshAfterSearchFilterChange(recordHistory: true),
      if (!wasTemporary && useSearchConfig) saveSearchConfig(searchConfig),
    ]);
  }

  @protected
  Future<void> refreshAfterSearchFilterChange({required bool recordHistory}) {
    state.searchFieldFocusNode.unfocus();
    return refreshSearchResults(recordHistory: recordHistory, keepSearchSite: true, replaceSearch: true);
  }

  bool get waitingForResumeScroll => _resumeIntent != null && !_resumeScrollStarted;

  bool get waitingForSearchScroll => waitingForResumeScroll || _waitingForPageScroll;

  void userScrolledResults(bool forward) {
    if (_pageMove == null && !waitingForSearchScroll) {
      return;
    }
    // A late cursor reply may extend the list, but the reader now owns its position.
    _pageMove = null;
    if (forward) {
      startResultScroll();
    }
  }

  void startResultScroll() {
    if (_pageMove == null && (_waitingForPageScroll || (waitingForResumeScroll && _searchResumeResult.value != null))) {
      _waitingForPageScroll = false;
      _resumeScrollStarted = true;
      // A short page may already have its last card in the cache.
      updateSafely([bodyId]);
      final scroll = state.scrollController;
      if (scroll.positions.length == 1 && scroll.position.extentAfter <= 1) {
        final load = autoLoadSearchPage;
        if (load != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => load());
        }
      }
    }
  }

  VoidCallback? get autoLoadSearchPage {
    final cursor = state.nextGid;
    if (waitingForSearchScroll || cursor == null || state.loadingState != LoadingState.idle) {
      return null;
    }
    final generation = resultGeneration;
    return () {
      // A callback scheduled by the old last card can run after a menu selection.
      if (acceptsResultGeneration(generation) && !waitingForSearchScroll && state.nextGid == cursor && state.loadingState == LoadingState.idle) {
        loadMore();
      }
    };
  }

  /// Capture the row when the menu opens. Its logical position survives prepends.
  /// An empty site page can still advertise a cursor. It has no gallery anchor.
  SearchPageAnchor? get visiblePageAnchor {
    if (!_canNavigateSearch) {
      return null;
    }
    if (!_gallerySearch!.hasLoadedPages) {
      if ((state.nextGid == null && state.prevGid == null) || (state.loadingState == LoadingState.error && !_waitingForPageScroll)) {
        return null;
      }
      return (generation: resultGeneration, position: state.firstGalleryIndex, gallery: null);
    }
    if (state.scrollController.positions.length != 1) {
      return null;
    }
    final viewport = state.galleryViewport;
    final landing = _pageLanding;
    final position = state.scrollController.position;
    if (!position.hasPixels || !position.hasContentDimensions) {
      return null;
    }
    // At the end of a short page (or in a masonry row), a preceding card
    // can still peek into view even after aligning the requested page.
    if (landing != null &&
        (landing.offset.clamp(position.minScrollExtent, position.maxScrollExtent) - position.pixels).abs() < .01 &&
        _validPageAnchor(landing.anchor) &&
        viewport.visibleGalleries.contains(landing.anchor.gallery)) {
      return landing.anchor;
    }
    final row = viewport.firstVisibleRow;
    return row == null ? null : (generation: resultGeneration, position: state.firstGalleryIndex + row.index, gallery: row.gallery);
  }

  bool _validPageAnchor(SearchPageAnchor anchor) {
    if (!acceptsResultGeneration(anchor.generation)) {
      return false;
    }
    final gallery = anchor.gallery;
    return gallery == null ? _gallerySearch?.hasLoadedPages == false : isLoadedGalleryAt(anchor.position, gallery);
  }

  bool canMoveSearchPage(SearchPageAnchor? anchor, {required bool forward}) {
    if (anchor == null || _pageMove != null || state.loadingState == LoadingState.loading || !_canNavigateSearch || !_validPageAnchor(anchor)) {
      return false;
    }
    return _gallerySearch!.pageAt(anchor.position, offset: forward ? 1 : -1) != null || (forward ? state.nextGid : state.prevGid) != null;
  }

  /// Reveal the first displayed row of the neighboring batch. An unloaded
  /// neighbor costs exactly one site cursor request, even if it adds no rows.
  Future<void> moveSearchPage(SearchPageAnchor anchor, {required bool forward, required bool Function() isActive}) async {
    if (!isActive() || !canMoveSearchPage(anchor, forward: forward)) {
      return;
    }
    final search = _gallerySearch!;
    LoadedGalleryPage? neighbor() => anchor.gallery == null ? search.firstLoadedPage : search.pageAt(anchor.position, offset: forward ? 1 : -1);
    final operation = _pageMove = Object();
    _waitingForPageScroll = true;
    _resumeScrollStarted = true;
    bool current() => _pageMove == operation &&
        identical(search, _gallerySearch) &&
        acceptsResultGeneration(anchor.generation) &&
        (anchor.gallery == null || isLoadedGalleryAt(anchor.position, anchor.gallery!)) &&
        isActive();
    try {
      var adjacent = neighbor();
      if (adjacent == null) {
        if (forward) {
          await loadMore();
        } else {
          await loadBefore();
        }
        adjacent = neighbor();
      }
      if (adjacent == null || !current()) {
        return;
      }
      final position = adjacent.firstVisible;
      final gallery = state.galleries[position - state.firstGalleryIndex];
      bool targetIsCurrent() => current() && isLoadedGalleryAt(position, gallery);
      // The new sliver delegate and its childCount must be mounted before seeking.
      await WidgetsBinding.instance.endOfFrame;
      if (!targetIsCurrent()) {
        return;
      }
      final landed = await state.galleryViewport.reveal(gallery, index: position - state.firstGalleryIndex, isCurrent: targetIsCurrent);
      if (landed && targetIsCurrent() && state.scrollController.hasClients) {
        _pageLanding = (anchor: (generation: anchor.generation, position: position, gallery: gallery), offset: state.scrollController.offset);
      }
    } finally {
      if (_pageMove == operation) {
        _pageMove = null;
      }
    }
  }

  @override
  int replaceGalleryResultSource() {
    _pageMove = null;
    _pageLanding = null;
    _waitingForPageScroll = false;
    return super.replaceGalleryResultSource();
  }

  /// The desktop workspace also coalesces duplicate addresses inside one response.
  @protected
  bool get deduplicateWithinSearchPage => false;

  List<Gallery> _distinctSearchGalleries(List<Gallery> galleries) {
    if (state.galleries.isEmpty && !deduplicateWithinSearchPage) {
      return galleries;
    }
    final seen = {for (final gallery in state.galleries) gallery.galleryUrl.url};
    return deduplicateWithinSearchPage
        ? galleries.where((gallery) => seen.add(gallery.galleryUrl.url)).toList()
        : galleries.where((gallery) => !seen.contains(gallery.galleryUrl.url)).toList();
  }

  @override
  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) {
    if (UIConfig.isMacOS && isGalleryQuery && cleanDuplicate) {
      return super.postHandleNewGalleries(_distinctSearchGalleries(galleries), cleanDuplicate: false);
    }
    return super.postHandleNewGalleries(galleries, cleanDuplicate: cleanDuplicate);
  }

  Future<void> returnToResumeQuery() async {
    final intent = _resumeIntent;
    if (intent != null && _canRepeatResume(intent)) {
      await _requestSearchResume(intent.position, fromStart: true);
    }
  }

  @protected
  bool get hasSearchResumeTarget => _resumeIntent != null;

  bool get _hasFailedSearchResume =>
      state.loadingState == LoadingState.error && _searchResumeResult.value?.outcome == SearchResumeOutcome.unavailable;

  @protected
  bool get shouldRetrySearchResume => _hasFailedSearchResume || _searchResumeResult.value?.outcome == SearchResumeOutcome.noVisibleResults;

  DateTime? get searchResumeRetryAfter {
    final intent = _resumeIntent;
    return intent == null ? null : ehRequest.searchResumeCooldownUntil(intent.position.site);
  }

  @protected
  bool get searchUsesCurrentSite =>
      (_gallerySearch == null || _gallerySearch!.site == SearchResumeSite.current) &&
      (!_keepNonGallerySearchSource || _nonGallerySearchSource?.url == state.searchConfig.toPath());

  bool get _canNavigateSearch =>
      UIConfig.isMacOS &&
      acceptsGalleryPage &&
      isGalleryQuery &&
      state.bodyType == SearchPageBodyType.galleries &&
      state.refreshState != LoadingState.loading &&
      _gallerySearch != null;

  bool get canSaveSearchResumePosition => _canNavigateSearch && state.galleries.isNotEmpty && _gallerySearch!.hasLoadedPages;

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

  Future<void> restoreSearchResumePosition(SearchResumePosition position) => _requestSearchResume(position, fromStart: false);

  @protected
  bool get isSearchResumeTabActive => true;

  bool get _canUseResumePane => _resumePaneVisible && isSearchResumeTabActive;

  @protected
  Future<void> openInitialSearchResume(SearchResumePosition position, int? siteRevision) async {
    if (!_resumePaneHasDeparted && (siteRevision == null || ehSetting.siteRevision == siteRevision)) {
      await restoreSearchResumePosition(position);
    }
  }

  void setSearchResumePaneVisible(bool visible) {
    if (_resumePaneVisible != visible) {
      _resumePaneVisible = visible;
      if (!visible) {
        leaveSearchResumePane();
      }
    }
  }

  void leaveSearchResumePane() {
    clearMacosTagSuggestions();
    _resumePaneHasDeparted = true;
    if (_pendingResume != null) {
      _cancelSearchResume();
    }
  }

  void _cancelSearchResume() {
    final interrupted = _pendingResume != null || shouldRetrySearchResume;
    _forgetSearchResume();
    if (interrupted) {
      state.loadingState = LoadingState.idle;
      if (state.galleries.isEmpty) {
        clearGalleryResults();
        _gallerySearch = null;
        state.hasSearched = false;
      } else {
        replaceGalleryResultSource();
      }
      updateSafelyInNextFrame();
    }
  }

  Future<void> _requestSearchResume(SearchResumePosition position, {required bool fromStart}) async {
    if (!UIConfig.isMacOS || isClosed || !_canUseResumePane) {
      return;
    }
    final operation = _pendingResume = Object();
    final intent = _resumeIntent = (position: position, fromStart: fromStart, siteRevision: ehSetting.siteRevision);
    _resumeSiteWatcher ??= ever(ehSetting.site, (_) {
      final current = _resumeIntent;
      if (current != null && current.siteRevision != ehSetting.siteRevision) {
        _cancelSearchResume();
      }
    });
    bool active() => !isClosed && identical(_pendingResume, operation) && _canUseResumePane && ehSetting.siteRevision == intent.siteRevision;
    try {
      if (!state.searchConfigInitCompleter.isCompleted) {
        await state.searchConfigInitCompleter.future;
      }
      if (active()) {
        await scheduleSearchResume(
          position,
          isActive: active,
          load: () async {
            if (active() && acceptsGalleryPage) {
              await _loadSearchResume(intent, active);
            }
          },
        );
      }
    } finally {
      if (identical(_pendingResume, operation)) {
        _pendingResume = null;
      }
    }
  }

  @protected
  Future<void> scheduleSearchResume(SearchResumePosition position, {required bool Function() isActive, required Future<void> Function() load}) => load();

  bool _canRepeatResume(_SearchResumeIntent intent) =>
      _pendingResume == null &&
      acceptsGalleryPage &&
      _canUseResumePane &&
      state.bodyType == SearchPageBodyType.galleries &&
      intent.siteRevision == ehSetting.siteRevision &&
      (_gallerySearch?.config.isSameQueryAs(state.searchConfig) ?? false);

  Future<void> retrySearchResume() {
    final intent = _resumeIntent;
    return intent == null || !_canRepeatResume(intent)
        ? Future.value()
        : _requestSearchResume(intent.position, fromStart: intent.fromStart);
  }

  Future<void> _loadSearchResume(_SearchResumeIntent intent, bool Function() isActive) async {
    final position = intent.position;
    state.searchFieldFocusNode.unfocus();
    _forgetTemporarySearchFilters();
    _keepNonGallerySearchSource = false;
    _nonGallerySearchSource = null;
    state.searchConfig = position.config;
    state.shownResumeLocation = null;
    _resumeScrollStarted = false;
    _searchResumeResult.value = null;
    _prepareSearchResults(recordHistory: false);
    final search = _gallerySearch = GallerySearchResults(state.searchConfig, position.site);
    bool currentQuery() =>
        isActive() && isGalleryQuery && identical(search, _gallerySearch) && state.bodyType == SearchPageBodyType.galleries &&
        search.config.isSameQueryAs(state.searchConfig);

    SearchResumeResult? outcome;
    StreamSubscription<GalleryBlockFilter>? rules;
    GalleryBlockFilter? filter;
    final rulesReady = Completer<void>();
    final loading = loadGalleryPageReplacingResults(() async {
      final generation = resultGeneration;
      bool current() => currentQuery() && acceptsResultGeneration(generation);
      void checkCurrent() {
        if (!current()) {
          throw StateError('Search is no longer active');
        }
      }

      Future<List<Gallery>> visibleGalleries(List<Gallery> rows) async {
        checkCurrent();
        if (rows.isEmpty) {
          return const [];
        }
        final unique = _distinctSearchGalleries(rows);
        await tagTranslationService.translateTagsInBatchIfNeeded(unique.expand((row) => row.tags.values).expand((tags) => tags));
        checkCurrent();
        // Reuse the same rule snapshot across pages. Drift refreshes it if rules are edited during the request.
        rules ??= localBlockRuleService.watchGalleryRules().listen((updated) {
          filter = updated;
          if (!rulesReady.isCompleted) {
            rulesReady.complete();
          }
        }, onError: (Object error, StackTrace stack) {
          filter = null;
          if (!rulesReady.isCompleted) {
            rulesReady.complete();
          }
        });
        await rulesReady.future;
        checkCurrent();
        final applyRules = filter;
        if (applyRules == null) {
          throw StateError('Could not load gallery blocking rules');
        }
        return applyRules(unique);
      }

      var firstRequest = true;
      final page = await search.resume(position, (request) {
        checkCurrent();
        final allowAfterCooldown = firstRequest;
        firstRequest = false;
        return ehRequest.requestSearchResumePage(
          site: search.site,
          config: search.config,
          page: request,
          isCurrent: current,
          allowAfterCooldown: allowAfterCooldown,
        );
      }, fromStart: intent.fromStart, visibleGalleries: visibleGalleries);
      checkCurrent();
      outcome = page.result;
      preloadGalleryCoversIfEnabled(page.galleries);
      return (page.page, page.galleries);
    }, reportFailure: false, isCurrent: currentQuery);
    final generation = resultGeneration;
    try {
      await loading;
    } finally {
      await rules?.cancel();
    }
    if (!acceptsResultGeneration(generation)) {
      return;
    }
    if (!currentQuery()) {
      if (isActive()) {
        _cancelSearchResume();
      }
      return;
    }
    if (state.loadingState == LoadingState.error) {
      _searchResumeResult.value = (outcome: SearchResumeOutcome.unavailable, gallery: null);
    } else if (intent.fromStart && state.galleries.isNotEmpty) {
      _forgetSearchResume();
    } else {
      _searchResumeResult.value = outcome;
      if (outcome?.outcome == SearchResumeOutcome.noVisibleResults) {
        state.loadingState = LoadingState.noData;
        updateSafely([bodyId, loadingStateId]);
      }
    }
  }

  void _forgetSearchResume() {
    _resumeIntent = null;
    _pendingResume = null;
    state.shownResumeLocation = null;
    _searchResumeResult.value = null;
  }

  @override
  Future<void> loadMore({bool checkLoadingState = true}) {
    if (checkLoadingState && shouldRetrySearchResume) {
      return retrySearchResume();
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
      added: added,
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
    _pendingResume = null;
    _resumeSiteWatcher?.dispose();
    _macosTagSuggestions?.dispose();
    state.searchFieldFocusNode.dispose();
    state.searchInputController?.dispose();
    suggestDebouncing.close();
    recordDebouncing.close();
    _searchResumeResult.dispose();
  }

  @override
  Future<void> handleClearAndRefresh() async {
    state.searchFieldFocusNode.unfocus();
    return refreshSearchResults(keepSearchSite: hasTemporarySearchFilters);
  }

  @protected
  Future<void> refreshSearchResults({
    bool recordHistory = true,
    SearchResumeSite? searchSite,
    bool keepSearchSite = false,
    bool reuseLastGid = false,
    bool replaceSearch = false,
  }) {
    final wasResuming = hasSearchResumeTarget;
    _forgetSearchResume();
    _prepareSearchResults(recordHistory: recordHistory);

    if (replaceSearch) {
      state.loadingState = LoadingState.idle;
    }
    if (UIConfig.isMacOS && isGalleryQuery) {
      _keepNonGallerySearchSource = false;
      _nonGallerySearchSource = null;
      final previous = _gallerySearch;
      final site = searchSite ?? (keepSearchSite ? previous?.site : null) ?? SearchResumeSite.current;
      final loading = state.loadingState == LoadingState.loading;
      // The base refresh coalesces an identical in-flight query. Retain its own result source.
      if (wasResuming || !loading || previous == null || previous.site != site || !previous.config.isSameQueryAs(state.searchConfig)) {
        _gallerySearch = GallerySearchResults(state.searchConfig, site, lastGid: reuseLastGid ? previous?.lastGid : null);
      }
      if (loading && (wasResuming || (previous != null && previous.site != site))) {
        state.loadingState = LoadingState.idle;
      }
    } else {
      _gallerySearch = null;
      _keepNonGallerySearchSource = keepSearchSite;
      if (!keepSearchSite) {
        _nonGallerySearchSource = null;
      }
    }
    return super.handleClearAndRefresh();
  }

  void _prepareSearchResults({required bool recordHistory}) {
    clearMacosTagSuggestions();
    state.searchConfig.commitTagConditions();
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
    endTemporarySearchFiltersForReplacement();
    _gallerySearch = null;

    state.hasSearched = true;

    if (state.bodyType == SearchPageBodyType.suggestionAndHistory) {
      toggleBodyType();
    }

    final generation = replaceGalleryResultSource();
    _fileLookupGeneration = generation;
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
    } finally {
      if (_fileLookupGeneration == generation) {
        _fileLookupGeneration = null;
      }
    }

    log.info('Get redirect url success:${state.redirectUrl}');
    return loadMore(checkLoadingState: false);
  }

  Future<void> onInputChanged(String text) async {
    if (UIConfig.isMacOS) {
      syncMacosSearchSuggestions(allowSiteFallback: true);
    }
    if (!state.searchConfigInitCompleter.isCompleted) {
      await state.searchConfigInitCompleter.future;
      if (isClosed || (state.searchInputController != null && state.searchInputController!.text != text)) {
        return;
      }
    }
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

    final wasLink = state.inputGalleryUrl != null || state.inputGalleryImagePageUrl != null;
    state.inputGalleryUrl = null;
    state.inputGalleryImagePageUrl = null;
    if (UIConfig.isMacOS && wasLink) {
      updateSafely([suggestionBodyId]);
    }
    if (_macosTagSuggestions == null) {
      waitAndSearchTags();
    }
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
    final keyword = state.searchConfig.keyword;
    bool editing() => state.bodyType == SearchPageBodyType.suggestionAndHistory && state.searchFieldFocusNode.hasFocus;
    if (keyword == null || keyword.isEmpty || _macosTagSuggestions != null || (UIConfig.isMacOS && !editing())) {
      return;
    }

    final matches = await fetchTagSuggestions(keyword);
    if (isClosed || _macosTagSuggestions != null || (UIConfig.isMacOS && (!editing() || state.searchConfig.keyword != keyword))) {
      return;
    }
    state.suggestions = matches;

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
      _gallerySearch = GallerySearchResults(state.searchConfig, hasTemporarySearchFilters ? search.site : SearchResumeSite.current);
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
    if (!UIConfig.isMacOS) {
      return super.getGalleryPage(prevGid: prevGid, nextGid: nextGid, seek: seek);
    }

    final generation = resultGeneration;
    await state.searchConfigInitCompleter.future;
    if (!acceptsResultGeneration(generation)) {
      throw StateError('Search is no longer active');
    }
    if (!isGalleryQuery) {
      final config = state.searchConfig;
      final path = config.toPath();
      final previous = _nonGallerySearchSource;
      final url = _keepNonGallerySearchSource && previous?.config.searchType == config.searchType ? previous!.url : path;
      if (previous == null || (prevGid == null && nextGid == null && seek == null)) {
        _nonGallerySearchSource = (config: config.copyWith(), url: url);
      }
      return getGalleryPageForConfig(config, url: url == path ? null : url, prevGid: prevGid, nextGid: nextGid, seek: seek);
    }
    final search = _gallerySearch ??= GallerySearchResults(state.searchConfig, SearchResumeSite.current);
    // A signed-out redirect is retryable. It must not clear the user's cursor
    // as if a requested neighboring page had returned an empty final result.
    final parser = _pageMove == null ? null : EHSpiderParser.searchCursorPage2GalleryPageInfo;
    return search.fetchPage(_sitePageFetcher(search, generation, parser: parser), prevGid: prevGid, nextGid: nextGid, seek: seek);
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
  DetailsSearchSource? detailsSearchSource(Gallery gallery) {
    // Snapshot the query that produced the cards, even when the editor has another draft.
    final search = _gallerySearch;
    if (search != null) {
      return (config: search.config.copyWith(), site: search.site);
    }
    final source = _nonGallerySearchSource;
    if (state.redirectUrl != null || source == null) {
      return null;
    }
    final site = Uri.parse(source.url).host == Uri.parse(SearchResumeSite.ex.indexUrl).host ? SearchResumeSite.ex : SearchResumeSite.eh;
    return (config: source.config.copyWith(), site: site);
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
      if (UIConfig.isMacOS) {
        clearMacosTagSuggestions();
        state.inputGalleryUrl = null;
        state.inputGalleryImagePageUrl = null;
        updateSafely([suggestionBodyId]);
      }
    }
    update([searchFieldId]);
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
    if (state.bodyType == SearchPageBodyType.suggestionAndHistory) {
      clearMacosTagSuggestions();
    }
    state.bodyType = (state.bodyType == SearchPageBodyType.galleries ? SearchPageBodyType.suggestionAndHistory : SearchPageBodyType.galleries);
    if (state.bodyType == SearchPageBodyType.suggestionAndHistory) {
      if (_pendingResume != null) {
        leaveSearchResumePane();
      }
      syncMacosSearchSuggestions();
    }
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
