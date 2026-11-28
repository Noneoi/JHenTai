import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/active_search_filter.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_tab_state.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';

import '../../../enum/config_enum.dart';
import '../../../model/gallery.dart';
import '../../../model/gallery_page.dart';
import '../../../model/search_config.dart';
import '../../../service/local_config_service.dart';
import '../../../setting/preference_setting.dart';
import '../../../widget/eh_search_config_dialog.dart';
import '../../../widget/loading_state_indicator.dart';
import '../../base/base_page_logic.dart';
import '../mixin/search_page_logic_mixin.dart';
import '../mixin/search_page_state_mixin.dart';

bool get usesMacosSearchWorkspace => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

class DesktopSearchPageTabLogic extends BasePageLogic with SearchPageLogicMixin {
  final NewSearchArgument newSearchArgument;
  final bool loadImmediately;

  @override
  final DesktopSearchPageTabState state = DesktopSearchPageTabState();

  late final draftController = TextEditingController(text: newSearchArgument.rewriteSearchConfig?.keyword ?? newSearchArgument.keyword ?? '');
  final suggestionsOpen = ValueNotifier(false);
  String? savedSearchName;
  late final Future<void> initialQueryReady = _initializeQuery();
  late SearchConfig? _openingConfig = newSearchArgument.rewriteSearchConfig;
  bool _initialQueryApplied = false;
  DateTime? _selectedDate;
  ({DateTime date, String? prevGid, String? nextGid})? _failedDateJump;
  bool _searchingByImage = false;
  bool _imageQuery = false;
  String? _galleryQueryUrl;
  String? _galleryLastGid;
  Future<void>? _pendingImageSearch;
  Future<void>? _resultRequest;
  int _queryRevision = 0;
  int _activeRevision = 0;

  DesktopSearchPageTabLogic(this.newSearchArgument, this.loadImmediately, {this.savedSearchName}) {
    if (usesMacosSearchWorkspace) {
      state.bodyType = SearchPageBodyType.galleries;
    }
  }

  @override
  Future<void> onReady() => initialQueryReady;

  Future<void> _initializeQuery() async {
    await state.searchConfigInitCompleter.future;
    if (isClosed) {
      return;
    }

    String? keyword = newSearchArgument.keyword;
    SearchBehaviour searchBehaviour = newSearchArgument.keywordSearchBehaviour ?? preferenceSetting.searchBehaviour.value;
    SearchConfig? rewriteSearchConfig = _openingConfig;

    if (rewriteSearchConfig != null) {
      state.searchConfig = rewriteSearchConfig.copyWith();
    } else if (searchBehaviour == SearchBehaviour.inheritAll) {
      state.searchConfig.keyword = keyword;
    } else if (searchBehaviour == SearchBehaviour.inheritPartially) {
      state.searchConfig.keyword = keyword;
      state.searchConfig.language = null;
      state.searchConfig.enableAllCategories();
    } else if (searchBehaviour == SearchBehaviour.none) {
      state.searchConfig = SearchConfig(keyword: keyword);
    }
    if (usesMacosSearchWorkspace && rewriteSearchConfig == null) {
      state.searchConfig.publishDateOrder = PublishDateOrder.newestFirst;
    }

    _initialQueryApplied = true;
    _openingConfig = null;
    if (loadImmediately) {
      unawaited(usesMacosSearchWorkspace ? _refreshCommittedSearch() : handleClearAndRefresh());
    } else if (usesMacosSearchWorkspace) {
      updateSafely();
    }
  }

  bool get isImageQuery => _imageQuery;

  bool get _isGalleryQuery => !_imageQuery && state.redirectUrl == null && state.searchConfig.searchType == SearchType.gallery;

  bool get canChoosePublishDateOrder => usesMacosSearchWorkspace && state.hasSearched && _isGalleryQuery;

  @override
  bool get acceptsGalleryPage => super.acceptsGalleryPage && _activeRevision == _queryRevision;

  bool get hasComposingDraft {
    final value = draftController.value;
    return value.isComposingRangeValid && !value.composing.isCollapsed;
  }

