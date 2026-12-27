import 'package:blur/blur.dart';
import 'package:flutter/material.dart';
import 'package:flutter_draggable_gridview/flutter_draggable_gridview.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/mixin/scroll_to_top_page_mixin.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/download/mixin/archive/archive_download_page_logic_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/archive/archive_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/archive/archive_download_page_state_mixin.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';

import '../../../../model/gallery_image.dart';
import '../../../../service/archive_download_service.dart';
import '../../../../utils/byte_util.dart';
import '../../../../widget/eh_archive_cover.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_mixin.dart';
import '../mixin/grid_download_page_mixin.dart';
import 'archive_grid_download_page_logic.dart';
import 'archive_grid_download_page_state.dart';

class ArchiveGridDownloadPage extends StatelessWidget with Scroll2TopPageMixin, MultiSelectDownloadPageMixin, ArchiveDownloadPageMixin, GridBasePage {
  ArchiveGridDownloadPage({Key? key}) : super(key: key);

  @override
  final DownloadPageGalleryType galleryType = DownloadPageGalleryType.archive;
  @override
  final ArchiveGridDownloadPageLogic logic = Get.put<ArchiveGridDownloadPageLogic>(ArchiveGridDownloadPageLogic(), permanent: true);
  @override
  final ArchiveGridDownloadPageState state = Get.find<ArchiveGridDownloadPageLogic>().state;

  @override
  ArchiveDownloadPageLogicMixin get archiveDownloadPageLogic => logic;

  @override
  ArchiveDownloadPageStateMixin get archiveDownloadPageState => state;

  @override
  List<Widget> buildAppBarActions(BuildContext context) {
    return [
      GetBuilder<ArchiveGridDownloadPageLogic>(
        global: false,
        init: logic,
        id: logic.editButtonId,
        builder: (_) => IconButton(
          icon: const Icon(Icons.sort),
          selectedIcon: const Icon(Icons.save),
          onPressed: logic.toggleEditMode,
          isSelected: state.inEditMode,
        ),
      ),
      buildArchiveMenu(context, DownloadPageBodyType.list, canSelect: () => !state.inEditMode),
    ];
  }

  @override
  Widget? buildGridBottomAppBar(BuildContext context) {
    return buildBottomAppBar();
  }

  @override
  List<DraggableGridItem> getChildren(BuildContext context) {
    if (!state.isAtRoot || state.allRootGroups.length < 2) {
      return super.getChildren(context);
    }

    final groups = archiveDownloadService.groupArchives();
    return [
      for (final group in groups.entries)
        DraggableGridItem(child: _buildGroup(group.key, state.inEditMode, group.value), isDraggable: state.inEditMode),
    ];
  }

  @override
  GridGroup groupBuilder(BuildContext context, String groupName, bool inEditMode) =>
      _buildGroup(groupName, inEditMode, state.galleryObjectsWithGroup(groupName));

