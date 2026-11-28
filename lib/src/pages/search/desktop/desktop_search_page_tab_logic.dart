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
import '../../../service/local_config_service.dart';
import '../../../setting/preference_setting.dart';
import '../../../widget/eh_search_config_dialog.dart';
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
  bool _atSelectedDate = false;
  bool _searchingByImage = false;
  bool _imageQuery = false;
  Future<void>? _resultRequest;
  int _queryRevision = 0;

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

    _initialQueryApplied = true;
    _openingConfig = null;
    if (loadImmediately) {
      unawaited(usesMacosSearchWorkspace ? _refreshCommittedSearch() : handleClearAndRefresh());
    } else if (usesMacosSearchWorkspace) {
      updateSafely();
    }
  }

  bool get isImageQuery => _imageQuery;

  bool get hasComposingDraft {
    final value = draftController.value;
    return value.isComposingRangeValid && !value.composing.isCollapsed;
  }

  bool canReuseFor(SearchConfig config) {
    // A second click can arrive before a newly created saved tab is mounted.
    final query = _initialQueryApplied ? state.searchConfig : _openingConfig;
    return (_initialQueryApplied ? state.hasSearched : loadImmediately) &&
        !_atSelectedDate &&
        !_searchingByImage &&
        !_imageQuery &&
        state.redirectUrl == null &&
        query != null &&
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
    final next = config?.copyWith() ?? (behaviour == SearchBehaviour.none ? SearchConfig(keyword: keyword) : state.searchConfig.copyWith(keyword: keyword));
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

  // The base gallery loader shares cursors and a result list. Finish an outstanding
  // page before refreshing it, and coalesce rapid edits to the latest query.
  Future<void> _afterCurrentRequest(Future<void> Function() action) async {
    final revision = ++_queryRevision;
    final pending = _resultRequest;
    if (pending != null) {
      updateSafely();
      await pending;
    }
    if (!isClosed && revision == _queryRevision) {
      await action();
    }
  }

  Future<void> _track(Future<void> request) {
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

  Future<void> _refreshCommittedSearch() {
    _atSelectedDate = false;
    _imageQuery = false;
    return _afterCurrentRequest(refreshSearchResults);
  }

  @override
  Future<void> loadMore({bool checkLoadingState = true}) {
    if (!usesMacosSearchWorkspace) {
      return super.loadMore(checkLoadingState: checkLoadingState);
    }
    if (isClosed || (checkLoadingState && _resultRequest != null)) {
      return Future.value();
    }
    return _track(super.loadMore(checkLoadingState: checkLoadingState));
  }

  @override
  Future<void> handlePullDown() {
    if (!usesMacosSearchWorkspace) {
      return super.handlePullDown();
    }
    if (_resultRequest != null || isClosed) {
      return Future.value();
    }
    return _track(super.handlePullDown());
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
    _atSelectedDate = true;
    return _afterCurrentRequest(() => _track(super.jumpPage(dateTime)));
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
    await _afterCurrentRequest(() async {
      _imageQuery = true;
      savedSearchName = null;
      // Image results paginate a lookup URL, which has no SearchConfig filters.
      state.searchConfig = SearchConfig();
      state.redirectUrl = null;
      await _track(super.searchFile(file));
      if (!state.hasSearched) {
        _imageQuery = false;
      }
    });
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
      value: jsonEncode(searchConfig.copyWith(keyword: '', tags: [])),
    );
  }
}
