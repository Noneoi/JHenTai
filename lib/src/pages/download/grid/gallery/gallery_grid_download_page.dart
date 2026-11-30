import 'dart:math';

import 'package:blur/blur.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_draggable_gridview/flutter_draggable_gridview.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/mixin/scroll_to_top_page_mixin.dart';
import 'package:jhentai/src/pages/download/grid/gallery/gallery_grid_download_page_state.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_logic_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_state_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_logic_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_state_mixin.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:loading_animation_widget/loading_animation_widget.dart';

import '../../../../config/ui_config.dart';
import '../../../../model/gallery_image.dart';
import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../download_base_page.dart';
import '../../mixin/gallery/gallery_download_controls.dart';
import '../../mixin/gallery/gallery_download_selection.dart';
import '../mixin/grid_download_page_mixin.dart';
import 'gallery_grid_download_page_logic.dart';

class GalleryGridDownloadPage extends StatelessWidget with Scroll2TopPageMixin, MultiSelectDownloadPageMixin, GalleryDownloadPageMixin, GridBasePage {
  GalleryGridDownloadPage({Key? key, this.onBodyReady}) : super(key: key);

  final VoidCallback? onBodyReady;

  @override
  final DownloadPageGalleryType galleryType = DownloadPageGalleryType.download;
  @override
  final GalleryGridDownloadPageLogic logic = Get.put<GalleryGridDownloadPageLogic>(GalleryGridDownloadPageLogic(), permanent: true);
  @override
  final GalleryGridDownloadPageState state = Get.find<GalleryGridDownloadPageLogic>().state;

  @override
  GalleryDownloadPageLogicMixin get galleryDownloadPageLogic => logic;

  @override
  GalleryDownloadPageStateMixin get galleryDownloadPageState => state;

  @override
  MultiSelectDownloadPageLogicMixin get multiSelectDownloadPageLogic => logic;

  @override
  MultiSelectDownloadPageStateMixin get multiSelectDownloadPageState => state;

  @override
  Widget build(BuildContext context) => withGallerySelectionShortcuts(super.build(context));

