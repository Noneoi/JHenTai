import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/mixin/scroll_to_top_logic_mixin.dart';
import 'package:jhentai/src/mixin/update_global_gallery_status_logic_mixin.dart';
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

  List<GalleryDownloadInfo> get filteredGalleries =>
      statusFilter == null ? downloadService.galleries : downloadService.galleries.where(multiSelectDownloadPageState.matchesStatus).toList();

  List<GalleryDownloadInfo> filteredGalleriesInGroup(String group) =>
      downloadService.galleries.where((gallery) => gallery.group == group && multiSelectDownloadPageState.matchesStatus(gallery)).toList();

  bool get canSelectAllGalleries {
    final String? group = batchGroup;
    return group != null && downloadService.galleries.any((gallery) => gallery.group == group && multiSelectDownloadPageState.matchesStatus(gallery));
  }

  bool canBatchAction(GalleryBatchAction action) => _selection.hasEligibleGalleries(action);

  final List<VoidCallback> _removeQueueListeners = [];
  bool _queueRefreshPending = false;
  bool _queueBodyRefreshPending = false;
  int _galleryScopeRevision = 0;

  int get galleryScopeRevision => _galleryScopeRevision;

  @override
  void onInit() {
    super.onInit();
    if (usesMacosDownloadSelection) {
      _removeQueueListeners.addAll([
        downloadService.addListenerId(downloadService.galleryQueueChangedId, () => _queueChanged(refreshBody: true)),
        downloadService.addListenerId(downloadService.galleryQueueStatusChangedId, _queueChanged),
      ]);
    }
  }

  @override
  void onClose() {
    for (final removeListener in _removeQueueListeners) {
      removeListener();
    }
    super.onClose();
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

  void leaveDownloadScope() {
    if (!usesMacosDownloadSelection) {
      return;
    }
    _galleryScopeRevision++;
    exitSelectMode();
    updateSafely([bodyId]);
  }

  @protected
  void clearBatchSelectionForScopeChange() {
    _galleryScopeRevision++;
    final Set<int> previous = _selection.gids;
    _selection.replace(const []);
    _updateSelection(previous, refreshBody: true);
  }

  bool _isLiveAndMatchesStatus(GalleryDownloadInfo gallery) =>
      identical(downloadService.galleryDownloadInfos[gallery.gid], gallery) && multiSelectDownloadPageState.matchesStatus(gallery);

  bool _isInBatchGroup(GalleryDownloadInfo gallery) => gallery.group == batchGroup && _isLiveAndMatchesStatus(gallery);

  @protected
  bool showsGroupForSelection(String group) => group == batchGroup;

  @protected
  void focusGroupForSelection(String group) {}

  void _pruneSelection({bool refreshBody = false, bool refreshBar = false}) {
    final Set<int> previous = _selection.gids;
    if (previous.isNotEmpty) {
      final String? group = batchGroup;
      _selection.retainWhere((gallery) => gallery.group == group && _isLiveAndMatchesStatus(gallery));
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
    if (!multiSelectDownloadPageState.inMultiSelectMode || !_isLiveAndMatchesStatus(gallery) || !showsGroupForSelection(gallery.group)) {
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
        : _selection.capture(action, group, downloadSetting.downloadPath.value, downloadService.downloadPathRevision, downloadService.hasUpdatingDependent);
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
      newGroup: newGroup,
    );
    if (!committed) {
      return GalleryBatchResult.stale;
    }
    if (snapshot.action == GalleryBatchAction.delete) {
      updateGlobalGalleryStatus();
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

  Future<void> handleChangeGroup(GalleryDownloadInfo gallery) async {
    String oldGroup = downloadService.galleryDownloadInfos[gallery.gid]!.group;

    ({String group, bool downloadOriginalImage})? result = await Get.dialog(
      EHDownloadDialog(
        title: 'changeGroup'.tr,
        currentGroup: oldGroup,
        candidates: downloadService.allGroups,
      ),
    );

    if (result == null) {
      return;
    }

    String newGroup = result.group;
    if (newGroup == oldGroup) {
      return;
    }

    await downloadService.updateGroup(gallery, newGroup);

    update([bodyId]);
  }

  Future<void> handleLongPressGroup(String oldGroup) async {
    if (downloadService.galleryDownloadInfos.values.every((g) => g.group != oldGroup)) {
      return handleDeleteGroup(oldGroup);
    }
    return handleRenameGroup(oldGroup);
  }

  Future<void> handleRenameGroup(String oldGroup) async {
    ({String group, bool downloadOriginalImage})? result = await Get.dialog(
      EHDownloadDialog(
        title: 'renameGroup'.tr,
        currentGroup: oldGroup,
        candidates: downloadService.allGroups,
      ),
    );

    if (result == null) {
      return;
    }

    String newGroup = result.group;
    if (newGroup == oldGroup) {
      return;
    }

    return doRenameGroup(oldGroup, newGroup);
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

  void handleResumeAllTasks() {
    downloadService.resumeAllDownloadGallery();
  }

  void handlePauseAllTasks() {
    downloadService.pauseAllDownloadGallery();
  }

  void handleRemoveItem(GalleryDownloadInfo gallery, bool deleteImages, BuildContext context) async {
    downloadService.update([downloadService.galleryCountChangedId]);
  }

  void handleAssignPriority(GalleryDownloadInfo gallery, int priority) {
    downloadService.assignPriority(gallery, priority);
    updateSafely([bodyId]);
  }

  Future<void> handleReDownloadItem(GalleryDownloadInfo gallery) async {
    bool confirmed = await confirmDestructiveAction(title: 'reDownload'.tr + '?');
    if (!confirmed) {
      return;
    }
    downloadService.reDownloadGallery(gallery);
  }

  Future<void> goToReadPage(GalleryDownloadInfo gallery) async {
    if (readSetting.useThirdPartyViewer.isTrue && readSetting.thirdPartyViewerPath.value != null) {
      openThirdPartyViewer(DownloadPathResolver.computeGalleryDownloadAbsolutePath(gallery.toGalleryDownloadedData()));
    } else {
      toRoute(Routes.read, arguments: await buildDownloadedGalleryReadPageInfo(gallery));
    }
  }

  bool _galleryMenuOpen = false;

  bool canCheckPageFiles(GalleryDownloadInfo gallery) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.macOS &&
      identical(downloadService.galleryDownloadInfos[gallery.gid], gallery) &&
      gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded;

  void showBottomSheet(GalleryDownloadInfo gallery, BuildContext context, {Offset? position}) {
    if (_galleryMenuOpen) {
      return;
    }
    final checkable = canCheckPageFiles(gallery);
    _galleryMenuOpen = checkable;
    final group = gallery.group;
    final scopeRevision = galleryScopeRevision;
    showEHContextMenu(
      context,
      position: position,
      actions: [
        if (superResolutionSetting.modelDirectoryPath.value != null &&
            downloadService.galleryDownloadInfos[gallery.gid]?.downloadProgress.downloadStatus == DownloadStatus.downloaded &&
            (superResolutionService.get(gallery.gid, SuperResolutionType.gallery) == null ||
                superResolutionService.get(gallery.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.paused))
          EHContextMenuAction(
            text: 'superResolution'.tr,
            onTap: () async {
              if (superResolutionService.get(gallery.gid, SuperResolutionType.gallery) == null && gallery.downloadOriginalImage) {
                bool? result = await Get.dialog(EHDialog(title: 'attention'.tr + '!', content: 'superResolveOriginalImageHint'.tr));
                if (result != true) {
                  return;
                }
              }

              superResolutionService.superResolve(gallery.gid, SuperResolutionType.gallery);
            },
          ),
        if (superResolutionService.get(gallery.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.running)
          EHContextMenuAction(
            text: 'stopSuperResolution'.tr,
            onTap: () => superResolutionService.pauseSuperResolve(gallery.gid, SuperResolutionType.gallery).then((_) => toast("success".tr)),
          ),
        if (superResolutionService.get(gallery.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.paused ||
            superResolutionService.get(gallery.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.success)
          EHContextMenuAction(
            text: 'deleteSuperResolvedImage'.tr,
            onTap: () => superResolutionService.deleteSuperResolve(gallery.gid, SuperResolutionType.gallery).then((_) => toast("success".tr)),
          ),
        EHContextMenuAction(
          text: 'changeGroup'.tr,
          onTap: () => handleChangeGroup(gallery),
        ),
        EHContextMenuAction(
          text: 'changePriority'.tr,
          onTap: () => showPrioritySheet(gallery, context, position: position),
        ),
        if (checkable)
          EHContextMenuAction(
            text: 'galleryRepairMenu'.tr,
            onTap: () => showGalleryRepairDialog(
              context,
              service: downloadService,
              gallery: gallery,
              isInScope: () =>
                  galleryScopeRevision == scopeRevision &&
                  gallery.group == group &&
                  showsGroupForSelection(group) &&
                  !multiSelectDownloadPageState.inMultiSelectMode &&
                  canCheckPageFiles(gallery),
              listenToScope: (listener) => addListenerId(bodyId, listener),
            ),
          ),
        EHContextMenuAction(
          text: 'reDownload'.tr,
          onTap: () => handleReDownloadItem(gallery),
        ),
        EHContextMenuAction(
          text: 'deleteTask'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => handleRemoveItem(gallery, false, context),
        ),
        EHContextMenuAction(
          text: 'deleteTaskAndImages'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => handleRemoveItem(gallery, true, context),
        ),
      ],
    ).whenComplete(() => _galleryMenuOpen = false);
  }

  void showPrioritySheet(GalleryDownloadInfo gallery, BuildContext context, {Offset? position}) {
    showEHContextMenu(
      context,
      position: position,
      actions: [
        EHContextMenuAction(
          text: '${'priority'.tr} : 1 (${'highest'.tr})',
          isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == 1,
          onTap: () => handleAssignPriority(gallery, 1),
        ),
        ...[2, 3]
            .map((i) => EHContextMenuAction(
                  text: '${'priority'.tr} : $i',
                  isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == i,
                  onTap: () => handleAssignPriority(gallery, i),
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
          onTap: () => handleAssignPriority(gallery, 5),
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
    ({String group, bool downloadOriginalImage})? result = await Get.dialog(
      EHDownloadDialog(
        title: 'changeGroup'.tr,
        candidates: downloadService.allGroups,
      ),
    );

    if (result == null) {
      return;
    }

    String newGroup = result.group;

    for (int gid in multiSelectDownloadPageState.selectedGids) {
      await downloadService.updateGroupByGid(gid, newGroup);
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
      updateGlobalGalleryStatus();
    }
  }
}
