import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/string_extension.dart';
import 'package:path/path.dart';

import '../../../../config/ui_config.dart';
import '../../../../routes/routes.dart';
import '../../../../service/local_gallery_service.dart';
import '../../../../service/log.dart';
import '../../../../setting/read_setting.dart';
import '../../../../utils/process_util.dart';
import '../../../../utils/read_page_info_util.dart';
import '../../../../utils/route_util.dart' as route;
import '../../../../utils/toast_util.dart';
import '../../../../widget/eh_alert_dialog.dart';
import '../../../../widget/eh_context_menu.dart';
import '../../../../widget/loading_state_indicator.dart';

mixin LocalGalleryDownloadPageLogicMixin on GetxController {
  final String bodyId = 'bodyId';

  String get currentPath;

  set currentPath(String value);

  bool get isAtRootPath => currentPath == LocalGalleryService.rootPath;

  int computeItemCount() => computeCurrentDirectoryCount() + (localGalleryService.path2GalleryDir[currentPath]?.length ?? 0) + (isAtRootPath ? 0 : 1);

  int computeCurrentDirectoryCount() => localGalleryService.path2SubDir[currentPath]?.length ?? 0;

  String computeChildPath(int index) => localGalleryService.path2SubDir[currentPath]![index];

  Future<void> handleRemoveItem(LocalGallery gallery) async {
    final parent = currentPath;
    final confirmed = await Get.dialog<bool>(EHDialog(
      title: 'delete'.tr,
      content: "${'deleteLocalGalleryHint'.tr}\n\n${gallery.path}",
    ));
    if (confirmed != true) {
      return;
    }
    try {
      if (currentPath == parent && await localGalleryService.deleteGallery(gallery, parent)) {
        return;
      }
    } catch (error, stack) {
      log.error('Failed to remove local gallery', error, stack);
    }
    toast('deleteLocalGalleryFailed'.tr, isShort: false);
  }

  void pushRoute(String dirName) {
    currentPath = join(currentPath, dirName);
    update([bodyId]);
  }

  void backRoute() {
    if (isAtRootPath) {
      return;
    }

    final parent = Directory(currentPath).parent.path;
    if (localGalleryService.rootDirectories.contains(currentPath) ||
        (!localGalleryService.path2GalleryDir.containsKey(parent) && !localGalleryService.path2SubDir.containsKey(parent))) {
      currentPath = LocalGalleryService.rootPath;
    } else {
      currentPath = parent;
    }

    update([bodyId]);
  }

  Future<void> goToReadPage(LocalGallery gallery) async {
    if (readSetting.useThirdPartyViewer.isTrue && readSetting.thirdPartyViewerPath.value != null) {
      if (localGalleryService.canReadGallery(gallery)) {
        openThirdPartyViewer(gallery.path);
        return;
      }
    } else {
      final info = await buildLocalGalleryReadPageInfo(gallery);
      if (info.pageCount > 0) {
        route.toRoute(Routes.read, arguments: info);
        return;
      }
    }
    toast('localGalleryUnavailable'.tr);
  }

  Future<void> handleRefreshLocalGallery() async {
    if (localGalleryService.loadingState == LoadingState.loading) {
      return;
    }

    int preCount = localGalleryService.allGalleries.length;

    try {
      await localGalleryService.refreshLocalGalleries();
    } catch (e, stack) {
      log.error('Failed to refresh local galleries', e, stack);
      toast('refreshGalleryFailed'.tr);
      return;
    }

    currentPath = LocalGalleryService.rootPath;
    update([bodyId]);
    toast('${'newGalleryCount'.tr}: ${localGalleryService.allGalleries.length - preCount}');
  }

  void showBottomSheet(LocalGallery gallery, BuildContext context, {Offset? position}) {
    showEHContextMenu(
      context,
      position: position,
      actions: [
        EHContextMenuAction(
          text: 'delete'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => handleRemoveItem(gallery),
        ),
      ],
    );
  }

  String transformDisplayPath(String path) {
    List<String> parts = path.split(separator);
    if (parts.length > 2) {
      return '.../${parts[parts.length - 2]}/${parts[parts.length - 1]}'.breakWord;
    } else {
      return path.breakWord;
    }
  }
}
