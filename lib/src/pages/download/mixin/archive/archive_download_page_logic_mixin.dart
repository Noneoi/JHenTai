import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/mixin/scroll_to_top_logic_mixin.dart';
import 'package:jhentai/src/mixin/update_global_gallery_status_logic_mixin.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/widget/eh_archive_parse_source_select_dialog.dart';

import '../../../../database/database.dart';
import '../../../../routes/routes.dart';
import '../../../../service/archive_download_service.dart';
import '../../../../service/super_resolution_service.dart';
import '../../../../setting/read_setting.dart';
import '../../../../setting/preference_setting.dart';
import '../../../../setting/super_resolution_setting.dart';
import '../../../../utils/process_util.dart';
import '../../../../utils/read_page_info_util.dart';
import '../../../../utils/route_util.dart';
import '../../../../utils/toast_util.dart';
import '../../../../widget/eh_alert_dialog.dart';
import '../../../../widget/eh_context_menu.dart';
import '../../../../widget/eh_download_dialog.dart';
import '../../../../widget/re_unlock_dialog.dart';
import '../basic/multi_select/multi_select_download_page_logic_mixin.dart';
import '../basic/multi_select/multi_select_download_page_state_mixin.dart';
import 'archive_download_page_state_mixin.dart';

mixin ArchiveDownloadPageLogicMixin on GetxController
    implements Scroll2TopLogicMixin, MultiSelectDownloadPageLogicMixin<ArchiveDownloadedData>, UpdateGlobalGalleryStatusLogicMixin {
  final String bodyId = 'bodyId';

  ArchiveDownloadPageStateMixin get archiveDownloadPageState;

  @override
  MultiSelectDownloadPageStateMixin get multiSelectDownloadPageState => archiveDownloadPageState;

  Future<bool> confirmDestructiveAction({required String title, String? content}) async {
    if (!preferenceSetting.confirmDestructiveActions.isTrue) {
      return true;
    }
    bool? result = await Get.dialog(EHDialog(title: title, content: content));
    return result == true;
  }

  Future<String?> _chooseGroup(String title, [String? current]) async {
    final result = await Get.dialog<({String group, bool downloadOriginalImage})>(
      EHDownloadDialog(title: title, currentGroup: current, candidates: archiveDownloadService.allGroups),
    );
    return result?.group == current ? null : result?.group;
  }

  ArchiveDownloadedData? Function() bindArchiveAction(ArchiveDownloadedData archive) {
    final scope = archiveDownloadService.actionScope;
    final task = archiveDownloadService.archiveDownloadInfos[archive.gid];
    return () => !isClosed && scope == archiveDownloadService.actionScope ? archiveDownloadService.currentArchive(archive, task) : null;
  }

  Future<void> handleChangeArchiveGroup(ArchiveDownloadedData archive) async {
    final selected = bindArchiveAction(archive);
    if (selected() == null) {
      return;
    }
    final group = await _chooseGroup('changeGroup'.tr, archiveDownloadService.archiveDownloadInfos[archive.gid]!.group);
    if (group != null && selected() != null) {
      if (!await archiveDownloadService.updateArchiveGroup(archive.gid, group)) {
        toast('saveFailed'.tr);
      }
    }
  }

  @override
  void handleTapItem(ArchiveDownloadedData item) {
    if (multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectItem(item.gid);
    } else {
      goToReadPage(item);
    }
  }

  @override
  void handleLongPressOrSecondaryTapItem(ArchiveDownloadedData item, BuildContext context, {Offset? position}) {
    if (multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectItem(item.gid);
    } else {
      showBottomSheet(item, context, position: position);
    }
  }

  Future<void> handleLongPressGroup(String groupName) {
    if (archiveDownloadService.archiveDownloadInfos.values.every((a) => a.group != groupName)) {
      return handleDeleteGroup(groupName);
    }
    return handleRenameGroup(groupName);
  }

  Future<void> handleRenameGroup(String oldGroup) async {
    final group = await _chooseGroup('renameGroup'.tr, oldGroup);
    if (group != null && !await doRenameGroup(oldGroup, group)) {
      toast('saveFailed'.tr);
    }
  }

  Future<bool> doRenameGroup(String oldGroup, String newGroup) => archiveDownloadService.renameGroup(oldGroup, newGroup);

  Future<void> handleDeleteGroup(String oldGroup) async {
    final confirmed = await Get.dialog<bool>(EHDialog(title: '${'deleteGroup'.tr}?'));
    if (confirmed == true && !await archiveDownloadService.deleteGroup(oldGroup)) {
      toast('saveFailed'.tr);
    }
  }

  void handleResumeAllTasks() {
    archiveDownloadService.resumeAllDownloadArchive();
  }

  void handlePauseAllTasks() {
    archiveDownloadService.pauseAllDownloadArchive();
  }

  void handleRemoveItem(ArchiveDownloadedData archive) {
    archiveDownloadService.update([archiveDownloadService.galleryCountChangedId]);
  }

  Future<void> goToReadPage(ArchiveDownloadedData archive) async {
    final selected = bindArchiveAction(archive);
    final row = selected();
    if (row == null || archiveDownloadService.archiveDownloadInfos[row.gid]?.archiveStatus != ArchiveStatus.completed) {
      return;
    }

    if (readSetting.useThirdPartyViewer.isTrue && readSetting.thirdPartyViewerPath.value != null) {
      openThirdPartyViewer(archiveDownloadService.computeArchiveUnpackingPath(row));
    } else {
      final info = await buildArchiveReadPageInfo(row);
      if (selected() != null) {
        toRoute(Routes.read, arguments: info);
      }
    }
  }

  void showBottomSheet(ArchiveDownloadedData archive, BuildContext context, {Offset? position}) {
    final selected = bindArchiveAction(archive);
    if (selected() == null) {
      return;
    }
    void apply(void Function(ArchiveDownloadedData) action) {
      final row = selected();
      if (row != null) {
        action(row);
      }
    }

    final archiveDownloadInfo = archiveDownloadService.archiveDownloadInfos[archive.gid];
    const type = SuperResolutionType.archive;
    final resolution = superResolutionService.get(archive.gid, type);
    bool current() => selected() != null && identical(superResolutionService.get(archive.gid, type), resolution);

    void changeResolution(Future<bool> Function(int, SuperResolutionType) action) async {
      final success = current() && await action(archive.gid, type);
      toast((success ? 'success' : 'operationFailed').tr);
    }

    showEHContextMenu(
      context,
      position: position,
      actions: [
        if (superResolutionSetting.modelDirectoryPath.value != null &&
            (resolution == null || resolution.status == SuperResolutionStatus.paused))
          EHContextMenuAction(
            text: 'superResolution'.tr,
            onTap: () async {
              if (resolution == null && archive.isOriginal) {
                final result = await Get.dialog<bool>(EHDialog(title: 'attention'.tr + '!', content: 'superResolveOriginalImageHint'.tr));
                if (result != true) {
                  return;
                }
              }
              if (current()) {
                await superResolutionService.superResolve(archive.gid, type);
              }
            },
          ),
        if (resolution?.status == SuperResolutionStatus.running)
          EHContextMenuAction(
            text: 'stopSuperResolution'.tr,
            onTap: () => changeResolution(superResolutionService.pauseSuperResolve),
          ),
        if (resolution?.status == SuperResolutionStatus.paused || resolution?.status == SuperResolutionStatus.success)
          EHContextMenuAction(
            text: 'deleteSuperResolvedImage'.tr,
            onTap: () => changeResolution(superResolutionService.deleteSuperResolve),
          ),
        if (archiveDownloadInfo != null &&
            archiveDownloadInfo.archiveStatus.code <= ArchiveStatus.paused.code &&
            archiveDownloadInfo.parseSource == ArchiveParseSource.bot.code)
          EHContextMenuAction(
            text: 'changeParseSource2Official'.tr,
            onTap: () => apply((row) => changeParseSource(row.gid, ArchiveParseSource.official)),
          ),
        if (archiveDownloadInfo != null &&
            archiveDownloadInfo.archiveStatus.code <= ArchiveStatus.paused.code &&
            archiveBotSetting.isReady &&
            archiveDownloadInfo.parseSource == ArchiveParseSource.official.code)
          EHContextMenuAction(
            text: 'changeParseSource2Bot'.tr,
            onTap: () => apply((row) => changeParseSource(row.gid, ArchiveParseSource.bot)),
          ),
        EHContextMenuAction(
          text: 'changeGroup'.tr,
          onTap: () => apply(handleChangeArchiveGroup),
        ),
        EHContextMenuAction(
          text: 'delete'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => apply(handleRemoveItem),
        ),
      ],
    );
  }

  Future<void> handleReUnlockArchive(ArchiveDownloadedData archive) async {
    final reUnlock = archiveDownloadService.prepareArchiveReUnlock(archive);
    bool? ok = await Get.dialog(const ReUnlockDialog());
    if (ok == true && !isClosed) {
      await reUnlock();
    }
  }

  Future<void> handleMultiResumeTasks() async {
    for (int gid in multiSelectDownloadPageState.selectedGids) {
      archiveDownloadService.resumeDownloadArchive(gid);
    }

    exitSelectMode();
  }

  Future<void> handleMultiPauseTasks() async {
    for (int gid in multiSelectDownloadPageState.selectedGids) {
      archiveDownloadService.pauseDownloadArchive(gid);
    }

    exitSelectMode();
  }

  Future<void> handleMultiChangeGroup() async {
    final selected = multiSelectDownloadPageState.selectedGids;
    final tasks = {for (final gid in selected) gid: archiveDownloadService.archiveDownloadInfos[gid]};
    final group = await _chooseGroup('changeGroup'.tr);
    if (group == null) {
      return;
    }
    if (tasks.length != selected.length ||
        tasks.entries.any((e) => !selected.contains(e.key) || !identical(e.value, archiveDownloadService.archiveDownloadInfos[e.key])) ||
        !await archiveDownloadService.updateArchiveGroups(tasks.keys, group)) {
      toast('saveFailed'.tr);
      return;
    }

    multiSelectDownloadPageState.inMultiSelectMode = false;
    selected.clear();
    updateSafely([bottomAppbarId, bodyId]);
  }

  Future<void> handleMultiDelete() async {
    final removals = [for (final gid in multiSelectDownloadPageState.selectedGids) archiveDownloadService.prepareArchiveDeletion(gid)];
    bool? result = await Get.dialog(
      EHDialog(title: 'delete'.tr, content: 'multiDeleteHint'.tr),
    );

    if (result == true) {
      exitSelectMode();
      await Future.wait(removals.map((remove) => remove()));
      updateGalleryDownloadBadges();
    }
  }

  Future<void> handleChangeParseSource() async {
    final scope = archiveDownloadService.actionScope;
    final selected = multiSelectDownloadPageState.selectedGids;
    final tasks = {for (final gid in selected) gid: archiveDownloadService.archiveDownloadInfos[gid]};
    ArchiveParseSource? result = await Get.dialog(const EHArchiveParseSourceSelectDialog());

    if (result == null || isClosed) {
      return;
    }

    for (final entry in tasks.entries) {
      if (isClosed || scope != archiveDownloadService.actionScope) {
        return;
      }
      final task = entry.value;
      if (task != null && selected.contains(entry.key) && identical(task, archiveDownloadService.archiveDownloadInfos[entry.key]) &&
          (task.parseSource == result.code || await archiveDownloadService.changeParseSource(entry.key, result))) {
        selected.remove(entry.key);
      }
    }

    if (selected.isEmpty) {
      multiSelectDownloadPageState.inMultiSelectMode = false;
    } else {
      toast('operationFailed'.tr);
    }
    updateSafely([bottomAppbarId, bodyId]);
  }

  Future<void> changeParseSource(int gid, ArchiveParseSource parseSource) async {
    if (!await archiveDownloadService.changeParseSource(gid, parseSource)) {
      toast('operationFailed'.tr);
    }
  }
}
