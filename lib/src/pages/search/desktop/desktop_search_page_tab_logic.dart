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
import '../../../model/search_config.dart';
import '../../../model/search_resume_position.dart';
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

  late final draftController = TextEditingController(
    text: newSearchArgument.resumePosition?.config.keyword ?? newSearchArgument.rewriteSearchConfig?.keyword ?? newSearchArgument.keyword ?? '',
  );
  final suggestionsOpen = ValueNotifier(false);
  final workspaceFocus = FocusNode(skipTraversal: true);
  String? savedSearchName;
  late final Future<void> initialQueryReady = _initializeQuery();
  late SearchConfig? _openingConfig = newSearchArgument.resumePosition?.config ?? newSearchArgument.rewriteSearchConfig;
  bool _initialQueryApplied = false;
  DateTime? _selectedDate;
  ({DateTime date, String? prevGid, String? nextGid})? _failedDateJump;
  bool _searchingByImage = false;
  bool _imageQuery = false;
  bool _workspaceTabActive = true;
  Future<void>? _pendingImageSearch;
  Future<void>? _resultRequest;
  int _queryRevision = 0;
  int _activeRevision = 0;

  DesktopSearchPageTabLogic(this.newSearchArgument, this.loadImmediately, {this.savedSearchName}) {
    if (usesMacosSearchWorkspace) {
      state.bodyType = SearchPageBodyType.galleries;
      void suggestDraft() {
        if (suggestionsOpen.value) {
          macosTagSuggestions.setInput(draftController.value);
        }
      }

      draftController.addListener(suggestDraft);
      suggestionsOpen.addListener(() {
        if (suggestionsOpen.value) {
          suggestDraft();
        } else {
          clearMacosTagSuggestions();
        }
      });
    }
  }

  @override
  int get initialMacosTagSuggestionLimit => 3;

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
      final position = newSearchArgument.resumePosition;
      if (usesMacosSearchWorkspace) {
        unawaited(position == null
            ? _refreshCommittedSearch(searchSite: newSearchArgument.searchSite)
            : openInitialSearchResume(position, newSearchArgument.resumeSiteRevision));
      } else {
        unawaited(handleClearAndRefresh());
      }
    } else if (usesMacosSearchWorkspace) {
      updateSafely();
    }
  }

  bool get isImageQuery => _imageQuery;

  SearchConfig get quickSearchSnapshot {
    final config = state.searchConfig;
    final text = draftController.text;
    return config.copyWith(keyword: text == (config.keyword ?? '') ? config.keyword : text.trim());
  }

  @override
  bool get deduplicateWithinSearchPage => true;

  @override
  bool get isGalleryQuery => !_imageQuery && super.isGalleryQuery;

  bool get canChoosePublishDateOrder => usesMacosSearchWorkspace && state.hasSearched && isGalleryQuery;

  @override
  bool get acceptsGalleryPage => super.acceptsGalleryPage && _activeRevision == _queryRevision;

  @override
  bool get isSearchResumeTabActive => _workspaceTabActive;

  void setWorkspaceTabActive(bool active) {
    if (_workspaceTabActive != active) {
      _workspaceTabActive = active;
      if (!active) {
        leaveSearchResumePane();
      }
    }
  }

  bool get hasComposingDraft {
    final value = draftController.value;
    return value.isComposingRangeValid && !value.composing.isCollapsed;
  }

  bool canReuseFor(SearchConfig config) => !hasTemporarySearchFilters && _matchesSearch(config);

  bool _matchesSearch(SearchConfig config) {
    // A second click can arrive before a newly created saved tab is mounted.
    final query = _initialQueryApplied ? state.searchConfig : _openingConfig;
    return (_initialQueryApplied ? state.hasSearched : loadImmediately) &&
        _selectedDate == null &&
        !_searchingByImage &&
        !_imageQuery &&
        state.redirectUrl == null &&
        query != null &&
        (newSearchArgument.resumePosition == null || state.hasSearched) &&
        !hasSearchResumeTarget &&
        (hasTemporarySearchFilters || searchUsesCurrentSite) &&
        !hasComposingDraft &&
        draftController.text == (query.keyword ?? '') &&
        query.isSameQueryAs(config);
  }

  void restoreSavedSearch(String name, SearchConfig snapshot) {
    endTemporarySearchFiltersForReplacement();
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
    if (_resultRequest != null && _matchesSearch(config)) {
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
    endTemporarySearchFiltersForReplacement();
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
    final input = draftController.text;
    final draft = input == (original.keyword ?? '') ? original : original.copyWith(keyword: input);
    final result = await Get.dialog<Map<String, dynamic>>(EHSearchConfigDialog(searchConfig: draft, type: searchConfigDialogType, currentSearch: true));
    if (result == null || isClosed || !identical(original, state.searchConfig)) {
      return;
    }
    final updated = result['searchConfig'] as SearchConfig;
    if (draftController.text == input) {
      setDraft(updated.keyword ?? '');
    }
    await applySearchFilters(updated);
  }

  Future<void> removeFilter(ActiveSearchFilter filter, SearchConfig displayedQuery) async {
    if (isClosed || !identical(displayedQuery, state.searchConfig)) {
      return;
    }
    dismissSuggestions();
    if (filter.kind == SearchFilterKind.onlyExpunged && searchExpungedOnly) {
      return setSearchExpungedOnly(false);
    }
    final updated = displayedQuery.copyWith();
    filter.removeFrom(updated);
    await applySearchFilters(updated);
  }

  @override
  Future<void> applySearchFilters(SearchConfig searchConfig) {
    if (usesMacosSearchWorkspace) {
      _replaceQuery(searchConfig);
    }
    return super.applySearchFilters(searchConfig);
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
    leaveGallerySelection();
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

  @override
  Future<void> refreshAfterTemporarySearchFilters({required bool recordHistory}) {
    dismissSuggestions();
    return _refreshCommittedSearch(temporaryFiltersChanged: true, recordHistory: recordHistory);
  }

  Future<void> _refreshCommittedSearch({bool orderOnly = false, bool temporaryFiltersChanged = false, bool? recordHistory, SearchResumeSite? searchSite}) {
    _selectedDate = null;
    _imageQuery = false;
    state.redirectUrl = null;
    return _afterCurrentRequest(
      () => refreshSearchResults(
        recordHistory: recordHistory ?? !orderOnly,
        searchSite: searchSite,
        keepSearchSite: orderOnly || temporaryFiltersChanged || hasTemporarySearchFilters,
        reuseLastGid: orderOnly,
        replaceSearch: temporaryFiltersChanged,
      ),
      clearResults: true,
    );
  }

  @override
  Future<void> scheduleSearchResume(SearchResumePosition position, {required bool Function() isActive, required Future<void> Function() load}) async {
    dismissSuggestions();
    final previousDraft = draftController.value;
    final revision = _queryRevision;
    await initialQueryReady;
    if (!isActive() || revision != _queryRevision) {
      return;
    }
    final config = position.config;
    if (state.searchConfig.keyword != config.keyword && draftController.value == previousDraft) {
      setDraft(config.keyword ?? '');
    }
    savedSearchName = null;
    _selectedDate = null;
    _imageQuery = false;
    return _afterCurrentRequest(load, clearResults: true);
  }

  @override
  Future<void> loadMore({bool checkLoadingState = true}) {
    if (!usesMacosSearchWorkspace) {
      return super.loadMore(checkLoadingState: checkLoadingState);
    }
    if (!acceptsGalleryPage || (checkLoadingState && (_resultRequest != null || state.loadingState == LoadingState.noMore))) {
      return Future.value();
    }
    if (checkLoadingState && shouldRetrySearchResume) {
      return retrySearchResume();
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
    endTemporarySearchFiltersForReplacement();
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
    workspaceFocus.dispose();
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
