import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/pages/download_search/download_search_state.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:waterfall_flow/waterfall_flow.dart';

import '../../config/ui_config.dart';
import '../../model/gallery_image.dart';
import '../../model/gallery_url.dart';
import '../../routes/routes.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../service/super_resolution_service.dart';
import '../../setting/preference_setting.dart';
import '../../utils/byte_util.dart';
import '../../utils/date_util.dart';
import '../../utils/route_util.dart';
import '../../widget/eh_archive_cover.dart';
import '../../widget/eh_gallery_category_tag.dart';
import '../../widget/loading_state_indicator.dart';
import '../details/details_page_logic.dart';
import 'download_search_logic.dart';

class DownloadSearchPage extends StatelessWidget {
  DownloadSearchPage({Key? key}) : super(key: key);

  final DownloadSearchLogic logic = Get.put(DownloadSearchLogic());
  final DownloadSearchState state = Get.find<DownloadSearchLogic>().state;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text('search'.tr)),
      body: Column(
        children: [
          _buildSearchField(),
          const SizedBox(height: 10),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildSearchField() {
    return GetBuilder<DownloadSearchLogic>(
      id: logic.searchFieldId,
      builder: (_) => TextField(
        controller: logic.textEditingController,
        textInputAction: TextInputAction.search,
        textAlignVertical: TextAlignVertical.center,
        focusNode: logic.searchFocusNode,
        onTapOutside: (_) => logic.searchFocusNode.unfocus(),
        decoration: InputDecoration(
          isDense: true,
          contentPadding: EdgeInsets.zero,
          prefixIcon: FutureBuilder(
            future: state.searchTypeCompleter.future,
            builder: (_, __) => !state.searchTypeCompleter.isCompleted
                ? const SizedBox()
                : TextButton(child: Text(state.searchType.desc.tr), onPressed: logic.toggleSearchType),
          ),
          prefixIconConstraints: const BoxConstraints(minWidth: 52),
          suffixIcon: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(child: const Icon(Icons.cancel), onTap: logic.handleTapClearButton),
          ),
        ),
        onChanged: logic.handleSearchFieldChanged,
        onSubmitted: logic.search,
      ),
    );
  }

  Widget _buildBody() {
    return GetBuilder<DownloadSearchLogic>(
      id: logic.bodyId,
      builder: (_) {
        if (logic.loadingState == LoadingState.error || logic.loadingState == LoadingState.loading) {
          return LoadingStateIndicator(
            loadingState: logic.loadingState,
            errorTapCallback: () => logic.search(logic.textEditingController.text),
          );
        }
        final galleries = state.galleries;
        final archives = state.archives;
        return EHWheelSpeedController(
          controller: logic.scrollController,
          child: CustomScrollView(
            controller: logic.scrollController,
            scrollBehavior: UIConfig.scrollBehaviourWithScrollBarWithMouse,
            slivers: [
              SliverList.separated(
                itemBuilder: (context, index) => _buildGallery(context, galleries[index]),
                separatorBuilder: (context, index) => const SizedBox(height: 10),
                itemCount: galleries.length,
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 10)),
              SliverList.separated(
                itemBuilder: (context, index) => _buildArchive(context, archives[index]),
                separatorBuilder: (context, index) => const SizedBox(height: 10),
                itemCount: archives.length,
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 10)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildGallery(BuildContext context, GallerySearchVO row) {
    final gallery = row.download;
    return SizedBox(
      height: 160,
      child: GetBuilder<GalleryDownloadService>(
        key: ObjectKey(gallery),
        id: '${galleryDownloadService.galleryDownloadProgressId}::${gallery.gid}',
        builder: (_) {
          if (!identical(galleryDownloadService.galleryDownloadInfos[gallery.gid], gallery)) {
            return const SizedBox.shrink();
          }
          final downloadProgress = gallery.downloadProgress;
          final groupName = gallery.group;

          return Row(
            children: [
              _buildGalleryCover(gallery, context),
              const SizedBox(width: 6),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => logic.goToGalleryReadPage(row, ModalRoute.of(context)),
                  onLongPressStart: (details) => logic.onLongPressGallery(context, row, position: details.globalPosition),
                  onSecondaryTapDown: (details) => logic.onLongPressGallery(context, row, position: details.globalPosition),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildTitle(gallery.title),
                      _buildUploader(gallery.uploader, context),
                      const SizedBox(height: 4),
                      Expanded(child: buildTags(context, row.tags)),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          EHGalleryCategoryTag(category: gallery.category),
                          const Expanded(child: SizedBox()),
                          _buildOriginalLabel(context, gallery.downloadOriginalImage),
                          const SizedBox(width: 6),
                          _buildSuperResolutionLabel(context, gallery.gid, SuperResolutionType.gallery),
                          const SizedBox(width: 6),
                          _buildPublishTime(gallery.publishTime, context, UIConfig.galleryCardTextSize),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const SizedBox(width: 2),
                          _buildGroup('gallery'.tr, groupName, context),
                          const Expanded(child: SizedBox()),
                          _buildGalleryDownloadProgressText(downloadProgress, context),
                        ],
                      ),
                      const SizedBox(height: 4),
                      _buildGalleryDownloadProgressIndicator(downloadProgress, context),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ).paddingOnly(left: 4, right: 16);
  }

  Text _buildPublishTime(String utc, BuildContext context, double fontSize) {
    var display = utc;
    if (preferenceSetting.showUtcTime.isFalse) {
      try {
        display = DateUtil.transformUtc2LocalTimeString(utc);
      } on FormatException {
        // Keep an unrecognized timestamp from older metadata readable.
      }
    }
    return Text(
      display,
      style: TextStyle(fontSize: fontSize, color: UIConfig.galleryCardTextColor(context)),
    );
  }

  Widget _buildGalleryCover(GalleryDownloadInfo gallery, BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => toRoute(
        Routes.details,
        arguments: DetailsPageArgument(galleryUrl: GalleryUrl.parse(gallery.galleryUrl)),
      ),
      child: GetBuilder<GalleryDownloadService>(
        id: '${galleryDownloadService.downloadImageUrlId}::${gallery.gid}::0',
        builder: (_) {
          final image = gallery.coverImage;

          /// cover is the first image, if we haven't downloaded first image, then return a [UIConfig.loadingAnimation]
          if (image?.downloadStatus != DownloadStatus.downloaded) {
            return SizedBox(
              width: UIConfig.downloadSearchPageCoverWidth,
              height: UIConfig.downloadSearchPageCoverHeight,
              child: Center(child: UIConfig.loadingAnimation(context)),
            );
          }

          return EHImage(
            galleryImage: image!,
            containerWidth: UIConfig.downloadSearchPageCoverWidth,
            containerHeight: UIConfig.downloadSearchPageCoverHeight,
            containerColor: UIConfig.galleryCardBackGroundColor(context),
            borderRadius: BorderRadius.circular(UIConfig.downloadPageCardBorderRadius),
            fit: BoxFit.fitWidth,
            maxBytes: 2 * 1024 * 1024,
          );
        },
      ),
    );
  }

  Widget _buildTitle(String title) {
    return Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: UIConfig.galleryCardTitleSize, height: 1.2),
    );
  }

  Widget _buildUploader(String? uploader, BuildContext context) {
    if (uploader == null) {
      return const SizedBox();
    }

    return Text(
      uploader,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: UIConfig.galleryCardTextSize, color: UIConfig.galleryCardTextColor(context)),
    );
  }

  Widget buildTags(BuildContext context, List<TagData> tags) {
    return Center(
      child: SizedBox(
        height: 44,
        child: WaterfallFlow.builder(
          scrollDirection: Axis.horizontal,
          gridDelegate: const SliverWaterfallFlowDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisSpacing: 4,
            crossAxisSpacing: 4,
          ),
          itemCount: tags.length,
          itemBuilder: (_, int index) => Container(
            decoration: BoxDecoration(
              color: UIConfig.ehTagBackGroundColor(context),
              borderRadius: BorderRadius.circular(8),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            child: Text(
              tags[index].tagName ?? tags[index].key,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, height: 1, color: UIConfig.ehTagTextColor(context)),
            ),
          ),
        ).enableMouseDrag(withScrollBar: false),
      ),
    );
  }

  Widget _buildOriginalLabel(BuildContext context, bool isOriginal) {
    if (!isOriginal) {
      return const SizedBox();
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: UIConfig.resumePauseButtonColor(context)),
      ),
      child: Text(
        'original'.tr,
        style: TextStyle(color: UIConfig.resumePauseButtonColor(context), fontWeight: FontWeight.bold, fontSize: 9),
      ),
    );
  }

  Widget _buildSuperResolutionLabel(BuildContext context, int gid, SuperResolutionType type) {
    return GetBuilder<SuperResolutionService>(
      id: '${SuperResolutionService.superResolutionId}::$gid',
      builder: (_) {
        final superResolutionInfo = superResolutionService.get(gid, type);

        if (superResolutionInfo == null) {
          return const SizedBox();
        }

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            borderRadius: superResolutionInfo.status == SuperResolutionStatus.success ? null : BorderRadius.circular(4),
            border: Border.all(color: UIConfig.resumePauseButtonColor(context)),
            shape: superResolutionInfo.status == SuperResolutionStatus.success ? BoxShape.circle : BoxShape.rectangle,
          ),
          child: Text(
            superResolutionInfo.status == SuperResolutionStatus.paused || superResolutionInfo.status == SuperResolutionStatus.success
                ? 'AI'
                : 'AI(${superResolutionInfo.imageStatuses.where((status) => status == SuperResolutionStatus.success).length}/${superResolutionInfo.imageStatuses.length})',
            style: TextStyle(
              fontSize: 9,
              color: UIConfig.resumePauseButtonColor(context),
              decoration: superResolutionInfo.status == SuperResolutionStatus.paused ? TextDecoration.lineThrough : null,
            ),
          ),
        );
      },
    );
  }

  Widget _buildGalleryDownloadProgressText(GalleryDownloadProgress downloadProgress, BuildContext context) {
    return Text(
      '${downloadProgress.curCount}/${downloadProgress.totalCount}',
      style: TextStyle(fontSize: UIConfig.downloadPageCardTextSize, color: UIConfig.downloadPageCardTextColor(context)),
    );
  }

  Widget _buildGalleryDownloadProgressIndicator(GalleryDownloadProgress downloadProgress, BuildContext context) {
    if (downloadProgress.downloadStatus == DownloadStatus.downloaded) {
      return const SizedBox();
    }

    return SizedBox(
      height: UIConfig.downloadPageProgressIndicatorHeight,
      child: LinearProgressIndicator(
        value: downloadProgress.curCount / downloadProgress.totalCount,
        color: UIConfig.downloadPageProgressIndicatorColor(context),
      ),
    );
  }

  Widget _buildGroup(String type, String groupName, BuildContext context) {
    return Text(
      '$type > $groupName',
      style: TextStyle(fontSize: UIConfig.downloadPageCardTextSize, color: UIConfig.downloadPageCardTextColor(context)),
    );
  }

  Widget _buildArchive(BuildContext context, ArchiveSearchVO row) {
    final archive = row.download;
    return SizedBox(
      height: 160,
      child: GetBuilder<ArchiveDownloadService>(
        key: ObjectKey(archive),
        id: '${ArchiveDownloadService.archiveStatusId}::${archive.gid}',
        builder: (_) {
          final archiveDownloadInfo = row.task;
          if (!identical(archiveDownloadService.archiveDownloadInfos[archive.gid], archiveDownloadInfo)) {
            return const SizedBox.shrink();
          }
          final groupName = archiveDownloadInfo?.group ?? archive.groupName;

          return Row(
            children: [
              _buildArchiveCover(archive, context),
              const SizedBox(width: 6),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => logic.goToArchiveReadPage(row, ModalRoute.of(context)),
                  onLongPressStart: (details) => logic.onLongPressArchive(context, row, position: details.globalPosition),
                  onSecondaryTapDown: (details) => logic.onLongPressArchive(context, row, position: details.globalPosition),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildTitle(archive.title),
                      _buildUploader(archive.uploader, context),
                      Expanded(child: buildTags(context, row.tags)),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          EHGalleryCategoryTag(category: archive.category),
                          const Expanded(child: SizedBox()),
                          _buildOriginalLabel(context, archive.isOriginal),
                          const SizedBox(width: 6),
                          _buildSuperResolutionLabel(context, archive.gid, SuperResolutionType.archive),
                          const SizedBox(width: 6),
                          _buildPublishTime(archive.publishTime, context, UIConfig.downloadPageCardTextSize),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const SizedBox(width: 2),
                          _buildGroup('archive'.tr, groupName, context),
                          const Expanded(child: SizedBox()),
                          _buildArchiveDownloadProgressText(archive, archiveDownloadInfo, context),
                        ],
                      ),
                      const SizedBox(height: 4),
                      _buildArchiveDownloadProgressIndicator(archive, archiveDownloadInfo, context),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ).paddingOnly(left: 4, right: 16);
  }

  Widget _buildArchiveCover(ArchiveDownloadedData archive, BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => toRoute(
        Routes.details,
        arguments: DetailsPageArgument(galleryUrl: GalleryUrl.parse(archive.galleryUrl)),
      ),
      child: EHArchiveCover(
        gid: archive.gid,
        fallback: EHImage(
          galleryImage: GalleryImage(url: archive.coverUrl),
          containerWidth: UIConfig.downloadSearchPageCoverWidth,
          containerHeight: UIConfig.downloadSearchPageCoverHeight,
          containerColor: UIConfig.galleryCardBackGroundColor(context),
          borderRadius: BorderRadius.circular(UIConfig.downloadPageCardBorderRadius),
          fit: BoxFit.fitWidth,
          maxBytes: 2 * 1024 * 1024,
        ),
      ),
    );
  }

  Widget _buildArchiveDownloadProgressText(ArchiveDownloadedData archive, ArchiveDownloadInfo? archiveDownloadInfo, BuildContext context) {
    if (archiveDownloadInfo == null || archiveDownloadInfo.archiveStatus.code > ArchiveStatus.downloading.code) {
      return const SizedBox();
    }

    return GetBuilder<ArchiveDownloadService>(
      id: '${ArchiveDownloadService.archiveSpeedComputerId}::${archive.gid}::${archive.isOriginal}',
      builder: (_) => Text(
        '${byte2String(archiveDownloadInfo.speedComputer.downloadedBytes.toDouble())}/${byte2String(archiveDownloadInfo.size.toDouble())}',
        style: TextStyle(fontSize: UIConfig.downloadPageCardTextSize, color: UIConfig.downloadPageCardTextColor(context)),
      ),
    );
  }

  Widget _buildArchiveDownloadProgressIndicator(ArchiveDownloadedData archive, ArchiveDownloadInfo? archiveDownloadInfo, BuildContext context) {
    if (archiveDownloadInfo == null || archiveDownloadInfo.archiveStatus.code > ArchiveStatus.downloading.code) {
      return const SizedBox();
    }

    return SizedBox(
      height: UIConfig.downloadPageProgressIndicatorHeight,
      child: GetBuilder<ArchiveDownloadService>(
        id: '${ArchiveDownloadService.archiveSpeedComputerId}::${archive.gid}::${archive.isOriginal}',
        builder: (_) => LinearProgressIndicator(
          value: archiveDownloadInfo.speedComputer.downloadedBytes / archiveDownloadInfo.size,
          color: archiveDownloadInfo.archiveStatus.code <= ArchiveStatus.paused.code
              ? UIConfig.downloadPageProgressPausedIndicatorColor(context)
              : UIConfig.downloadPageProgressIndicatorColor(context),
        ),
      ),
    );
  }
}
