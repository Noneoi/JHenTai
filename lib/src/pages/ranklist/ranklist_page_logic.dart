import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../model/gallery.dart';
import '../../network/ranklist_request_gate.dart';
import '../../service/local_block_rule_service.dart';
import '../../service/log.dart';
import '../../setting/my_tags_setting.dart';
import '../../setting/ranklist_setting.dart';
import '../../setting/user_setting.dart';
import '../../utils/uuid_util.dart';
import '../base/old_base_page_logic.dart';
import 'ranklist_filter.dart';
import 'ranklist_page_cache.dart';

enum _RanklistNavigation { next, previous, jump, refresh, recheck, initial }

class RanklistPageLogic extends OldBasePageLogic with WidgetsBindingObserver {
  @override
  final RanklistPageState state = RanklistPageState();

  @override
  List<Gallery> get visibleGalleries => usesRanklistFill ? state.visibleGalleries : super.visibleGalleries;

  static const _pagesPerDemand = 3;
  final scanProgressId = 'ranklistScanProgress';

  RanklistPageCache _cache = RanklistPageCache();
  final _browsingPages = SplayTreeSet<int>();
  bool _showAllCachedPages = false;
  int? _failedJump;

  Object? _visibleOwner;
  bool _foreground = true;
  bool _needsInitialPage = false;
  int _viewportMatches = 0;
  int _lastGesture = -1;
  bool _viewportDemandPending = false;
  int? _accountRevision;
  Worker? _accountWorker;
  late final _tags = myTagsSetting;
  Completer<void>? _blockRulesReady;
  StreamSubscription<GalleryBlockFilter>? _blockRuleUpdates;
  GalleryBlockFilter? _galleryBlockFilter;
  bool _automaticLoadPaused = false;

  CancelToken? _scan;
  int? _matchesBeforeFill;
  _NavigationRequest? _navigation;

  @protected
  bool get usesRanklistFill => RanklistSetting.isSupported;

  bool get _canBrowse => !isClosed && _foreground && _visibleOwner != null;
  bool get _canScan => _canBrowse && state.filters.isNotEmpty && _navigation == null;

  bool get _showingCompleteRanklist {
    final count = _cache.pageCount;
    return count != null && _cache.scannedPageCount == count && (_showAllCachedPages || _browsingPages.length == count);
  }

  DateTime? get ranklistCooldownUntil => ehRequest.ranklistCooldownUntil;
  DateTime? get ranklistSiteDeadline => ehRequest.ranklistSiteDeadline;
  bool get canRecheckRanklist => ehRequest.canRecheckRanklist;
  DateTime get ranklistNow => DateTime.now();

  bool get automaticLoadPaused => _automaticLoadPaused;

  @override
  bool get useSearchConfig => false;

  @override
  bool get autoLoadForFirstTime => !usesRanklistFill;

  @override
  bool get canRequestIndexedPage => super.canRequestIndexedPage && state.refreshState != LoadingState.loading;

  @override
  Future<void> onInit() async {
    if (usesRanklistFill) {
      final binding = WidgetsBinding.instance;
      _foreground = _appIsVisible(binding.lifecycleState);
      binding.addObserver(this);
      _accountRevision = ehRequest.ranklistAccountRevision.value;
      _accountWorker = ever(ehRequest.ranklistAccountRevision, _handleRanklistAccountChange);
      _tags.revision.addListener(_syncHiddenTags);
    }
    await super.onInit();
    if (usesRanklistFill) {
      _needsInitialPage = true;
      _loadInitialPageIfNeeded();
    }
  }

  @override
  void onClose() {
    if (usesRanklistFill) {
      WidgetsBinding.instance.removeObserver(this);
      _accountWorker?.dispose();
      _tags.revision.removeListener(_syncHiddenTags);
      unawaited(_blockRuleUpdates?.cancel());
      _finishLoadingBlockRules();
      _suspendBrowsing();
    }
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = _appIsVisible(state);
    if (_foreground) {
      _loadInitialPageIfNeeded();
    } else {
      _suspendBrowsing();
      updateSafely();
    }
  }

  // An inactive macOS window can still be visible beside another application.
  bool _appIsVisible(AppLifecycleState? state) => state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;