  GridGroup _buildGroup(String groupName, bool inEditMode, List<ArchiveDownloadedData> archives) {
    return GridGroup(
      groupName: groupName,
      contentSize: archives.length,
      widgets: archives
          .take(GridGroup.maxWidgetCount)
          .map(
            (archive) => GetBuilder<ArchiveDownloadService>(
              key: ValueKey(archive.gid),
              id: '${ArchiveDownloadService.archiveStatusId}::${archive.gid}',
              builder: (_) {
                Widget cover = EHArchiveCover(gid: archive.gid, fallback: buildGroupInnerImage(GalleryImage(url: archive.coverUrl)));

                if (archiveDownloadService.archiveDownloadInfos[archive.gid]?.archiveStatus == ArchiveStatus.completed) {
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
          )
          .toList(),
      onTap: inEditMode ? null : () => logic.enterGroup(groupName),
      onLongPress: inEditMode ? null : (_) => logic.handleLongPressGroup(groupName),
      onSecondTap: inEditMode ? null : (_) => logic.handleLongPressGroup(groupName),
    );
  }

  @override
  GridGallery galleryBuilder(BuildContext context, ArchiveDownloadedData archive, bool inEditMode) {
    return GridGallery(
      title: archive.title,
      widget: GetBuilder<ArchiveGridDownloadPageLogic>(
        key: ValueKey(archive.gid),
        id: '${logic.itemCardId}::${archive.gid}',
        builder: (_) {
          ArchiveDownloadInfo archiveDownloadInfo = archiveDownloadService.archiveDownloadInfos[archive.gid]!;

          return GetBuilder<ArchiveDownloadService>(
            id: '${ArchiveDownloadService.archiveStatusId}::${archive.gid}',
            builder: (_) {
              Widget cover = EHArchiveCover(gid: archive.gid, fallback: buildGalleryImage(GalleryImage(url: archive.coverUrl)));

              if (archiveDownloadService.archiveDownloadInfos[archive.gid]?.archiveStatus == ArchiveStatus.completed) {
                if (state.selectedGids.contains(archive.gid)) {
                  return Stack(
                    children: [cover, _buildSelectedIcon()],
                  );
                } else {
                  return cover;
                }
              }

              return Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Blur(
                      blur: 1,
                      blurColor: UIConfig.downloadPageGridCoverBlurColor,
                      colorOpacity: 0.6,
                      child: cover,
                    ),
                  ),
                  _buildCircularProgressIndicator(archive, archiveDownloadInfo),
                  _buildDownloadProgress(archive, archiveDownloadInfo),
                  _buildActionButton(archiveDownloadInfo, archive),
                  if (state.selectedGids.contains(archive.gid)) _buildSelectedIcon(),
                ],
              );
            },
          );
        },
      ),
      parseFromBot: archiveDownloadService.archiveDownloadInfos[archive.gid]?.parseSource == ArchiveParseSource.bot.code,
      isOriginal: archive.isOriginal,
      gid: archive.gid,
      superResolutionType: SuperResolutionType.archive,
      onTapWidget: inEditMode ? null : () => logic.handleTapItem(archive),
      onTapTitle: inEditMode ? null : () => logic.handleTapTitle(archive),
      onLongPress: inEditMode ? null : (position) => logic.handleLongPressOrSecondaryTapItem(archive, context, position: position),
      onSecondTap: inEditMode ? null : (position) => logic.handleLongPressOrSecondaryTapItem(archive, context, position: position),
      onTertiaryTap: inEditMode ? null : () => logic.handleTapTitle(archive),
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

  Center _buildCircularProgressIndicator(ArchiveDownloadedData archive, ArchiveDownloadInfo archiveDownloadInfo) {
    return Center(
      child: GetBuilder<ArchiveDownloadService>(
        id: '${ArchiveDownloadService.archiveSpeedComputerId}::${archive.gid}::${archive.isOriginal}',
        builder: (_) => ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: UIConfig.downloadPageGridViewCircularProgressSize,
            minHeight: UIConfig.downloadPageGridViewCircularProgressSize,
          ),
          child: CircularProgressIndicator(
            value: archiveDownloadInfo.speedComputer.downloadedBytes / archiveDownloadInfo.size,
            color: UIConfig.downloadPageGridProgressColor,
            backgroundColor: UIConfig.downloadPageGridProgressBackGroundColor,
          ),
        ),
      ),
    );
  }

  Center _buildDownloadProgress(ArchiveDownloadedData archive, ArchiveDownloadInfo archiveDownloadInfo) {
    return Center(
      child: GetBuilder<ArchiveDownloadService>(
        id: '${ArchiveDownloadService.archiveSpeedComputerId}::${archive.gid}::${archive.isOriginal}',
        builder: (_) => Text(
          '${byte2String(archiveDownloadInfo.speedComputer.downloadedBytes.toDouble())} / ${byte2String(archiveDownloadInfo.size.toDouble())}',
          style: const TextStyle(fontSize: UIConfig.downloadPageGridViewInfoTextSize, color: UIConfig.downloadPageGridTextColor),
        ),
      ).marginOnly(top: 60),
    );
  }

  GestureDetector _buildActionButton(ArchiveDownloadInfo archiveDownloadInfo, ArchiveDownloadedData archive) {
    return GestureDetector(
      onTap: () => archiveDownloadInfo.archiveStatus == ArchiveStatus.needReUnlock
          ? logic.handleReUnlockArchive(archive)
          : archiveDownloadInfo.archiveStatus == ArchiveStatus.paused
              ? archiveDownloadService.resumeDownloadArchive(archive.gid)
              : archiveDownloadService.pauseDownloadArchive(archive.gid),
      child: Center(
        child: GetBuilder<ArchiveDownloadService>(
          id: '${ArchiveDownloadService.archiveStatusId}::${archive.gid}',
          builder: (_) =>
              archiveDownloadInfo.archiveStatus.code >= ArchiveStatus.unlocking.code && archiveDownloadInfo.archiveStatus.code <= ArchiveStatus.downloading.code
                  ? GetBuilder<ArchiveDownloadService>(
                      id: '${ArchiveDownloadService.archiveSpeedComputerId}::${archive.gid}::${archive.isOriginal}',
                      builder: (_) => Text(
                        archiveDownloadInfo.speedComputer.speed,
                        style: const TextStyle(fontSize: UIConfig.downloadPageGridViewSpeedTextSize, color: UIConfig.downloadPageGridTextColor),
                      ),
                    )
                  : Icon(
                      archiveDownloadInfo.archiveStatus == ArchiveStatus.needReUnlock
                          ? Icons.lock_open
                          : archiveDownloadInfo.archiveStatus == ArchiveStatus.paused
                              ? Icons.play_arrow
                              : archiveDownloadInfo.archiveStatus == ArchiveStatus.completed
                                  ? Icons.done
                                  : Icons.file_open,
                      color: UIConfig.downloadPageGridTextColor,
                    ),
        ),
      ),
    );
  }
}
