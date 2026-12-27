import 'package:blur/blur.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_draggable_gridview/flutter_draggable_gridview.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/mixin/scroll_to_top_page_mixin.dart';
import 'package:jhentai/src/pages/download/grid/gallery/gallery_grid_download_page_state.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_logic_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_state_mixin.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:loading_animation_widget/loading_animation_widget.dart';

import '../../../../config/ui_config.dart';
import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../download_base_page.dart';
import '../../mixin/gallery/gallery_download_controls.dart';
import '../../mixin/gallery/gallery_download_selection.dart';
import '../mixin/grid_download_page_mixin.dart';
import 'gallery_grid_download_page_logic.dart';

class GalleryGridDownloadPage extends StatelessWidget with Scroll2TopPageMixin, MultiSelectDownloadPageMixin, GalleryDownloadPageMixin, GridBasePage {
  GalleryGridDownloadPage({Key? key, this.onBodyReady}) : super(key: key);

  final VoidCallback? onBodyReady;
  static const _infoStyle = TextStyle(fontSize: UIConfig.downloadPageGridViewInfoTextSize, color: UIConfig.downloadPageGridTextColor);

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
            return GalleryDownloadFilterBar(logic: logic, enabled: !state.inEditMode, empty: !logic.hasMatchingGalleries(group));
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
      buildGalleryMenu(context, DownloadPageBodyType.list, canSelect: () => !state.inEditMode),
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
    final openMenu = inEditMode ? null : (Offset _) => logic.handleLongPressGroup(groupName);
    return GridGroup(
      groupName: groupName,
      contentSize: galleries.length,
      widgets: [for (final gallery in galleries.take(GridGroup.maxWidgetCount)) _groupCover(context, gallery.gid)],
      onTap: inEditMode ? null : () => logic.enterGroup(groupName),
      onLongPress: openMenu,
      onSecondTap: openMenu,
    );
  }

  Widget _groupCover(BuildContext context, int gid) {
    final service = logic.downloadService;
    return GetBuilder<GalleryDownloadService>(
      id: '${service.galleryDownloadSuccessId}::$gid',
      builder: (_) => GetBuilder<GalleryDownloadService>(
        id: '${service.downloadImageUrlId}::$gid::0',
        builder: (_) {
          final gallery = service.galleryDownloadInfos[gid];
          final image = gallery?.coverImage;
          if (image == null) {
            return Center(
              child: LoadingAnimationWidget.horizontalRotatingDots(color: UIConfig.downloadPageLoadingIndicatorColor(context), size: 16),
            );
          }

          final cover = buildGroupInnerImage(image);
          if (gallery?.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
            return cover;
          }
          return _blurredCover(cover, radius: 8, overlay: const Icon(Icons.download, color: UIConfig.downloadPageGridCoverOverlayColor));
        },
      ),
    );
  }

  Widget _blurredCover(Widget cover, {required double radius, Widget? overlay}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Blur(
        blur: 1,
        blurColor: UIConfig.downloadPageGridCoverBlurColor,
        colorOpacity: 0.6,
        overlay: overlay,
        child: cover,
      ),
    );
  }

  @override
  GridGallery galleryBuilder(BuildContext context, GalleryDownloadInfo gallery, bool inEditMode) {
    final details = inEditMode ? null : () => logic.handleDetailsTap(gallery);
    final openMenu = inEditMode ? null : (Offset position) => logic.handleLongPressOrSecondaryTapItem(gallery, context, position: position);
    return GridGallery(
      title: gallery.title,
      widget: GetBuilder<GalleryGridDownloadPageLogic>(
        id: '${logic.itemCardId}::${gallery.gid}',
        builder: (_) => GetBuilder<GalleryDownloadService>(
          id: '${logic.downloadService.galleryDownloadSuccessId}::${gallery.gid}',
          builder: (_) => _galleryContent(context, gallery, inEditMode),
        ),
      ),
      parseFromBot: false,
      isOriginal: gallery.downloadOriginalImage,
      gid: gallery.gid,
      superResolutionType: SuperResolutionType.gallery,
      onTapWidget: inEditMode ? null : () => logic.handleTapItem(gallery),
      onTapTitle: details,
      onLongPress: openMenu,
      onSecondTap: openMenu,
      onTertiaryTap: details,
    );
  }

  Widget _galleryContent(BuildContext context, GalleryDownloadInfo gallery, bool inEditMode) {
    final service = logic.downloadService;
    final progress = service.galleryDownloadInfos[gallery.gid]!.downloadProgress;
    final complete = progress.downloadStatus == DownloadStatus.downloaded;
    final selected = state.selectedGids.contains(gallery.gid);
    final cover = buildDownloadedCover(gallery.gid, (image) => image == null ? const Center() : buildGalleryImage(image));
    if (complete && !usesMacosDownloadSelection && !selected) {
      return cover;
    }

    final interactive = !inEditMode && !state.inMultiSelectMode;
    return Stack(
      fit: complete && usesMacosDownloadSelection ? StackFit.expand : StackFit.loose,
      children: [
        complete ? cover : _blurredCover(cover, radius: 12),
        if (!complete) ...[
          _buildCircularProgressIndicator(gallery, progress),
          _buildDownloadProgress(gallery, progress),
        ],
        if (usesMacosDownloadSelection) ...[
          PositionedDirectional(
            top: 4,
            start: 4,
            end: 4,
            child: complete
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: _completedBadge(context, gallery))),
                      if (interactive && logic.canCheckPageFiles(gallery)) buildGalleryMenuButton(gallery),
                    ],
                  )
                : GalleryDownloadActivityLabel(service: service, gid: gallery.gid, style: _infoStyle),
          ),
          if (!complete)
            Center(
              child: GalleryTransferButton(gallery: gallery, service: service, grid: true, interactive: interactive),
            ),
        ] else if (!complete)
          _buildActionButton(gallery, progress, gallery.speedComputer),
        if (selected) _buildSelectedIcon(),
      ],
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
          style: _infoStyle,
        ),
      ).marginOnly(top: 60),
    );
  }

  GestureDetector _buildActionButton(GalleryDownloadInfo gallery, GalleryDownloadProgress downloadProgress, GalleryDownloadSpeedComputer speedComputer) {
    return GestureDetector(
      onTap: () => logic.handleTransferTap(gallery, downloadProgress.downloadStatus),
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
