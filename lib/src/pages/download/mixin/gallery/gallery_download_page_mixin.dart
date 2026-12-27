import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_state_mixin.dart';

import '../../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../../mixin/scroll_to_top_page_mixin.dart';
import '../../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../../model/gallery_image.dart';
import '../../../../routes/routes.dart';
import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../utils/route_util.dart';
import '../../download_base_page.dart';
import 'gallery_download_controls.dart';
import 'gallery_download_page_logic_mixin.dart';
import 'gallery_download_selection.dart';

mixin GalleryDownloadPageMixin on StatelessWidget implements Scroll2TopPageMixin, MultiSelectDownloadPageMixin {
  GalleryDownloadPageLogicMixin get galleryDownloadPageLogic;

  GalleryDownloadPageStateMixin get galleryDownloadPageState;

  @override
  GalleryDownloadPageLogicMixin get multiSelectDownloadPageLogic => galleryDownloadPageLogic;

  @override
  GalleryDownloadPageStateMixin get multiSelectDownloadPageState => galleryDownloadPageState;

  Widget buildGalleryMenu(BuildContext context, DownloadPageBodyType target, {bool Function()? canSelect}) {
    final logic = galleryDownloadPageLogic;
    final toList = target == DownloadPageBodyType.list;
    PopupMenuItem<int> item(int value, IconData icon, String label) {
      return PopupMenuItem(
        value: value,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [Icon(icon), const SizedBox(width: 12), Flexible(child: Text(label.tr))],
        ),
      );
    }

    return PopupMenuButton<int>(
      itemBuilder: (_) => [
        item(0, toList ? Icons.view_list : Icons.grid_view, toList ? 'switch2ListMode' : 'switch2GridMode'),
        item(1, Icons.done_all, 'multiSelect'),
        item(2, Icons.play_arrow, usesMacosDownloadSelection ? 'resumeAllDownloadGroups' : 'resumeAllTasks'),
        item(3, Icons.pause, usesMacosDownloadSelection ? 'pauseAllDownloadGroups' : 'pauseAllTasks'),
        item(4, Icons.search, 'search'),
      ],
      onSelected: (value) {
        switch (value) {
          case 0:
            DownloadPageBodyTypeChangeNotification(bodyType: target).dispatch(context);
          case 1:
            if (canSelect?.call() ?? true) {
              logic.enterSelectMode();
            }
          case 2:
            logic.handleResumeAllTasks();
          case 3:
            logic.handlePauseAllTasks();
          case 4:
            toRoute(Routes.downloadSearch);
        }
      },
    );
  }

  Widget buildDownloadedCover(int gid, Widget Function(GalleryImage? image) builder) {
    final service = galleryDownloadPageLogic.downloadService;
    return GetBuilder<GalleryDownloadService>(
      id: '${service.downloadImageUrlId}::$gid::0',
      builder: (_) {
        final image = service.galleryDownloadInfos[gid]?.coverImage;
        return builder(image?.downloadStatus == DownloadStatus.downloaded ? image : null);
      },
    );
  }

  Widget buildGalleryMenuButton(GalleryDownloadInfo gallery) {
    return Builder(
      builder: (context) => IconButton.filledTonal(
        tooltip: 'galleryItemActions'.trParams({'title': gallery.title}),
        icon: const Icon(Icons.more_horiz, size: 20),
        style: IconButton.styleFrom(
          minimumSize: const Size.square(32),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: () => galleryDownloadPageLogic.handleLongPressOrSecondaryTapItem(gallery, context),
      ),
    );
  }

  @override
  Scroll2TopLogicMixin get scroll2TopLogic => galleryDownloadPageLogic;

  @override
  Scroll2TopStateMixin get scroll2TopState => galleryDownloadPageState;

  Widget withGallerySelectionShortcuts(Widget child) {
    if (!usesMacosDownloadSelection) {
      return child;
    }
    final logic = galleryDownloadPageLogic;
    return GetBuilder<GalleryDownloadPageLogicMixin>(
      global: false,
      init: logic,
      id: logic.bottomAppbarId,
      builder: (_) => CallbackShortcuts(
        bindings: galleryDownloadPageState.inMultiSelectMode
            ? {
                const SingleActivator(LogicalKeyboardKey.keyA, meta: true): () {
                  if (logic.canSelectAllGalleries) {
                    logic.selectAllItem();
                  }
                },
                const SingleActivator(LogicalKeyboardKey.escape): logic.exitSelectMode,
              }
            : {},
        child: child,
      ),
    );
  }

  Widget buildGalleryBottomBar({List<String> Function()? openGroups, ValueChanged<String>? onGroupChanged}) {
    if (!usesMacosDownloadSelection) {
      return buildBottomAppBar();
    }
    final logic = galleryDownloadPageLogic;
    return GetBuilder<GalleryDownloadPageLogicMixin>(
      global: false,
      init: logic,
      id: logic.bottomAppbarId,
      builder: (_) => galleryDownloadPageState.inMultiSelectMode
          ? GalleryDownloadBatchBar(logic: logic, openGroups: openGroups?.call(), onGroupChanged: onGroupChanged)
          : const SizedBox.shrink(),
    );
  }

  @override
  List<Widget> buildBottomAppBarButtons() {
    return [
      IconButton(icon: const Icon(Icons.done_all), onPressed: galleryDownloadPageLogic.selectAllItem),
      IconButton(icon: const Icon(Icons.play_arrow), onPressed: galleryDownloadPageLogic.handleMultiResumeTasks),
      IconButton(icon: const Icon(Icons.pause), onPressed: galleryDownloadPageLogic.handleMultiPauseTasks),
      IconButton(icon: const Icon(Icons.refresh), onPressed: galleryDownloadPageLogic.handleMultiReDownloadItems),
      IconButton(icon: const Icon(Icons.bookmark), onPressed: galleryDownloadPageLogic.handleMultiChangeGroup),
      IconButton(icon: const Icon(Icons.delete), onPressed: galleryDownloadPageLogic.handleMultiDelete),
    ];
  }
}
