import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';
import 'package:flutter_list_view/flutter_list_view.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:waterfall_flow/waterfall_flow.dart';

import '../model/gallery.dart';
import 'eh_gallery_list_card_.dart';
import '../setting/style_setting.dart';
import 'eh_gallery_waterflow_card.dart';
import 'gallery_viewport.dart';

typedef GalleryCardBuilder = Widget Function(Gallery gallery, int index, Widget card);

/// Act as a List or WaterfallFlow according to Style Setting
Widget EHGalleryCollection({
  Key? key,
  required BuildContext context,
  required List<Gallery> galleries,
  required ListMode listMode,
  required LoadingState loadingState,
  required CardCallback handleTapCard,
  int? Function(Gallery)? rankOf,
  GalleryCoverBuilder? decorateCover,
  GalleryCardBuilder? decorateCard,
  GalleryViewportController? viewport,
  void Function(Gallery row, int index)? chooseFavorite,
  CardContextMenuCallback? handleLongPressCard,
  CardContextMenuCallback? handleSecondaryTapCard,
  VoidCallback? handleLoadMore,
}) {
  bool hasLegacyDownload(Gallery gallery) =>
      !UIConfig.isMacOS && (galleryDownloadService.containGallery(gallery.gid) || archiveDownloadService.containArchive(gallery.gid));

  Widget? favoriteButton(Gallery row, int index) {
    if (chooseFavorite == null || row.blockedByLocalRules) {
      return null;
    }
    return IconButton.filledTonal(
      key: ValueKey('gallery-favorite-card-$index-${row.gid}'),
      tooltip: '${'chooseFavoriteFolder'.tr}\n${row.title}',
      icon: Icon(row.isFavorite ? Icons.folder_special : Icons.folder_special_outlined, size: 18),
      style: IconButton.styleFrom(visualDensity: VisualDensity.compact, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      onPressed: () => chooseFavorite(row, index),
    );
  }

  Widget _buildGalleryList(FlutterSliverListController? controller, {Key? sliverKey}) {
    /// use FlutterSliverList to [keepPosition] when insert items at top
    return FlutterSliverList(
      key: sliverKey ?? key,
      controller: controller,
      delegate: FlutterListViewDelegate(
        (_, int index) {
          if (index == galleries.length - 1 && loadingState == LoadingState.idle && handleLoadMore != null) {
            SchedulerBinding.instance.addPostFrameCallback((_) => handleLoadMore());
          }
          final card = Container(
            decoration: listMode == ListMode.flat || listMode == ListMode.flatWithoutTags
                ? BoxDecoration(
                    color: UIConfig.backGroundColor(context),
                    border: Border(bottom: BorderSide(width: 0.5, color: Theme.of(context).dividerColor)),
                  )
                : null,
            padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 10),
            child: EHGalleryListCard(
              gallery: galleries[index],
              rank: rankOf?.call(galleries[index]),
              downloaded: hasLegacyDownload(galleries[index]),
              listMode: listMode,
              decorateCover: decorateCover,
              favoriteButton: favoriteButton(galleries[index], index),
              handleTapCard: (gallery) => handleTapCard(gallery),
              handleLongPressCard: handleLongPressCard == null ? null : (gallery, position) => handleLongPressCard(gallery, position),
              handleSecondaryTapCard: handleSecondaryTapCard == null ? null : (gallery, position) => handleSecondaryTapCard(gallery, position),
              withTags: listMode == ListMode.listWithTags || listMode == ListMode.flat,
            ),
          );
          return decorateCard?.call(galleries[index], index, card) ?? card;
        },
        childCount: galleries.length,
        keepPosition: true,
        onItemKey: (index) => galleries[index].galleryUrl.url,
        preferItemHeight: listMode == ListMode.listWithTags ? 200 : 125,
      ),
    );
  }

  Widget _buildGalleryWaterfallFlow(Key? gridKey) {
    return SliverPadding(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      sliver: SliverWaterfallFlow(
        key: gridKey,
        gridDelegate: styleSetting.crossAxisCountInWaterFallFlow.value == null
            ? SliverWaterfallFlowDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: listMode == ListMode.waterfallFlowBig ? UIConfig.waterFallFlowCardWidthBig : UIConfig.waterFallFlowCardWidthSmall,
                mainAxisSpacing: listMode == ListMode.waterfallFlowBig ? 10 : 5,
                crossAxisSpacing: 5,
              )
            : SliverWaterfallFlowDelegateWithFixedCrossAxisCount(
                crossAxisCount: styleSetting.crossAxisCountInWaterFallFlow.value!,
                mainAxisSpacing: listMode == ListMode.waterfallFlowBig ? 10 : 5,
                crossAxisSpacing: 5,
              ),
        delegate: SliverChildBuilderDelegate(
          (BuildContext context, int index) {
            if (index == galleries.length - 1 && loadingState == LoadingState.idle && handleLoadMore != null) {
              SchedulerBinding.instance.addPostFrameCallback((_) => handleLoadMore());
            }

            final card = EHGalleryWaterFlowCard(
              gallery: galleries[index],
              rank: rankOf?.call(galleries[index]),
              downloaded: hasLegacyDownload(galleries[index]),
              listMode: listMode,
              decorateCover: decorateCover,
              favoriteButton: favoriteButton(galleries[index], index),
              handleTapCard: handleTapCard,
              handleLongPressCard: handleLongPressCard == null ? null : (gallery, position) => handleLongPressCard(gallery, position),
              handleSecondaryTapCard: handleSecondaryTapCard == null ? null : (gallery, position) => handleSecondaryTapCard(gallery, position),
            );
            return decorateCard?.call(galleries[index], index, card) ?? card;
          },
          childCount: galleries.length,
        ),
      ),
    );
  }

  final list = listMode == ListMode.flat || listMode == ListMode.flatWithoutTags || listMode == ListMode.listWithoutTags || listMode == ListMode.listWithTags;
  if (viewport != null) {
    return GalleryViewport(
      key: key,
      controller: viewport,
      galleries: galleries,
      isList: list,
      builder: (controller, sliverKey) => list ? _buildGalleryList(controller, sliverKey: sliverKey) : _buildGalleryWaterfallFlow(sliverKey),
    );
  }
  return list ? _buildGalleryList(null) : _buildGalleryWaterfallFlow(null);
}