  /// The page supplies a stable owner while visible and relinquishes it on hide/dispose.
  void setRanklistVisibility(Object owner, {required bool visible}) {
    if (!usesRanklistFill || isClosed) {
      return;
    }
    if (!visible) {
      if (identical(owner, _visibleOwner)) {
        _visibleOwner = null;
        _suspendBrowsing();
      }
      return;
    }
    if (!identical(_visibleOwner, owner)) {
      if (_visibleOwner != null) {
        _suspendBrowsing();
      }
      _visibleOwner = owner;
      _viewportMatches = 0;
      _lastGesture = -1;
      updateSafely();
    }
    _loadInitialPageIfNeeded();
  }

  /// Repeated measurements only satisfy a pending demand. They never create one.
  void reportRanklistViewport(Object owner, {required int minimumMatches, required int revision}) {
    if (!identical(owner, _visibleOwner) || revision != state.filterRevision || isClosed) {
      return;
    }
    _viewportMatches = max(0, minimumMatches);
    final before = _matchesBeforeFill;
    // The first estimate may precede the layout of a new page. If its cards
    // already fill the screen, release the queued request before it goes out.
    if (before != null && _viewportMatches > 0 && state.waitingForRanklistRequest && state.visibleGalleries.length >= before + _viewportMatches) {
      _cancelScan();
      _settleFilterStatus();
      updateSafely();
    }
    _fillViewportIfNeeded();
  }

  /// Call once per user gesture that moves towards and reaches the end of the filtered list.
  Future<void> requestMoreRanklistMatches(Object owner, {required int gestureId, required int revision}) async {
    if (!identical(owner, _visibleOwner) || revision != state.filterRevision || gestureId <= _lastGesture) {
      return;
    }
    _lastGesture = gestureId;
    if (_canScan && _scan == null && _browsingPages.isNotEmpty && _viewportMatches > 0) {
      await _scanMatches(allPages: false, matchesAtStart: state.visibleGalleries.length);
    }
  }

  Future<void> startFullRanklistScan(Object owner) async {
    if (!identical(owner, _visibleOwner) || !_canScan || state.filterStatus == RanklistFilterStatus.scanning) {
      return;
    }
    _cancelScan();
    await _scanMatches(allPages: true);
  }

  void stopRanklistScan(Object owner) {
    if (!identical(owner, _visibleOwner)) {
      return;
    }
    _viewportDemandPending = false;
    state.filterRevision++;
    _cancelScan();
    if (!_showingCompleteRanklist && state.filters.isNotEmpty) {
      state.filterStatus = RanklistFilterStatus.paused;
    }
    updateSafely();
  }

  @override
  void onIndexedResultsChanged() => state.invalidateVisibleGalleries();

  RanklistFilterAddResult addFilter(String input, {bool exclude = false}) {
    final filter = RanklistFilter.parse(input, exclude: exclude);
    if (filter == null) {
      return RanklistFilterAddResult.invalid;
    }
    if (!state.addFilter(filter)) {
      return RanklistFilterAddResult.duplicate;
    }
    _handleFiltersChanged();
    return RanklistFilterAddResult.added;
  }

  void removeFilter(RanklistFilter filter) {
    if (state.removeFilter(filter)) {
      _handleFiltersChanged();
    }
  }

  void clearFilters() {
    if (state.filters.isNotEmpty) {
      state.clearFilters();
      _handleFiltersChanged();
    }
  }

  void toggleHiddenTags(bool enabled) {
    if (!usesRanklistFill || isClosed || enabled == state.useHiddenTags || !userSetting.hasLoggedIn()) {
      return;
    }
    state.useHiddenTags = enabled;
    _syncHiddenTags(toggled: true);
  }

  void _syncHiddenTags({bool toggled = false}) {
    if (isClosed || (!state.useHiddenTags && !toggled)) {
      return;
    }
    if (!userSetting.hasLoggedIn()) {
      state.useHiddenTags = false;
      toggled = true;
    }
    final changed = state.setHiddenTags(state.useHiddenTags ? _tags.enabledHiddenTags.map(RanklistFilter.siteTag).nonNulls.toSet() : const {});
    if (changed && _browsingPages.isNotEmpty) {
      leaveGallerySelection();
      state.galleryCollectionKey = UniqueKey();
      // Like local rules, an account update must not start a new scan.
      _pauseForRuleChange();
    }
    if (changed || toggled) {
      updateSafely();
    }
  }