  bool canReuseFor(SearchConfig config) {
    // A second click can arrive before a newly created saved tab is mounted.
    final query = _initialQueryApplied ? state.searchConfig : _openingConfig;
    return (_initialQueryApplied ? state.hasSearched : loadImmediately) &&
        _selectedDate == null &&
        !_searchingByImage &&
        !_imageQuery &&
        state.redirectUrl == null &&
        query != null &&
        (_galleryQueryUrl == null || _galleryQueryUrl == config.toPath()) &&
        !hasComposingDraft &&
        draftController.text == (query.keyword ?? '') &&
        query.isSameQueryAs(config);
  }

  void restoreSavedSearch(String name, SearchConfig snapshot) {
    savedSearchName = name;
    if (!_initialQueryApplied) {
      _openingConfig = snapshot;
    }
    state.searchConfig = snapshot;
    setDraft(snapshot.keyword ?? '');
    updateSafely();
  }

  void setDraft(String text) {
    if (isClosed || draftController.text == text) {
      return;
    }
    draftController.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }

  void dismissSuggestions() {
    if (isClosed) {
      return;
    }
    suggestionsOpen.value = false;
    state.searchFieldFocusNode.unfocus();
  }

  Future<void> submitDraft() async {
    if (hasComposingDraft) {
      return;
    }
    final keyword = draftController.text.trim();
    setDraft(keyword);
    dismissSuggestions();
    await initialQueryReady;
    if (isClosed) {
      return;
    }
    final config = state.searchConfig.copyWith(keyword: keyword);
    if (_resultRequest != null && canReuseFor(config)) {
      return;
    }
    _replaceQuery(config);
    await _refreshCommittedSearch();
  }

  void _replaceQuery(SearchConfig config) {
    if (!state.searchConfig.isSameQueryAs(config) || state.redirectUrl != null) {
      savedSearchName = null;
    }
    state.searchConfig = config;
  }

  Future<void> searchFromLink({String? keyword, SearchConfig? config}) async {
    dismissSuggestions();
    final previousDraft = draftController.value;
    await initialQueryReady;
    if (isClosed) {
      return;
    }
    final behaviour = preferenceSetting.searchBehaviour.value;
    final next = config?.copyWith() ??
        (behaviour == SearchBehaviour.none
            ? SearchConfig(keyword: keyword, publishDateOrder: state.searchConfig.publishDateOrder)
            : state.searchConfig.copyWith(keyword: keyword));
    if (config == null && behaviour == SearchBehaviour.inheritPartially) {
      next.tags?.clear();
      next.language = null;
      next.enableAllCategories();
    }
    _replaceQuery(next);
    if (draftController.value == previousDraft) {
      setDraft(next.keyword ?? '');
    }
    await _refreshCommittedSearch();
  }

  @override
  Future<void> handleTapFilterButton([EHSearchConfigDialogType searchConfigDialogType = EHSearchConfigDialogType.filter]) async {
    if (!usesMacosSearchWorkspace) {
      return super.handleTapFilterButton(searchConfigDialogType);
    }
    dismissSuggestions();
    await initialQueryReady;
    if (isClosed) {
      return;
    }
    final original = state.searchConfig;
    final result = await Get.dialog<Map<String, dynamic>>(EHSearchConfigDialog(searchConfig: original, type: searchConfigDialogType));
    if (result == null || isClosed || !identical(original, state.searchConfig)) {
      return;
    }
    final updated = result['searchConfig'] as SearchConfig;
    if (original.keyword != updated.keyword || draftController.text == (original.keyword ?? '')) {
      setDraft(updated.keyword ?? '');
    }
    await _applyFilters(updated);
  }

  Future<void> removeFilter(ActiveSearchFilter filter, SearchConfig displayedQuery) async {
    if (isClosed || !identical(displayedQuery, state.searchConfig)) {
      return;
    }
    dismissSuggestions();
    final updated = displayedQuery.copyWith();
    filter.removeFrom(updated);
    await _applyFilters(updated);
  }

  Future<void> _applyFilters(SearchConfig updated) async {
    _replaceQuery(updated);
    await Future.wait([_refreshCommittedSearch(), saveSearchConfig(updated)]);
  }