  @override
  Widget buildBody(BuildContext context) {
    final grid = super.buildBody(context);
    onBodyReady?.call();
    if (!usesMacosDownloadSelection) {
      return grid;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GetBuilder<GalleryGridDownloadPageLogic>(
          id: logic.bodyId,
          builder: (_) {
            final group = state.isAtRoot ? null : state.currentGroup;
            final hasMatches = logic.downloadService.galleries.any((gallery) => (group == null || gallery.group == group) && state.matchesFilters(gallery));
            return GalleryDownloadFilterBar(logic: logic, enabled: !state.inEditMode, empty: !hasMatches);
          },
        ),
        Expanded(child: grid),
      ],
    );
  }

  @override
  Widget buildGridFocusTarget(Widget tile, VoidCallback? onActivate) =>
      usesMacosDownloadSelection && onActivate != null ? GalleryDownloadFocusTarget(onActivate: onActivate, child: tile) : tile;

  @override
  List<Widget> buildAppBarActions(BuildContext context) {
    return [
      GetBuilder<GalleryGridDownloadPageLogic>(
        global: false,
        init: logic,
        id: usesMacosDownloadSelection ? logic.bodyId : logic.editButtonId,
        builder: (_) => IconButton(
          icon: const Icon(Icons.sort),
          selectedIcon: const Icon(Icons.save),
          onPressed: usesMacosDownloadSelection && !state.isAtRoot && logic.hasActiveGalleryFilter ? null : logic.toggleEditMode,
          isSelected: state.inEditMode,
        ),
      ),
      PopupMenuButton(
        itemBuilder: (context) {
          return [
            PopupMenuItem(
              value: 0,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.view_list),
                  const SizedBox(width: 12),
                  Flexible(child: Text('switch2ListMode'.tr)),
                ],
              ),
            ),
            PopupMenuItem(
              value: 1,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.done_all),
                  const SizedBox(width: 12),
                  Flexible(child: Text('multiSelect'.tr)),
                ],
              ),
            ),
            PopupMenuItem(
              value: 2,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.play_arrow),
                  const SizedBox(width: 12),
                  Flexible(child: Text((usesMacosDownloadSelection ? 'resumeAllDownloadGroups' : 'resumeAllTasks').tr)),
                ],
              ),
            ),
            PopupMenuItem(
              value: 3,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.pause),
                  const SizedBox(width: 12),
                  Flexible(child: Text((usesMacosDownloadSelection ? 'pauseAllDownloadGroups' : 'pauseAllTasks').tr)),
                ],
              ),
            ),
            PopupMenuItem(
              value: 4,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.search),
                  const SizedBox(width: 12),
                  Flexible(child: Text('search'.tr)),
                ],
              ),
            ),
          ];
        },
        onSelected: (value) {
          if (value == 0) {
            DownloadPageBodyTypeChangeNotification(bodyType: DownloadPageBodyType.list).dispatch(context);
          }
          if (value == 1) {
            if (state.inEditMode) {
              return;
            }
            logic.enterSelectMode();
          }
          if (value == 2) {
            logic.handleResumeAllTasks();
          }
          if (value == 3) {
            logic.handlePauseAllTasks();
          }
          if (value == 4) {
            toRoute(Routes.downloadSearch);
          }
        },
      ),
    ];
  }

  @override
  Widget? buildGridBottomAppBar(BuildContext context) {
    return buildGalleryBottomBar();
  }

  @override
  List<DraggableGridItem> getChildren(BuildContext context) {
    // A single root folder already scans the sorted queue only once.
    if (!usesMacosDownloadSelection || !state.isAtRoot || state.allRootGroups.length < 2) {
      return super.getChildren(context);
    }

    final galleries = logic.downloadService.galleries;
    final matches = logic.hasActiveGalleryFilter ? galleries.where(state.matchesFilters) : galleries;
    final byGroup = matches.groupListsBy((gallery) => gallery.group);
    return state.allRootGroups.map((groupName) {
      final tile = _buildGroup(context, groupName, state.inEditMode, byGroup[groupName] ?? const []);
      return DraggableGridItem(child: buildGridFocusTarget(tile, tile.onTap), isDraggable: state.inEditMode);
    }).toList();
  }

  @override
  GridGroup groupBuilder(BuildContext context, String groupName, bool inEditMode) =>
      _buildGroup(context, groupName, inEditMode, state.galleryObjectsWithGroup(groupName));

  GridGroup _buildGroup(BuildContext context, String groupName, bool inEditMode, List<GalleryDownloadInfo> galleries) {
    return GridGroup(
      groupName: groupName,
      contentSize: galleries.length,
      widgets: galleries
          .sublist(0, min(GridGroup.maxWidgetCount, galleries.length))
          .map(
            (gallery) => GetBuilder<GalleryDownloadService>(
              id: '${logic.downloadService.galleryDownloadSuccessId}::${gallery.gid}',
              builder: (_) => GetBuilder<GalleryDownloadService>(
                id: '${logic.downloadService.downloadImageUrlId}::${gallery.gid}::0',
                builder: (_) {
                  GalleryImage? image = logic.downloadService.galleryDownloadInfos[gallery.gid]?.coverImage;

                  if (image == null) {
                    return Center(
                      child: LoadingAnimationWidget.horizontalRotatingDots(color: UIConfig.downloadPageLoadingIndicatorColor(context), size: 16),
                    );
                  }

                  Widget cover = buildGroupInnerImage(image);

                  if (logic.downloadService.galleryDownloadInfos[gallery.gid]?.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
                    return cover;
                  }

                  return ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Blur(
                      blur: 1,
                      blurColor: UIConfig.downloadPageGridCoverBlurColor,
                      colorOpacity: 0.6,
                      child: cover,
                      overlay: const Icon(Icons.download, color: UIConfig.downloadPageGridCoverOverlayColor),
                    ),
                  );
                },
              ),
            ),
          )
          .toList(),
      onTap: inEditMode ? null : () => logic.enterGroup(groupName),
      onLongPress: inEditMode ? null : (_) => logic.handleLongPressGroup(groupName),
      onSecondTap: inEditMode ? null : (_) => logic.handleLongPressGroup(groupName),
    );
  }

  @override
  GridGallery galleryBuilder(BuildContext context, GalleryDownloadInfo gallery, bool inEditMode) {
    return GridGallery(
      title: gallery.title,
      widget: GetBuilder<GalleryGridDownloadPageLogic>(
        id: '${logic.itemCardId}::${gallery.gid}',
        builder: (_) => GetBuilder<GalleryDownloadService>(
          id: '${logic.downloadService.galleryDownloadSuccessId}::${gallery.gid}',
          builder: (_) {
            if (logic.downloadService.galleryDownloadInfos[gallery.gid]?.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
              if (usesMacosDownloadSelection) {
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    _buildCover(gallery),
                    PositionedDirectional(
                      top: 4,
                      start: 4,
                      end: 4,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: _completedBadge(context, gallery))),
                          if (!inEditMode && !state.inMultiSelectMode && logic.canCheckPageFiles(gallery)) buildGalleryMenuButton(gallery),
                        ],
                      ),
                    ),
                    if (state.selectedGids.contains(gallery.gid)) _buildSelectedIcon(),
                  ],
                );
              }
              if (state.selectedGids.contains(gallery.gid)) {
                return Stack(
                  children: [_buildCover(gallery), _buildSelectedIcon()],
                );
              }
              return _buildCover(gallery);
            }

            GalleryDownloadProgress downloadProgress = logic.downloadService.galleryDownloadInfos[gallery.gid]!.downloadProgress;

            return Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Blur(
                    blur: 1,
                    blurColor: UIConfig.downloadPageGridCoverBlurColor,
                    colorOpacity: 0.6,
                    child: _buildCover(gallery),
                  ),
                ),
                _buildCircularProgressIndicator(gallery, downloadProgress),
                _buildDownloadProgress(gallery, downloadProgress),
                if (usesMacosDownloadSelection) ...[
                  PositionedDirectional(
                    top: 4,
                    start: 4,
                    end: 4,
                    child: GalleryDownloadActivityLabel(
                      service: logic.downloadService,
                      gid: gallery.gid,
                      style: const TextStyle(fontSize: UIConfig.downloadPageGridViewInfoTextSize, color: UIConfig.downloadPageGridTextColor),
                    ),
                  ),
                  Center(
                    child: GalleryTransferButton(
                      gallery: gallery,
                      service: logic.downloadService,
                      grid: true,
                      interactive: !inEditMode && !state.inMultiSelectMode,
                    ),
                  ),
                ] else
                  _buildActionButton(gallery, downloadProgress, gallery.speedComputer),
                if (state.selectedGids.contains(gallery.gid)) _buildSelectedIcon(),
              ],
            );
          },
        ),
      ),
      parseFromBot: false,
      isOriginal: gallery.downloadOriginalImage,
      gid: gallery.gid,
      superResolutionType: SuperResolutionType.gallery,
      onTapWidget: inEditMode ? null : () => logic.handleTapItem(gallery),
      onTapTitle: inEditMode ? null : () => logic.handleTapTitle(gallery),
      onLongPress: inEditMode ? null : (position) => logic.handleLongPressOrSecondaryTapItem(gallery, context, position: position),
      onSecondTap: inEditMode ? null : (position) => logic.handleLongPressOrSecondaryTapItem(gallery, context, position: position),
      onTertiaryTap: inEditMode ? null : () => logic.handleTapTitle(gallery),
    );
  }

  Widget _completedBadge(BuildContext context, GalleryDownloadInfo gallery) {
    final colors = Theme.of(context).colorScheme;
    final pageIndex = logic.galleryReadProgress(gallery)?.pageIndex;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(color: colors.surface, borderRadius: BorderRadius.circular(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.done, size: 16, color: colors.onSurface, semanticLabel: 'downloaded'.tr),
          if (pageIndex != null) ...[
            const SizedBox(width: 4),
            GalleryLastReadPage(pageIndex: pageIndex, pageCount: gallery.pageCount, color: colors.onSurface),
          ],
        ],
      ),
    );
  }

  GetBuilder<GalleryDownloadService> _buildCover(GalleryDownloadInfo gallery) {
    return GetBuilder<GalleryDownloadService>(
      id: '${logic.downloadService.downloadImageUrlId}::${gallery.gid}::0',
      builder: (_) {
        GalleryImage? image = logic.downloadService.galleryDownloadInfos[gallery.gid]?.coverImage;

        if (image?.downloadStatus == DownloadStatus.downloaded) {
          return buildGalleryImage(image!);
        }

        return const Center();
      },
    );
  }

  Widget _buildSelectedIcon() {
    return Center(
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: UIConfig.downloadPageGridViewSelectIconColor),
          color: UIConfig.downloadPageGridViewSelectIconBackGroundColor,
        ),
        child: const Icon(Icons.check, color: UIConfig.downloadPageGridViewSelectIconColor),
      ),
    );
  }

  Center _buildCircularProgressIndicator(GalleryDownloadInfo gallery, GalleryDownloadProgress downloadProgress) {
    return Center(
      child: GetBuilder<GalleryDownloadService>(
        id: '${logic.downloadService.galleryDownloadProgressId}::${gallery.gid}',
        builder: (_) => ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: UIConfig.downloadPageGridViewCircularProgressSize,
            minHeight: UIConfig.downloadPageGridViewCircularProgressSize,
          ),
          child: CircularProgressIndicator(
            value: downloadProgress.curCount / downloadProgress.totalCount,
            color: UIConfig.downloadPageGridProgressColor,
            backgroundColor: UIConfig.downloadPageGridProgressBackGroundColor,
          ),
        ),
      ),
    );
  }

  Center _buildDownloadProgress(GalleryDownloadInfo gallery, GalleryDownloadProgress downloadProgress) {
    return Center(
      child: GetBuilder<GalleryDownloadService>(
        id: '${logic.downloadService.galleryDownloadProgressId}::${gallery.gid}',
        builder: (_) => Text(
          '${downloadProgress.curCount} / ${downloadProgress.totalCount}',
          style: const TextStyle(fontSize: UIConfig.downloadPageGridViewInfoTextSize, color: UIConfig.downloadPageGridTextColor),
        ),
      ).marginOnly(top: 60),
    );
  }

  GestureDetector _buildActionButton(GalleryDownloadInfo gallery, GalleryDownloadProgress downloadProgress, GalleryDownloadSpeedComputer speedComputer) {
    return GestureDetector(
      onTap: () {
        if (usesMacosDownloadSelection && state.inMultiSelectMode) {
          logic.handleTapItem(gallery);
          return;
        }
        downloadProgress.downloadStatus == DownloadStatus.paused
            ? logic.downloadService.resumeDownloadGallery(gallery)
            : logic.downloadService.pauseDownloadGallery(gallery);
      },
      child: Center(
        child: GetBuilder<GalleryDownloadService>(
          id: '${logic.downloadService.galleryDownloadProgressId}::${gallery.gid}',
          builder: (_) => downloadProgress.downloadStatus == DownloadStatus.downloading
              ? GetBuilder<GalleryDownloadService>(
                  id: '${logic.downloadService.galleryDownloadSpeedComputerId}::${gallery.gid}',
                  builder: (_) => Text(
                    speedComputer.speed,
                    style: const TextStyle(
                      fontSize: UIConfig.downloadPageGridViewSpeedTextSize,
                      color: UIConfig.downloadPageGridTextColor,
                    ),
                  ),
                )
              : Icon(
                  downloadProgress.downloadStatus == DownloadStatus.paused ? Icons.play_arrow : Icons.done,
                  color: UIConfig.downloadPageGridTextColor,
                ),
        ),
      ),
    );
  }
}
