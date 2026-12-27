import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/mixin/scroll_to_top_logic_mixin.dart';
import 'package:jhentai/src/mixin/update_global_gallery_status_logic_mixin.dart';
import 'package:jhentai/src/model/gallery_read_progress.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';

import '../../../../routes/routes.dart';
import '../../../../service/gallery_download/download_path_resolver.dart';
import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../setting/download_setting.dart';
import '../../../../setting/read_setting.dart';
import '../../../../setting/preference_setting.dart';
import '../../../../utils/process_util.dart';
import '../../../../utils/read_page_info_util.dart';
import '../../../../utils/route_util.dart';
import '../../../../utils/toast_util.dart';
import '../../../../widget/eh_alert_dialog.dart';
import '../../../../widget/eh_context_menu.dart';
import '../../../../widget/eh_download_dialog.dart';
import '../../../../widget/gallery_repair_dialog.dart';
import '../basic/multi_select/multi_select_download_page_logic_mixin.dart';
import 'gallery_download_page_state_mixin.dart';
import 'gallery_download_selection.dart';

mixin GalleryDownloadPageLogicMixin
    on GetxController, MultiSelectDownloadPageLogicMixin<GalleryDownloadInfo>
    implements Scroll2TopLogicMixin, UpdateGlobalGalleryStatusLogicMixin {
  final String bodyId = 'bodyId';

  final GalleryDownloadService downloadService = galleryDownloadService;

  @override
  GalleryDownloadPageStateMixin get multiSelectDownloadPageState;

  GalleryDownloadSelection get _selection => multiSelectDownloadPageState.selection;

  String? get batchGroup;

  DownloadStatus? get statusFilter => multiSelectDownloadPageState.statusFilter;

  GalleryReadStatus? get readStatusFilter => multiSelectDownloadPageState.readStatusFilter;

  bool get hasActiveGalleryFilter => multiSelectDownloadPageState.hasActiveGalleryFilter;

  GalleryReadProgress? galleryReadProgress(GalleryDownloadInfo gallery) => multiSelectDownloadPageState.galleryReadProgress(gallery);

  List<GalleryDownloadInfo> get filteredGalleries =>
      hasActiveGalleryFilter ? downloadService.galleries.where(multiSelectDownloadPageState.matchesFilters).toList() : downloadService.galleries;

  List<GalleryDownloadInfo> filteredGalleriesInGroup(String group) =>
      downloadService.galleries.where((gallery) => gallery.group == group && multiSelectDownloadPageState.matchesFilters(gallery)).toList();

  bool hasMatchingGalleries(String? group) =>
      downloadService.galleries.any((gallery) => (group == null || gallery.group == group) && multiSelectDownloadPageState.matchesFilters(gallery));

  bool get canSelectAllGalleries {
    final group = batchGroup;
    return group != null && hasMatchingGalleries(group);
  }

  bool canBatchAction(GalleryBatchAction action) => _selection.hasEligibleGalleries(action);

  final List<VoidCallback> _removeQueueListeners = [];
  bool _queueRefreshPending = false;
  bool _queueBodyRefreshPending = false;
  int _galleryScopeRevision = 0;

  AppLifecycleListener? _progressLifecycle;
  StreamSubscription<Map<String, String?>>? _progressChanges;
  StreamSubscription<int>? _completedChanges;
  int _progressScopeRevision = 0;
  bool _refreshAllProgress = false;
  final _pendingProgress = <int>{};
  final _progressWrittenDuringQuery = <int>{};
  Future<void>? _progressQuery;

  int get galleryScopeRevision => _galleryScopeRevision;

  @override
  void onInit() {
    super.onInit();
    if (usesMacosDownloadSelection) {
      _removeQueueListeners.addAll([
        downloadService.addListenerId(downloadService.galleryQueueChangedId, () => _queueChanged(refreshBody: true)),
        downloadService.addListenerId(downloadService.galleryQueueStatusChangedId, _queueChanged),
      ]);
      enterDownloadScope();
    }
  }

  @override
  void onClose() {
    _stopReadProgressUpdates();
    for (final removeListener in _removeQueueListeners) {
      removeListener();
    }
    super.onClose();
  }

  void enterDownloadScope() {
    if (!usesMacosDownloadSelection || isClosed || _progressChanges != null) {
      return;
    }
    _progressChanges = readProgressService.changes.listen(_applySavedReadProgress);
    _completedChanges = downloadService.completedGalleryChanges.listen((gid) {
      _pendingProgress.add(gid);
      unawaited(_scheduleReadProgressQuery());
    });
    _progressLifecycle = AppLifecycleListener(onResume: () => unawaited(refreshGalleryReadProgress()));
    unawaited(refreshGalleryReadProgress());
  }

  void _stopReadProgressUpdates() {
    _progressScopeRevision++;
    _progressLifecycle?.dispose();
    _progressLifecycle = null;
    unawaited(_progressChanges?.cancel());
    _progressChanges = null;
    unawaited(_completedChanges?.cancel());
    _completedChanges = null;
    _pendingProgress.clear();
    _refreshAllProgress = false;
    multiSelectDownloadPageState.clearGalleryReadProgress();
  }

  Future<void> refreshGalleryReadProgress() {
    if (_progressChanges == null) {
      return Future.value();
    }
    _refreshAllProgress = true;
    return _scheduleReadProgressQuery();
  }

  Future<void> _scheduleReadProgressQuery() => _progressQuery ??= Future<void>.microtask(_readPendingProgress);

  GalleryDownloadInfo? _completedGallery(int gid) {
    final gallery = downloadService.galleryDownloadInfos[gid];
    return gallery?.downloadProgress.downloadStatus == DownloadStatus.downloaded ? gallery : null;
  }

  Future<void> _readPendingProgress() async {
    try {
      while (_progressChanges != null && (_refreshAllProgress || _pendingProgress.isNotEmpty)) {
        final revision = _progressScopeRevision;
        final gids = _refreshAllProgress ? downloadService.galleryDownloadInfos.keys.toList() : _pendingProgress.toList();
        _refreshAllProgress = false;
        _pendingProgress.clear();
        _progressWrittenDuringQuery.clear();

        final galleries = {
          for (final gid in gids)
            if (_completedGallery(gid) case final gallery?) gid: gallery,
        };
        Map<int, GalleryReadProgress> records;
        try {
          records = await readProgressService.getGalleryReadProgress({for (final gallery in galleries.values) gallery.gid: gallery.pageCount});
        } catch (error, stackTrace) {
          if (_progressScopeRevision != revision) {
            continue;
          }
          log.error('Read downloaded gallery progress', error, stackTrace);
          records = {for (final gid in galleries.keys) gid: (status: GalleryReadStatus.unknown, pageIndex: null)};
        }
        if (_progressScopeRevision != revision) {
          continue;
        }

        final changed = <int>[];
        bool membershipChanged = false;
        for (final gid in gids) {
          final gallery = galleries[gid];
          if (!identical(_completedGallery(gid), gallery) || _progressWrittenDuringQuery.contains(gid)) {
            continue;
          }
          final progress = records[gid];
          final previous = gallery == null || progress == null
              ? multiSelectDownloadPageState.removeGalleryReadProgress(gid)
              : multiSelectDownloadPageState.storeGalleryReadProgress(gallery, progress);
          if (previous != progress) {
            changed.add(gid);
            membershipChanged |= _readFilterMembershipChanged(previous, progress);
          }
        }
        _notifyReadProgressChanges(changed, membershipChanged: membershipChanged);
      }
    } finally {
      _progressWrittenDuringQuery.clear();
      _progressQuery = null;
    }
  }

  void _applySavedReadProgress(Map<String, String?> changes) {
    final changed = <int>[];
    bool membershipChanged = false;
    for (final MapEntry(key: key, value: value) in changes.entries) {
      final gid = int.tryParse(key, radix: 10);
      if (gid == null || key != gid.toString()) {
        continue;
      }
      final gallery = _completedGallery(gid);
      if (gallery == null) {
        continue;
      }
      if (_progressQuery != null) {
        _progressWrittenDuringQuery.add(gid);
      }
      final progress = classifyGalleryReadProgress(value, gallery.pageCount);
      final previous = multiSelectDownloadPageState.storeGalleryReadProgress(gallery, progress);
      if (previous != progress) {
        changed.add(gid);
        membershipChanged |= _readFilterMembershipChanged(previous, progress);
      }
    }
    _notifyReadProgressChanges(changed, membershipChanged: membershipChanged);
  }

  bool _readFilterMembershipChanged(GalleryReadProgress? previous, GalleryReadProgress? current) {
    final filter = readStatusFilter;
    return filter != null && ((previous?.status == filter) != (current?.status == filter));
  }

  void _notifyReadProgressChanges(List<int> changed, {required bool membershipChanged}) {
    if (membershipChanged) {
      _pruneSelection(refreshBody: true, refreshBar: true);
    }
    if (changed.isNotEmpty) {
      updateSafely([for (final gid in changed) '$itemCardId::$gid']);
    }
  }

  void _queueChanged({bool refreshBody = false}) {
    _queueBodyRefreshPending |= refreshBody;
    if (_queueRefreshPending) {
      return;
    }
    _queueRefreshPending = true;
    scheduleMicrotask(() {
      _queueRefreshPending = false;
      final bool refreshBody = _queueBodyRefreshPending || statusFilter != null;
      _queueBodyRefreshPending = false;
      if (!isClosed) {
        _pruneSelection(refreshBody: refreshBody, refreshBar: true);
      }
    });
  }

  void setStatusFilter(DownloadStatus? status) {
    if (!usesMacosDownloadSelection || status == statusFilter) {
      return;
    }
    multiSelectDownloadPageState.statusFilter = status;
    clearBatchSelectionForScopeChange();
  }

  void setReadStatusFilter(GalleryReadStatus? status) {
    if (!usesMacosDownloadSelection || status == GalleryReadStatus.unknown || status == readStatusFilter) {
      return;
    }
    multiSelectDownloadPageState.readStatusFilter = status;
    clearBatchSelectionForScopeChange();
  }

  void leaveDownloadScope() {
    if (!usesMacosDownloadSelection || isClosed) {
      return;
    }
    _galleryScopeRevision++;
    _stopReadProgressUpdates();
    final previous = _selection.gids;
    multiSelectDownloadPageState.inMultiSelectMode = false;
    _selection.replace(const []);
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _updateSelection(previous, refreshBody: true));
    } else {
      _updateSelection(previous, refreshBody: true);
    }
  }

  @protected
  void clearBatchSelectionForScopeChange() {
    _galleryScopeRevision++;
    final Set<int> previous = _selection.gids;
    _selection.replace(const []);
    _updateSelection(previous, refreshBody: true);
  }

  bool _isLiveAndMatchesFilters(GalleryDownloadInfo gallery) =>
      identical(downloadService.galleryDownloadInfos[gallery.gid], gallery) && multiSelectDownloadPageState.matchesFilters(gallery);

  bool _isInBatchGroup(GalleryDownloadInfo gallery) => gallery.group == batchGroup && _isLiveAndMatchesFilters(gallery);

  @protected
  bool showsGroupForSelection(String group) => group == batchGroup;

  @protected
  void focusGroupForSelection(String group) {}

  @protected
  bool Function() captureGalleryItemScope(GalleryDownloadInfo gallery) {
    if (!usesMacosDownloadSelection) {
      return () => true;
    }
    final group = gallery.group;
    final scopeRevision = galleryScopeRevision;
    return () =>
        !isClosed &&
        _progressChanges != null &&
        galleryScopeRevision == scopeRevision &&
        gallery.group == group &&
        showsGroupForSelection(group) &&
        !multiSelectDownloadPageState.inMultiSelectMode &&
        _isLiveAndMatchesFilters(gallery);
  }

  void _pruneSelection({bool refreshBody = false, bool refreshBar = false}) {
    final Set<int> previous = _selection.gids;
    if (previous.isNotEmpty) {
      final String? group = batchGroup;
      _selection.retainWhere((gallery) => gallery.group == group && _isLiveAndMatchesFilters(gallery));
    }
    _updateSelection(previous, refreshBody: refreshBody, refreshBar: refreshBar);
  }

  void _updateSelection(Set<int> previous, {bool refreshBody = false, bool refreshBar = false}) {
    final Set<int> current = _selection.gids;
    if (identical(previous, current) && !refreshBody && !refreshBar) {
      return;
    }
    updateSafely([
      if (refreshBody) bodyId,
      bottomAppbarId,
      for (final gid in previous.difference(current)) '$itemCardId::$gid',
      for (final gid in current.difference(previous)) '$itemCardId::$gid',
    ]);
  }

  @override
  void exitSelectMode() {
    if (!usesMacosDownloadSelection) {
      super.exitSelectMode();
      return;
    }
    final Set<int> previous = _selection.gids;
    multiSelectDownloadPageState.inMultiSelectMode = false;
    _selection.replace(const []);
    _updateSelection(previous, refreshBar: true);
  }

  @override
  void toggleSelectItem(int gid) {
    if (!usesMacosDownloadSelection) {
      super.toggleSelectItem(gid);
      return;
    }
    final GalleryDownloadInfo? gallery = downloadService.galleryDownloadInfos[gid];
    if (gallery != null) {
      toggleSelectGallery(gallery);
    }
  }

  @protected
  void toggleSelectGallery(GalleryDownloadInfo gallery) {
    if (!usesMacosDownloadSelection) {
      super.toggleSelectItem(gallery.gid);
      return;
    }
    if (!multiSelectDownloadPageState.inMultiSelectMode || !_isLiveAndMatchesFilters(gallery) || !showsGroupForSelection(gallery.group)) {
      return;
    }
    focusGroupForSelection(gallery.group);
    final Set<int> previous = _selection.gids;
    _selection.toggle(gallery);
    _updateSelection(previous);
  }

  @protected
  void selectAllVisibleInBatchGroup() {
    final String? group = batchGroup;
    if (!multiSelectDownloadPageState.inMultiSelectMode || group == null) {
      return;
    }
    final Set<int> previous = _selection.gids;
    _selection.replace(filteredGalleriesInGroup(group));
    _updateSelection(previous);
  }

  GalleryBatchSnapshot? captureBatchAction(GalleryBatchAction action) {
    if (!usesMacosDownloadSelection || !multiSelectDownloadPageState.inMultiSelectMode) {
      return null;
    }
    final String? group = batchGroup;
    _pruneSelection();
    return group == null
        ? null
        : _selection.capture(
            action, group, downloadSetting.downloadPath.value, downloadService.downloadPathRevision, downloadService.hasUpdatingDependent);
  }

  Future<GalleryBatchResult> applyBatchAction(GalleryBatchSnapshot snapshot, {String? newGroup}) async {
    if (isClosed || !usesMacosDownloadSelection || !multiSelectDownloadPageState.inMultiSelectMode) {
      return GalleryBatchResult.stale;
    }
    _pruneSelection();
    List<GalleryBatchTarget>? currentTargets() => isClosed || !multiSelectDownloadPageState.inMultiSelectMode
        ? null
        : _selection.validate(snapshot, batchGroup, _isInBatchGroup, downloadService.hasUpdatingDependent);

    final targets = currentTargets();
    if (targets == null) {
      return GalleryBatchResult.stale;
    }
    final filter = readStatusFilter;
    final committed = await downloadService.applyGalleryBatch(
      snapshot.action,
      targets,
      diskScope: snapshot.diskScope,
      hasUpdatingDependent: snapshot.hasUpdatingDependent,
      selectionIsCurrent: () => currentTargets() != null,
      onCommitted: () {
        if (currentTargets() != null) {
          exitSelectMode();
        }
      },
      readStatusFilter: filter,
      newGroup: newGroup,
    );
    if (!committed) {
      if (_progressChanges != null && filter != null && readStatusFilter == filter) {
        _pendingProgress.addAll(targets.map((target) => target.gallery.gid));
        await _scheduleReadProgressQuery();
      }
      return GalleryBatchResult.stale;
    }
    return GalleryBatchResult.applied;
  }

  Future<bool> confirmDestructiveAction({required String title, String? content}) async {
    if (!preferenceSetting.confirmDestructiveActions.isTrue) {
      return true;
    }
    bool? result = await Get.dialog(EHDialog(title: title, content: content));
    return result == true;
  }

  Future<({String group, bool downloadOriginalImage})?> _chooseGroup(String title, [String? currentGroup]) {
    return Get.dialog(EHDownloadDialog(title: title, currentGroup: currentGroup, candidates: downloadService.allGroups));
  }

  Future<void> handleChangeGroup(GalleryDownloadInfo gallery) async {
    final isInScope = captureGalleryItemScope(gallery);
    if (!isInScope()) {
      return;
    }
    final oldGroup = gallery.group;
    final result = await _chooseGroup('changeGroup'.tr, oldGroup);
    if (result == null || !isInScope() || result.group == oldGroup) {
      return;
    }

    await downloadService.updateGroup(gallery, result.group);
    update([bodyId]);
  }

  Future<void> handleLongPressGroup(String oldGroup) async {
    if (downloadService.galleryDownloadInfos.values.every((g) => g.group != oldGroup)) {
      return handleDeleteGroup(oldGroup);
    }
    return handleRenameGroup(oldGroup);
  }

  Future<void> handleRenameGroup(String oldGroup) async {
    final result = await _chooseGroup('renameGroup'.tr, oldGroup);
    if (result != null && result.group != oldGroup) {
      return doRenameGroup(oldGroup, result.group);
    }
  }

  Future<void> doRenameGroup(String oldGroup, String newGroup) async {
    await downloadService.renameGroup(oldGroup, newGroup);
    update([bodyId]);
  }

  Future<void> handleDeleteGroup(String oldGroup) async {
    bool? success = await Get.dialog(EHDialog(title: 'deleteGroup'.tr + '?'));
    if (success == null || !success) {
      return;
    }

    await downloadService.deleteGroup(oldGroup);

    update([bodyId]);
  }

  @override
  void handleTapItem(GalleryDownloadInfo item) {
    if (multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectGallery(item);
    } else {
      goToReadPage(item);
    }
  }

  @override
  void handleLongPressOrSecondaryTapItem(GalleryDownloadInfo item, BuildContext context, {Offset? position}) {
    if (multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectGallery(item);
    } else {
      showBottomSheet(item, context, position: position);
    }
  }

  void handleDetailsTap(GalleryDownloadInfo gallery, {bool selectInBatch = true}) {
    if (selectInBatch && multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectGallery(gallery);
    } else {
      toRoute(Routes.details, arguments: DetailsPageArgument(galleryUrl: GalleryUrl.parse(gallery.galleryUrl)));
    }
  }

  void handleTransferTap(GalleryDownloadInfo gallery, DownloadStatus status) {
    if (usesMacosDownloadSelection && multiSelectDownloadPageState.inMultiSelectMode) {
      handleTapItem(gallery);
    } else if (status == DownloadStatus.paused) {
      downloadService.resumeDownloadGallery(gallery);
    } else {
      downloadService.pauseDownloadGallery(gallery);
    }
  }

  void handleResumeAllTasks() {
    downloadService.resumeAllDownloadGallery();
  }

  void handlePauseAllTasks() {
    downloadService.pauseAllDownloadGallery();
  }

  void handleRemoveItem(GalleryDownloadInfo gallery, bool deleteImages, BuildContext context) async {
    final isInScope = captureGalleryItemScope(gallery);
    final action = deleteImages ? 'deleteTaskAndImages' : 'deleteTask';
    final confirmed = await confirmDestructiveAction(title: '${action.tr}?');
    if (!confirmed || !isInScope() || !context.mounted) {
      return;
    }

    if (downloadService.isUpdatingDependent(gallery.gid)) {
      final result = await showDialog<bool>(
        context: context,
        builder: (_) => EHDialog(title: '${'delete'.tr}?', content: 'deleteUpdatingDependentHint'.tr),
      );
      if (result != true || !isInScope()) {
        return;
      }
    }
    removeConfirmedGallery(gallery, deleteImages, isInScope);
  }

  // The list waits for its exit animation and rechecks the captured scope.
  @protected
  void removeConfirmedGallery(GalleryDownloadInfo gallery, bool deleteImages, bool Function() isInScope) async {
    await downloadService.deleteGallery(gallery, deleteImages: deleteImages);
    downloadService.update([downloadService.galleryCountChangedId]);
  }

  void handleAssignPriority(GalleryDownloadInfo gallery, int priority) {
    downloadService.assignPriority(gallery, priority);
    updateSafely([bodyId]);
  }

  Future<void> handleReDownloadItem(GalleryDownloadInfo gallery) async {
    final isInScope = captureGalleryItemScope(gallery);
    bool confirmed = await confirmDestructiveAction(title: 'reDownload'.tr + '?');
    if (!confirmed || !isInScope()) {
      return;
    }
    downloadService.reDownloadGallery(gallery);
  }

  Future<void> goToReadPage(GalleryDownloadInfo gallery) async {
    final isInScope = captureGalleryItemScope(gallery);
    if (!isInScope()) {
      return;
    }
    if (readSetting.useThirdPartyViewer.isTrue && readSetting.thirdPartyViewerPath.value != null) {
      openThirdPartyViewer(DownloadPathResolver.computeGalleryDownloadAbsolutePath(gallery.toGalleryDownloadedData()));
    } else {
      final info = await buildDownloadedGalleryReadPageInfo(gallery);
      if (isInScope()) {
        toRoute(Routes.read, arguments: info);
      }
    }
  }

  bool _galleryMenuOpen = false;

  bool canCheckPageFiles(GalleryDownloadInfo gallery) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.macOS &&
      identical(downloadService.galleryDownloadInfos[gallery.gid], gallery) &&
      gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded;

  void showBottomSheet(GalleryDownloadInfo gallery, BuildContext context, {Offset? position}) {
    final isInScope = captureGalleryItemScope(gallery);
    if (_galleryMenuOpen || !isInScope()) {
      return;
    }
    final checkable = canCheckPageFiles(gallery);
    _galleryMenuOpen = checkable;
    VoidCallback withinScope(VoidCallback action) => () {
          if (isInScope()) {
            action();
          }
        };
    const type = SuperResolutionType.gallery;
    final resolution = superResolutionService.get(gallery.gid, type);
    bool current() => identical(downloadService.galleryDownloadInfos[gallery.gid], gallery) &&
        identical(superResolutionService.get(gallery.gid, type), resolution);

    void changeResolution(Future<bool> Function(int, SuperResolutionType) action) async {
      final success = current() && await action(gallery.gid, type);
      toast((success ? 'success' : 'operationFailed').tr);
    }

    showEHContextMenu(
      context,
      position: position,
      actions: [
        if (superResolutionSetting.modelDirectoryPath.value != null &&
            gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded &&
            (resolution == null || resolution.status == SuperResolutionStatus.paused))
          EHContextMenuAction(
            text: 'superResolution'.tr,
            onTap: withinScope(() async {
              if (resolution == null && gallery.downloadOriginalImage) {
                final result = await Get.dialog<bool>(EHDialog(title: 'attention'.tr + '!', content: 'superResolveOriginalImageHint'.tr));
                if (result != true || !isInScope()) {
                  return;
                }
              }
              if (current()) {
                await superResolutionService.superResolve(gallery.gid, type);
              }
            }),
          ),
        if (resolution?.status == SuperResolutionStatus.running)
          EHContextMenuAction(
            text: 'stopSuperResolution'.tr,
            onTap: withinScope(() => changeResolution(superResolutionService.pauseSuperResolve)),
          ),
        if (resolution?.status == SuperResolutionStatus.paused || resolution?.status == SuperResolutionStatus.success)
          EHContextMenuAction(
            text: 'deleteSuperResolvedImage'.tr,
            onTap: withinScope(() => changeResolution(superResolutionService.deleteSuperResolve)),
          ),
        EHContextMenuAction(
          text: 'changeGroup'.tr,
          onTap: withinScope(() => handleChangeGroup(gallery)),
        ),
        EHContextMenuAction(
          text: 'changePriority'.tr,
          onTap: withinScope(() => showPrioritySheet(gallery, context, position: position)),
        ),
        if (checkable)
          EHContextMenuAction(
            text: 'galleryRepairMenu'.tr,
            onTap: withinScope(() => showGalleryRepairDialog(
                  context,
                  service: downloadService,
                  gallery: gallery,
                  isInScope: () => isInScope() && canCheckPageFiles(gallery),
                  listenToScope: (listener) => addListenerId(bodyId, listener),
                )),
          ),
        EHContextMenuAction(
          text: 'reDownload'.tr,
          onTap: withinScope(() => handleReDownloadItem(gallery)),
        ),
        EHContextMenuAction(
          text: 'deleteTask'.tr,
          color: UIConfig.alertColor(context),
          onTap: withinScope(() => handleRemoveItem(gallery, false, context)),
        ),
        EHContextMenuAction(
          text: 'deleteTaskAndImages'.tr,
          color: UIConfig.alertColor(context),
          onTap: withinScope(() => handleRemoveItem(gallery, true, context)),
        ),
      ],
    ).whenComplete(() => _galleryMenuOpen = false);
  }

  void showPrioritySheet(GalleryDownloadInfo gallery, BuildContext context, {Offset? position}) {
    final isInScope = captureGalleryItemScope(gallery);
    void setPriority(int priority) {
      if (isInScope()) {
        handleAssignPriority(gallery, priority);
      }
    }

    showEHContextMenu(
      context,
      position: position,
      actions: [
        EHContextMenuAction(
          text: '${'priority'.tr} : 1 (${'highest'.tr})',
          isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == 1,
          onTap: () => setPriority(1),
        ),
        ...[2, 3]
            .map((i) => EHContextMenuAction(
                  text: '${'priority'.tr} : $i',
                  isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == i,
                  onTap: () => setPriority(i),
                ))
            .toList(),
        EHContextMenuAction(
          text: '${'priority'.tr} : 4 (${'default'.tr})',
          isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == 4,
          onTap: () => handleAssignPriority(gallery, 4),
        ),
        EHContextMenuAction(
          text: '${'priority'.tr} : 5',
          isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == 5,
          onTap: () => setPriority(5),
        ),
      ],
    );
  }

  Future<void> handleMultiResumeTasks() async {
    for (int gid in multiSelectDownloadPageState.selectedGids) {
      downloadService.resumeDownloadGalleryByGid(gid);
    }

    exitSelectMode();
  }

  Future<void> handleMultiPauseTasks() async {
    for (int gid in multiSelectDownloadPageState.selectedGids) {
      downloadService.pauseDownloadGalleryByGid(gid);
    }

    exitSelectMode();
  }

  Future<void> handleMultiReDownloadItems() async {
    bool? result = await Get.dialog(
      EHDialog(title: 'reDownload'.tr, content: 'multiReDownloadHint'.tr),
    );

    if (result == true) {
      for (int gid in multiSelectDownloadPageState.selectedGids) {
        downloadService.reDownloadGalleryByGid(gid);
      }

      exitSelectMode();
    }
  }

  Future<void> handleMultiChangeGroup() async {
    final result = await _chooseGroup('changeGroup'.tr);
    if (result == null) {
      return;
    }

    for (int gid in multiSelectDownloadPageState.selectedGids) {
      await downloadService.updateGroupByGid(gid, result.group);
    }

    exitSelectMode();
    updateSafely([bodyId]);
  }

  Future<void> handleMultiDelete() async {
    bool isUpdatingDependent = multiSelectDownloadPageState.selectedGids.any(downloadService.isUpdatingDependent);

    bool? result = await Get.dialog(
      EHDialog(
        title: 'delete'.tr,
        content: 'multiDeleteHint'.tr + (isUpdatingDependent ? '\n\n' + 'deleteUpdatingDependentHint'.tr : ''),
      ),
    );

    if (result == true) {
      List<Future> futures = [];

      for (int gid in multiSelectDownloadPageState.selectedGids) {
        futures.add(downloadService.deleteGalleryByGid(gid));
      }

      exitSelectMode();
      await Future.wait(futures);
      updateGalleryDownloadBadges();
    }
  }
}