  void _handleFiltersChanged() {
    leaveGallerySelection();
    if (usesRanklistFill) {
      _cancelScan();
      state.filterRevision++;
      // A new chip or a wrapped status line changes the available result height.
      _viewportMatches = 0;
      _viewportDemandPending = state.filters.isNotEmpty;
      _settleFilterStatus();
    }
    updateSafely();
    _fillViewportIfNeeded();
  }

  Future<void> handleAutomaticLoadMore({Object? owner, int? revision}) async {
    if ((owner != null && !identical(owner, _visibleOwner)) ||
        (revision != null && revision != state.filterRevision) ||
        state.filters.isNotEmpty ||
        _automaticLoadPaused ||
        state.loadingState != LoadingState.idle) {
      return;
    }
    if (usesRanklistFill) {
      await _loadNext(explicit: false);
    } else {
      await super.loadMore();
    }
  }

  Future<void> resumeUnfilteredRanklist(Object owner, int revision) async {
    if (_automaticLoadPaused && identical(owner, _visibleOwner) && state.filterRevision == revision && _canBrowse) {
      _automaticLoadPaused = false;
      await handleAutomaticLoadMore(owner: owner, revision: revision);
    }
  }

  Future<void> handleChangeRanklist(RanklistType newType) async {
    if (newType == state.ranklistType) {
      return;
    }
    if (!usesRanklistFill) {
      if (canRequestIndexedPage && state.loadingState != LoadingState.loading) {
        state.ranklistType = newType;
        state.refreshState = LoadingState.idle;
        await handleClearAndRefresh();
      }
      return;
    }
    if (_canBrowse) {
      _resetRanklistScope();
      state.ranklistType = newType;
      jump2Top();
      await _navigate(0, _RanklistNavigation.initial);
    }
  }

  @override
  Future<void> handleClearAndRefresh() {
    if (!usesRanklistFill) {
      return super.handleClearAndRefresh();
    }
    return handleRefresh();
  }

  Future<void> recheckRanklist(Object owner) async {
    if (identical(owner, _visibleOwner) && usesRanklistFill && canRecheckRanklist && _scan == null) {
      await _navigate(0, _RanklistNavigation.recheck);
    }
  }

  @override
  Future<void> handleRefresh({String? updateId}) async {
    if (usesRanklistFill) {
      await _navigate(0, _RanklistNavigation.refresh);
    } else if (state.loadingState != LoadingState.loading) {
      await super.handleRefresh(updateId: updateId);
    }
  }

  @override
  Future<void> jumpPageByIndex(int pageIndex) async {
    if (!usesRanklistFill) {
      await super.jumpPageByIndex(pageIndex);
    } else if (state.pageCount > 0) {
      await _navigate(pageIndex.clamp(0, state.pageCount - 1), _RanklistNavigation.jump);
    }
  }

  @override
  Future<void> loadBefore() async {
    if (!usesRanklistFill) {
      await super.loadBefore();
      return;
    }
    final index = state.prevPageIndexToLoad;
    if (index != null) {
      await _navigate(index, _RanklistNavigation.previous);
    }
  }

  @override
  Future<void> loadMore({bool checkLoadingState = true}) {
    if (!usesRanklistFill) {
      return super.loadMore(checkLoadingState: checkLoadingState);
    }
    return _loadNext(explicit: true);
  }

  Future<void> _loadNext({required bool explicit}) async {
    final failedJump = _failedJump;
    final index = failedJump ?? state.nextPageIndexToLoad;
    if (index != null) {
      final action = failedJump != null
          ? _RanklistNavigation.jump
          : _browsingPages.isEmpty
              ? _RanklistNavigation.initial
              : _RanklistNavigation.next;
      await _navigate(index, action, explicit: explicit);
    }
  }