  Future<void> changePublishDateOrder(PublishDateOrder order) async {
    if (isClosed || !canChoosePublishDateOrder || state.searchConfig.publishDateOrder == order) {
      return;
    }
    _replaceQuery(state.searchConfig.copyWith(publishDateOrder: order));
    await _refreshCommittedSearch(orderOnly: true);
  }

  // The base gallery loader shares cursors and a result list. Finish an outstanding
  // page before refreshing it, and coalesce rapid edits to the latest query.
  Future<void> _afterCurrentRequest(Future<void> Function() action, {bool clearResults = false}) async {
    final revision = ++_queryRevision;
    _failedDateJump = null;
    final pending = _resultRequest;
    if (pending != null) {
      if (clearResults) {
        clearGalleryResults();
        state.loadingState = LoadingState.loading;
      }
      updateSafely();
      await pending;
    }
    if (!isClosed && revision == _queryRevision) {
      _activeRevision = revision;
      if (pending != null) {
        state.loadingState = LoadingState.idle;
        state.refreshState = LoadingState.idle;
      }
      await _track(action());
    }
  }

  Future<void> _track(Future<void> request) {
    // The image lookup owns the queue until its redirected page has also finished.
    if (_resultRequest != null) {
      return request;
    }
    _resultRequest = request;
    return request.whenComplete(() {
      if (identical(_resultRequest, request)) {
        _resultRequest = null;
      }
    });
  }

  @override
  Future<void> handleClearAndRefresh() {
    if (!usesMacosSearchWorkspace) {
      return super.handleClearAndRefresh();
    }
    dismissSuggestions();
    return _refreshCommittedSearch();
  }

  Future<void> _refreshCommittedSearch({bool orderOnly = false}) {
    _selectedDate = null;
    _imageQuery = false;
    state.redirectUrl = null;
    if (!orderOnly) {
      _galleryQueryUrl = _isGalleryQuery ? state.searchConfig.toPath() : null;
      _galleryLastGid = null;
    }
    return _afterCurrentRequest(() => refreshSearchResults(recordHistory: !orderOnly), clearResults: true);
  }

