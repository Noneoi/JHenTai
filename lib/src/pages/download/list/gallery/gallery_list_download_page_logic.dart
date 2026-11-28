import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_logic_mixin.dart';
import 'package:jhentai/src/setting/performance_setting.dart';

import '../../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../../mixin/update_global_gallery_status_logic_mixin.dart';
import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../service/local_config_service.dart';
import '../../../../widget/eh_alert_dialog.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_logic_mixin.dart';
import '../../mixin/gallery/gallery_download_selection.dart';
import 'gallery_list_download_page_state.dart';

class GalleryListDownloadPageLogic extends GetxController
    with Scroll2TopLogicMixin, MultiSelectDownloadPageLogicMixin<GalleryDownloadInfo>, GalleryDownloadPageLogicMixin, UpdateGlobalGalleryStatusLogicMixin {
  GalleryListDownloadPageState state = GalleryListDownloadPageState();

  @override
  GalleryListDownloadPageState get multiSelectDownloadPageState => state;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  Worker? maxGalleryNum4AnimationListener;

  @override
  String? get batchGroup {
    final String? focusedGroup = state.focusedBatchGroup;
    if (focusedGroup != null && showsGroupForSelection(focusedGroup)) {
      return focusedGroup;
    }
    String? openGroup;
    for (final group in state.displayGroups) {
      if (!downloadService.allGroups.contains(group)) {
        continue;
      }
      if (openGroup != null) {
        return null;
      }
      openGroup = group;
    }
    return openGroup;
  }

  @override
  bool showsGroupForSelection(String group) => state.displayGroups.contains(group) && downloadService.allGroups.contains(group);

  @override
  void focusGroupForSelection(String group) => setBatchGroup(group);

  void setBatchGroup(String group) {
    if (!usesMacosDownloadSelection || !showsGroupForSelection(group)) {
      return;
    }
    final String? previous = batchGroup;
    state.focusedBatchGroup = group;
    if (previous != group) {
      clearBatchSelectionForScopeChange();
    }
  }

  @override
  Future<void> onInit() async {
    super.onInit();

    String? displayGroupsString = await localConfigService.read(configKey: ConfigEnum.displayGalleryGroups);
    if (displayGroupsString == null) {
      state.displayGroups = {'default'.tr};
    } else {
      state.displayGroups = Set.from(jsonDecode(displayGroupsString));
    }
    state.displayGroupsCompleter.complete();

    if (!isClosed) {
      maxGalleryNum4AnimationListener = ever(performanceSetting.maxGalleryNum4Animation, (_) => updateSafely([bodyId]));
    }
  }

  @override
  void onClose() {
    super.onClose();

    maxGalleryNum4AnimationListener?.dispose();
  }

  Future<void> toggleDisplayGroups(String groupName) async {
    await state.displayGroupsCompleter.future;

    final bool opened = !state.displayGroups.remove(groupName);
    if (opened) {
      state.displayGroups.add(groupName);
    }

    if (usesMacosDownloadSelection) {
      if (opened) {
        state.focusedBatchGroup = groupName;
      } else if (state.focusedBatchGroup == groupName) {
        state.focusedBatchGroup = null;
      }
      clearBatchSelectionForScopeChange();
    }

    await localConfigService.write(configKey: ConfigEnum.displayGalleryGroups, value: jsonEncode(state.displayGroups.toList()));
    if (!usesMacosDownloadSelection) {
      state.groupedListController.toggleGroup(groupName);
    }
  }

  @override
  Future<void> doRenameGroup(String oldGroup, String newGroup) async {
    await state.displayGroupsCompleter.future;

    if (state.displayGroups.remove(oldGroup) && usesMacosDownloadSelection) {
      if (state.focusedBatchGroup == oldGroup) {
        state.focusedBatchGroup = null;
      }
      clearBatchSelectionForScopeChange();
    }
    return super.doRenameGroup(oldGroup, newGroup);
  }

  @override
  void handleRemoveItem(GalleryDownloadInfo gallery, bool deleteImages, BuildContext context) async {
    bool confirmed = await confirmDestructiveAction(title: deleteImages ? 'deleteTaskAndImages'.tr + '?' : 'deleteTask'.tr + '?');
    if (!confirmed) {
      return;
    }

    bool isUpdatingDependent = downloadService.isUpdatingDependent(gallery.gid);

    if (isUpdatingDependent) {
      bool? result = await showDialog(
        context: context,
        builder: (_) => EHDialog(
          title: 'delete'.tr + '?',
          content: 'deleteUpdatingDependentHint'.tr,
        ),
      );
      if (result == null || !result) {
        return;
      }
    }

    if (usesMacosDownloadSelection) {
      if (!identical(downloadService.galleryDownloadInfos[gallery.gid], gallery)) {
        return;
      }
      if (statusFilter == null && showsGroupForSelection(gallery.group) && state.groupedListController.isAttached) {
        await state.groupedListController.removeElement(gallery);
      }
    } else {
      await state.groupedListController.removeElement(gallery);
      state.selectedGids.remove(gallery.gid);
    }
    downloadService.deleteGallery(gallery, deleteImages: deleteImages);
    updateGlobalGalleryStatus();
  }

  @override
  Future<void> selectAllItem() async {
    await state.displayGroupsCompleter.future;

    if (usesMacosDownloadSelection) {
      selectAllVisibleInBatchGroup();
      return;
    }

    List<GalleryDownloadInfo> galleries = [];
    for (String group in state.displayGroups) {
      galleries.addAll(downloadService.galleriesWithGroup(group));
    }

    multiSelectDownloadPageState.selectedGids.addAll(galleries.map((gallery) => gallery.gid));
    updateSafely(multiSelectDownloadPageState.selectedGids.map((gid) => '$itemCardId::$gid').toList());
  }
}