  @override
  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex) async {
    final type = state.ranklistType;
    log.info('Get ranklist data, type:${type.name}, pageIndex:$pageIndex');
    final page = await requestRanklistPage(type, pageIndex);
    if (acceptsGalleryPage) {
      state.registerRanks(page.ranks);
    }
    return [page.galleries, page.pageCount, page.prevPageIndex, page.nextPageIndex];
  }

  @protected
  Future<RanklistPageInfo> requestRanklistPage(
    RanklistType type,
    int pageIndex, {
    CancelToken? cancelToken,
    bool allowAfterCooldown = false,
    bool recheckNetwork = false,
    void Function(bool waiting, DateTime? until)? onWaitChanged,
  }) =>
      ehRequest.requestRanklistPage(
        ranklistType: type,
        pageNo: pageIndex,
        parser: usesRanklistFill ? EHSpiderParser.ranklistParserFor(type.siteParameter, pageIndex) : EHSpiderParser.ranklistPageWithRanks,
        cancelToken: cancelToken,
        allowAfterCooldown: allowAfterCooldown,
        recheckNetwork: recheckNetwork,
        onWaitChanged: onWaitChanged,
      );

  void _suspendBrowsing() {
    _viewportDemandPending = false;
    // Rebuilding the last cached card on return must not enqueue another page.
    if (_browsingPages.isNotEmpty) {
      _automaticLoadPaused = true;
    }
    state.filterRevision++;
    _cancelScan();
    final request = _navigation;
    if (request != null) {
      _navigation = null;
      request.token.cancel();
      _needsInitialPage = request.action == _RanklistNavigation.initial;
      state.loadingState = request.previousLoading;
      state.refreshState = request.previousRefresh;
      _clearWait();
    }
  }

  void _handleRanklistAccountChange(int revision) {
    if (revision == _accountRevision) {
      return;
    }
    _accountRevision = revision;
    state.setHiddenTags(const {});
    _resetRanklistScope();
    updateSafely();
    _needsInitialPage = true;
    _loadInitialPageIfNeeded();
  }

  void _resetRanklistScope() {
    leaveGallerySelection();
    _suspendBrowsing();
    _needsInitialPage = false;
    _cache = RanklistPageCache();
    _browsingPages.clear();
    _showAllCachedPages = false;
    _automaticLoadPaused = false;
    _failedJump = null;
    state.loadingState = LoadingState.idle;
    state.refreshState = LoadingState.idle;
    state.galleryCollectionKey = Key(newUUID());
    _publishPages();
    _settleFilterStatus();
  }

  void _loadInitialPageIfNeeded() {
    if (_canBrowse && _needsInitialPage && _navigation == null) {
      _needsInitialPage = false;
      unawaited(_navigate(0, _RanklistNavigation.initial, explicit: false));
    }
  }

  Future<void> _navigate(int index, _RanklistNavigation action, {bool explicit = true}) async {
    if (!_canBrowse || _navigation != null) {
      return;
    }
    final recheck = action == _RanklistNavigation.recheck;
    final refresh = action == _RanklistNavigation.refresh || recheck;
    final replace = action == _RanklistNavigation.initial || refresh || action == _RanklistNavigation.jump;
    if (replace) {
      leaveGallerySelection();
    }
    if (explicit) {
      _viewportDemandPending = false;
      state.filterRevision++;
    }
    final revision = state.filterRevision;
    _cancelScan();
    _failedJump = null;
    final request = _navigation = _NavigationRequest(action, state.loadingState, state.refreshState);
    if (refresh) {
      state.refreshState = LoadingState.loading;
    } else {
      state.loadingState = LoadingState.loading;
    }
    updateSafely();

    final cache = refresh ? RanklistPageCache() : _cache;
    try {
      if (cache[index] == null &&
          !await _fetchPage(index, cache, request.token, scanning: false, allowAfterCooldown: explicit, recheckNetwork: recheck)) {
        return;
      }
      if (!_isActiveRequest(request.token)) {
        return;
      }

      cache.reproject(_galleryBlockFilter);
      _cache = cache;
      if (replace) {
        _browsingPages.clear();
        _showAllCachedPages = false;
        state.galleryCollectionKey = Key(newUUID());
        if (action == _RanklistNavigation.jump) {
          jump2Top();
        }
      }
      _browsingPages.add(index);
      _publishPages();
      state.refreshState = LoadingState.idle;
      _settleLoadingState();
      _settleFilterStatus();
      if (recheck) {
        // Verification is exactly one page, even when it cannot fill the viewport.
        _automaticLoadPaused = true;
        _viewportDemandPending = false;
        return;
      }
      if (state.hiddenTagCount > 0) {
        // An entirely hidden next page can leave the same last card mounted.
        // Continue on the next scroll or the page button, never from a rebuild.
        _automaticLoadPaused = true;
      } else if (explicit && state.filterRevision == revision) {
        _automaticLoadPaused = false;
      }
      if ((refresh || action == _RanklistNavigation.initial) && explicit && state.filterRevision == revision) {
        _viewportDemandPending = state.filters.isNotEmpty;
      }
    } catch (error) {
      if (_isActiveRequest(request.token)) {
        if (refresh) {
          state.refreshState = LoadingState.error;
        } else {
          state.loadingState = action == _RanklistNavigation.previous ? request.previousLoading : LoadingState.error;
          _failedJump = action == _RanklistNavigation.jump ? index : null;
        }
        _viewportDemandPending = false;
        _handleFailure(error, refresh || action == _RanklistNavigation.jump ? 'refreshGalleryFailed'.tr : 'getGalleriesFailed'.tr);
      }
    } finally {
      if (identical(_navigation, request)) {
        _navigation = null;
        if (state.loadingState == LoadingState.loading) {
          state.loadingState = request.previousLoading;
        }
        if (state.refreshState == LoadingState.loading) {
          state.refreshState = request.previousRefresh;
        }
        _clearWait();
        updateSafely();
        _fillViewportIfNeeded();
      }
    }
  }

  void _fillViewportIfNeeded() {
    if (_viewportDemandPending && _canScan && _scan == null && _browsingPages.isNotEmpty && _viewportMatches > 0) {
      unawaited(_scanMatches(allPages: false));
    }
  }

  Future<void> _scanMatches({required bool allPages, int matchesAtStart = 0}) async {
    final targetMatches = matchesAtStart + _viewportMatches;
    _matchesBeforeFill = allPages ? null : matchesAtStart;
    _viewportDemandPending = false;
    final token = _scan = CancelToken();
    final cache = _cache;
    var remaining = _pagesPerDemand;
    var allowAfterCooldown = allPages;
    if (allPages) {
      _showAllCachedPages = true;
      _publishPages(browsingChanged: false);
    }
    state.filterStatus = allPages ? RanklistFilterStatus.scanning : RanklistFilterStatus.filling;
    updateSafely();

    try {
      while (_isActiveRequest(token)) {
        final count = cache.pageCount;
        if (_showingCompleteRanklist || (!allPages && state.visibleGalleries.length >= targetMatches)) {
          _settleFilterStatus();
          return;
        }
        if (count == null && !cache.isEmpty) {
          throw RanklistPageCache.invalidPage();
        }
        final int index;
        if (allPages) {
          index = cache.firstMissing;
        } else {
          final last = _browsingPages.last;
          index = cache[last]!.next ?? last + 1;
          if (index >= count!) {
            state.filterStatus = RanklistFilterStatus.endOfList;
            return;
          }
        }

        if (cache[index]?.verified != true) {
          if (!allPages && remaining == 0) {
            state.filterStatus = RanklistFilterStatus.awaitingScroll;
            return;
          }
          if (!await _fetchPage(index, cache, token, scanning: true, allowAfterCooldown: allowAfterCooldown)) {
            return;
          }
          remaining--;
          allowAfterCooldown = false;
        }
        final extendBrowsing = !allPages || _browsingPages.isEmpty;
        if (extendBrowsing) {
          _browsingPages.add(index);
        }
        _publishPages(browsingChanged: extendBrowsing);
        _settleLoadingState();
        updateSafely();
      }
    } catch (error) {
      if (_isActiveRequest(token)) {
        _handleFailure(error, 'getGalleriesFailed'.tr);
      }
    } finally {
      if (identical(_scan, token)) {
        _scan = null;
        _matchesBeforeFill = null;
        _clearWait();
        updateSafely();
      }
    }
  }

  Future<bool> _fetchPage(
    int index,
    RanklistPageCache cache,
    CancelToken token, {
    required bool scanning,
    required bool allowAfterCooldown,
    bool recheckNetwork = false,
  }) async {
    final type = state.ranklistType;
    log.info('Get ranklist data, type:${type.name}, pageIndex:$index');
    final page = await requestRanklistPage(
      type,
      index,
      cancelToken: token,
      allowAfterCooldown: allowAfterCooldown,
      recheckNetwork: recheckNetwork,
      onWaitChanged: (waiting, until) {
        if (_isActiveRequest(token) && (waiting != state.waitingForRanklistRequest || until != state.ranklistRequestReadyAt)) {
          state.waitingForRanklistRequest = waiting;
          state.ranklistRequestReadyAt = until;
          updateSafely([scanProgressId]);
        }
      },
    );
    if (!_isActiveRequest(token)) {
      return false;
    }
    final gids = cache.validate(index, page, scanning: scanning);
    final blockRules = _blockRulesReady ?? _startBlockRuleUpdates();
    if (!blockRules.isCompleted) {
      await blockRules.future;
    }
    await translateGalleryTagsIfNeeded(page.galleries);
    if (!_isActiveRequest(token)) {
      return false;
    }
    cache.reproject(_galleryBlockFilter);
    cache.add(index, page, gids);
    state.registerRanks(page.ranks);
    if (!scanning && state.filters.isEmpty) {
      preloadGalleryCoversIfEnabled(page.galleries);
    }
    return true;
  }

  @protected
  Stream<GalleryBlockFilter> watchGalleryBlockRules() => localBlockRuleService.watchGalleryRules();

  Completer<void> _startBlockRuleUpdates() {
    final ready = _blockRulesReady = Completer<void>();
    _blockRuleUpdates = watchGalleryBlockRules().listen(
      _applyBlockRules,
      onError: (Object error, StackTrace stack) {
        log.error('Could not load gallery blocking rules', error, stack);
        _finishLoadingBlockRules();
      },
      onDone: _finishLoadingBlockRules,
    );
    return ready;
  }

  void _finishLoadingBlockRules() {
    final ready = _blockRulesReady;
    if (ready != null && !ready.isCompleted) {
      ready.complete();
    }
  }

  void _applyBlockRules(GalleryBlockFilter filter) {
    _galleryBlockFilter = filter;
    _finishLoadingBlockRules();
    if (!_cache.reproject(filter)) {
      return;
    }
    _pauseForRuleChange();
    _publishPages();
    updateSafely();
  }

  void _pauseForRuleChange() {
    // A smaller projection can bring the last row into view without a scroll.
    _automaticLoadPaused = true;
    _viewportDemandPending = false;
    state.filterRevision++;
    _cancelScan();
    if (_showingCompleteRanklist) {
      _settleFilterStatus();
    }
  }

  bool _isActiveRequest(CancelToken token) =>
      _canBrowse &&
      !token.isCancelled &&
      (_accountRevision == null || _accountRevision == ehRequest.ranklistAccountRevision.value) &&
      (identical(token, _scan) || identical(token, _navigation?.token));

  void _cancelScan() {
    final token = _scan;
    if (token != null) {
      _scan = null;
      _matchesBeforeFill = null;
      token.cancel();
      _clearWait();
      state.filterStatus = RanklistFilterStatus.paused;
    }
  }

  void _clearWait() {
    state.waitingForRanklistRequest = false;
    state.ranklistRequestReadyAt = null;
  }

  void _publishPages({bool browsingChanged = true}) {
    state.scannedPageCount = _cache.scannedPageCount;
    state.pageCount = _cache.pageCount ?? -1;
    if (browsingChanged) {
      state.prevPageIndexToLoad = _browsingPages.isEmpty ? null : _cache[_browsingPages.first]!.prev;
      state.nextPageIndexToLoad = _browsingPages.isEmpty ? 0 : _cache[_browsingPages.last]!.next;
      state.galleries = _cache.galleriesInSiteOrder(_browsingPages);
    }
    state.showFullScanGalleries(_showAllCachedPages ? _cache.galleriesInSiteOrder() : null);
  }

  void _settleLoadingState() {
    if (state.nextPageIndexToLoad == null) {
      state.loadingState = state.galleries.isEmpty ? LoadingState.noData : LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }
  }

  void _settleFilterStatus() {
    state.filterStatus = state.filters.isNotEmpty && _showingCompleteRanklist ? RanklistFilterStatus.complete : RanklistFilterStatus.idle;
  }

  void _handleFailure(Object error, String message) {
    state.filterStatus = error is RanklistCooldown ? RanklistFilterStatus.cooldown : RanklistFilterStatus.error;
    if (error is! RanklistCooldown) {
      notifyIndexedFailure(message, error);
    }
  }
}

class _NavigationRequest {
  _NavigationRequest(this.action, this.previousLoading, this.previousRefresh);

  final _RanklistNavigation action;
  final LoadingState previousLoading;
  final LoadingState previousRefresh;
  final token = CancelToken();
}