  @override
  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek}) async {
    if (!usesMacosSearchWorkspace) {
      return super.getGalleryPage(prevGid: prevGid, nextGid: nextGid, seek: seek);
    }
    final revision = _queryRevision;

    void checkActive() {
      if (!acceptsGalleryPage || revision != _queryRevision) {
        throw StateError('Search is no longer active');
      }
    }

    await state.searchConfigInitCompleter.future;
    checkActive();
    if (!_isGalleryQuery) {
      return super.getGalleryPage(prevGid: prevGid, nextGid: nextGid, seek: seek);
    }

    // Last and subsequent cursors belong to the site that served this query.
    final query = state.searchConfig.copyWith();
    final site = _galleryQueryUrl ??= query.toPath();
    return fetchGalleryPageInPublishOrder(
      order: query.publishDateOrder,
      prevGid: prevGid,
      nextGid: nextGid,
      lastGid: _galleryLastGid,
      seek: seek,
      fetchPage: ({prevGid, nextGid, seek}) async {
        checkActive();
        final page = await getGalleryPageForConfig(query, url: site == query.toPath() ? null : site, prevGid: prevGid, nextGid: nextGid, seek: seek);
        checkActive();
        if (prevGid == null && nextGid == null && seek == null) {
          _galleryLastGid = page.lastGid;
        }
        return page;
      },
    );
  }

  @override
  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) {
    if (usesMacosSearchWorkspace && _isGalleryQuery && cleanDuplicate) {
      // Adjacent pages can overlap as the site's results change between requests.
      final seen = state.galleries.map((gallery) => gallery.galleryUrl.url).toSet();
      final unique = galleries.where((gallery) => seen.add(gallery.galleryUrl.url)).toList();
      return super.postHandleNewGalleries(unique, cleanDuplicate: false);
    }
    return super.postHandleNewGalleries(galleries, cleanDuplicate: cleanDuplicate);
  }

  @override
  Future<void> loadMore({bool checkLoadingState = true}) {
    if (!usesMacosSearchWorkspace) {
      return super.loadMore(checkLoadingState: checkLoadingState);
    }
    if (!acceptsGalleryPage || (checkLoadingState && (_resultRequest != null || state.loadingState == LoadingState.noMore))) {
      return Future.value();
    }
    final retry = _failedDateJump;
    if (checkLoadingState && retry != null && state.loadingState == LoadingState.error) {
      state.prevGid = retry.prevGid;
      state.nextGid = retry.nextGid;
      return jumpPage(retry.date);
    }
    return _track(super.loadMore(checkLoadingState: checkLoadingState));
  }

  @override
  Future<void> handleRefresh({String? updateId}) => _loadWhenIdle(() => super.handleRefresh(updateId: updateId));

  @override
  Future<void> loadBefore() => _loadWhenIdle(super.loadBefore);

  Future<void> _loadWhenIdle(Future<void> Function() load) {
    if (!usesMacosSearchWorkspace) {
      return load();
    }
    if (_resultRequest != null || !acceptsGalleryPage) {
      return Future.value();
    }
    _failedDateJump = null;
    return _track(load());
  }

  @override
  Future<void> jumpPage(DateTime dateTime) async {
    if (!usesMacosSearchWorkspace) {
      return super.jumpPage(dateTime);
    }
    await initialQueryReady;
    if (isClosed) {
      return;
    }
    _selectedDate = dateTime;
    final imageSearch = _pendingImageSearch;
    if (_imageQuery && state.redirectUrl == null && imageSearch != null) {
      // Seeking image results needs the URL from the upload that is still running.
      final revision = _queryRevision;
      await imageSearch;
      if (isClosed || revision != _queryRevision || _selectedDate != dateTime || state.redirectUrl == null) {
        return;
      }
    }
    return _afterCurrentRequest(() async {
      final jump = (date: dateTime, prevGid: state.prevGid, nextGid: state.nextGid);
      await super.jumpPage(dateTime);
      if (acceptsGalleryPage && state.loadingState == LoadingState.error) {
        _failedDateJump = jump;
      }
    });
  }

  @override
  Future<void> handleFileSearch() async {
    if (!usesMacosSearchWorkspace) {
      return super.handleFileSearch();
    }
    if (_searchingByImage) {
      return;
    }
    _searchingByImage = true;
    try {
      await super.handleFileSearch();
    } finally {
      _searchingByImage = false;
    }
  }

  @override
  Future<void> searchFile(PlatformFile file) async {
    if (!usesMacosSearchWorkspace) {
      return super.searchFile(file);
    }
    // The user can start a new draft while initialization or a previous request finishes.
    setDraft('');
    await initialQueryReady;
    if (isClosed) {
      return;
    }
    _imageQuery = true;
    _galleryQueryUrl = null;
    _galleryLastGid = null;
    _selectedDate = null;
    savedSearchName = null;
    // Image requests have their own URL. Keep only the order for a later text search.
    state.searchConfig = SearchConfig(publishDateOrder: state.searchConfig.publishDateOrder);
    state.redirectUrl = null;
    final imageSearch = _afterCurrentRequest(() async {
      await super.searchFile(file);
      if (acceptsGalleryPage && !state.hasSearched) {
        _imageQuery = false;
      }
    }, clearResults: true);
    _pendingImageSearch = imageSearch;
    try {
      await imageSearch;
    } finally {
      if (identical(_pendingImageSearch, imageSearch)) {
        _pendingImageSearch = null;
      }
    }
  }

  @override
  void onClose() {
    draftController.dispose();
    suggestionsOpen.dispose();
    state.suggestionBodyController.dispose();
    scroll2TopSettingWorker?.dispose();
    state.scrollController.dispose();
    super.onClose();
  }

  @override
  Future<void> saveSearchConfig(SearchConfig searchConfig) async {
    await localConfigService.write(
      configKey: ConfigEnum.searchConfig,
      subConfigKey: searchConfigKey,
      value: jsonEncode(searchConfig.copyWith(keyword: '', tags: [], publishDateOrder: PublishDateOrder.newestFirst)),
    );
  }
}
