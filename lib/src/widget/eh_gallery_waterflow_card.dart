import 'dart:collection';
import 'dart:math';

import 'package:animate_do/animate_do.dart';
import 'package:blur/blur.dart';
import 'package:flutter/material.dart';
import 'package:flutter_rating_bar/flutter_rating_bar.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/string_extension.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:waterfall_flow/waterfall_flow.dart';

import '../config/ui_config.dart';
import '../consts/locale_consts.dart';
import '../model/gallery.dart';
import '../model/gallery_tag.dart';
import 'eh_gallery_category_tag.dart';
import 'eh_gallery_list_card_.dart';
import 'eh_image.dart';
import 'gallery_favorite_total.dart';
import 'gallery_library_badges.dart';

class EHGalleryWaterFlowCard extends StatelessWidget {
  final Gallery gallery;
  final int? rank;
  final bool downloaded;
  final ListMode listMode;
  final CardCallback handleTapCard;
  final GalleryCoverBuilder? decorateCover;
  final Widget? quickAction;
  final bool hasMultipleQuickActions;
  final CardContextMenuCallback? handleLongPressCard;
  final CardContextMenuCallback? handleSecondaryTapCard;

  const EHGalleryWaterFlowCard({
    Key? key,
    required this.gallery,
    this.rank,
    required this.downloaded,
    required this.listMode,
    required this.handleTapCard,
    this.decorateCover,
    this.quickAction,
    this.hasMultipleQuickActions = false,
    this.handleLongPressCard,
    this.handleSecondaryTapCard,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => handleTapCard(gallery),
      onLongPressStart: handleLongPressCard == null ? null : (details) => handleLongPressCard!(gallery, details.globalPosition),
      onSecondaryTapDown: handleSecondaryTapCard == null ? null : (details) => handleSecondaryTapCard!(gallery, details.globalPosition),
      child: FadeIn(child: _buildCard(context)),
    );
  }

  Widget _buildCard(BuildContext context) {
    Widget child = Card(
      elevation: UIConfig.isMacOS ? 0 : null,
      clipBehavior: UIConfig.isMacOS ? Clip.antiAlias : null,
      child: listMode == ListMode.waterfallFlowSmall
          ? _buildSmallCard(context)
          : listMode == ListMode.waterfallFlowMedium
              ? _buildMediumCard(context)
              : _buildBigCard(context),
    );

    if (gallery.blockedByLocalRules) {
      child = Blur(
        blur: 8,
        blurColor: UIConfig.backGroundColor(context),
        colorOpacity: 0.7,
        child: child,
        overlay: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.cancel_outlined, size: UIConfig.galleryCardFilteredIconSize, color: UIConfig.onBackGroundColor(context)),
            Text('filtered'.tr, style: TextStyle(color: UIConfig.onBackGroundColor(context))),
          ],
        ),
      );
    }

    return child;
  }

  Widget _buildSmallCard(BuildContext context) {
    return Stack(
      children: [
        _buildCover(context),
        if (UIConfig.isMacOS)
          PositionedDirectional(
            start: 0,
            end: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black54]),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(7, 18, 7, 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Flexible(
                    flex: 2,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      FittedBox(fit: BoxFit.scaleDown, child: GalleryLibraryBadges(key: ValueKey(gallery.gid), gid: gallery.gid, onCover: true)),
                      FittedBox(fit: BoxFit.scaleDown, child: GalleryFavoriteTotalLabel(address: gallery.galleryUrl, compact: true, onCover: true)),
                    ]),
                  ),
                  Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: _buildLanguageChip())),
                ]),
              ),
            ),
          )
        else
          Positioned(bottom: 4, right: 4, child: _buildLanguageChip()),
      ],
    );
  }

  Widget _buildMediumCard(BuildContext context) {
    return Column(
      children: [
        Stack(
          children: [
            _buildCover(context),
            Positioned(bottom: 4, right: 4, child: _buildLanguageChip()),
          ],
        ),
        _buildRatingAndDetails(context).paddingOnly(top: 2, bottom: 2, left: 6, right: 6),
      ],
    );
  }

  Widget _buildBigCard(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildCover(context),
        const SizedBox(height: 6),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (UIConfig.isMacOS) _buildTitle().marginOnly(bottom: 6),
            _buildRatingAndDetails(context),
            if (!UIConfig.isMacOS) _buildTitle().marginOnly(top: 4, left: 2),
            if (gallery.tags.isNotEmpty) _buildTags().marginOnly(top: 4),
          ],
        ).paddingOnly(bottom: 6, left: 6, right: 6)
      ],
    );
  }

  Widget _buildRatingAndDetails(BuildContext context) {
    final big = listMode == ListMode.waterfallFlowBig;
    final rating = _buildRatingBar(context);
    final details = [
      if (UIConfig.isMacOS)
        GalleryLibraryBadges(key: ValueKey(gallery.gid), gid: gallery.gid)
      else if (downloaded)
        _buildDownloadIcon().marginOnly(right: big ? 0 : 2),
      if (gallery.isFavorite) _buildFavoriteIcon().marginOnly(left: big ? 2 : 0, right: big ? 0 : 2),
      if (big && !UIConfig.isMacOS) _buildCategory().marginOnly(left: 4, right: 4),
      if (big && gallery.language != null) _buildLanguage().marginOnly(right: 2),
      if (gallery.pageCount != null) _buildPageCount(),
    ];
    if (UIConfig.isMacOS) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          children: [
            if (big) MacGalleryCategory(category: gallery.category) else rating,
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: details),
          ],
        ),
        const SizedBox(height: 3),
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          children: [
            if (big) rating,
            GalleryFavoriteTotalLabel(address: gallery.galleryUrl, compact: true),
          ],
        ),
      ]);
    }
    if (decorateCover == null) {
      return Row(children: [rating, const Spacer(), ...details]);
    }
    return OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      overflowSpacing: 2,
      children: [
        rating,
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: details),
      ],
    );
  }

  Widget _buildCover(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        FittedSizes fittedSizes = applyBoxFit(
          BoxFit.fitWidth,
          Size(gallery.cover.width ?? 150.0, gallery.cover.height ?? 200.0),
          Size(
            constraints.maxWidth,
            min(
              constraints.maxHeight,
              listMode == ListMode.waterfallFlowBig ? UIConfig.waterFallFlowCardMaxHeightBig : UIConfig.waterFallFlowCardMaxHeightSmall,
            ),
          ),
        );

        final cover = EHImage(
          galleryImage: gallery.cover,
          containerHeight: fittedSizes.destination.height,
          containerWidth: fittedSizes.destination.width,
          containerColor: UIConfig.waterFallFlowCardBackGroundColor(context),
          heroTag: gallery.blockedByLocalRules ? null : gallery.cover,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(listMode == ListMode.waterfallFlowBig ? 12 : 8),
            topRight: Radius.circular(listMode == ListMode.waterfallFlowBig ? 12 : 8),
            bottomLeft: Radius.circular(listMode == ListMode.waterfallFlowBig || listMode == ListMode.waterfallFlowMedium ? 0 : 8),
            bottomRight: Radius.circular(listMode == ListMode.waterfallFlowBig || listMode == ListMode.waterfallFlowMedium ? 0 : 8),
          ),
        );
        final decorated = decorateCover?.call(gallery, cover) ?? cover;
        if (quickAction case final button?) {
          if (((decorateCover != null || hasMultipleQuickActions) && constraints.maxWidth < 88) || fittedSizes.destination.height < 56) {
            // Let actions wrap above short or narrow covers without clipping them or covering badges.
            return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [button, decorated]);
          }
          return Stack(children: [decorated, PositionedDirectional(top: 4, end: 4, child: button)]);
        }
        return decorated;
      },
    );
  }

  Widget _buildLanguageChip() {
    final language = LocaleConsts.language2Abbreviation[gallery.language] ?? '';
    final color = UIConfig.galleryCategoryColor[gallery.category] ?? Colors.grey;
    if (UIConfig.isMacOS && language.isEmpty && rank == null) {
      return const SizedBox.shrink();
    }
    return Container(
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(12)),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      constraints: const BoxConstraints(minWidth: 12),
      child: Center(
        child: Text(
          rank == null ? language : ['#$rank', if (language.isNotEmpty) language].join(' · '),
          semanticsLabel: rank == null
              ? null
              : [
                  'rankPosition'.trParams({'rank': '$rank'}),
                  if (language.isNotEmpty) language
                ].join(', '),
          style: TextStyle(fontSize: 9, color: UIConfig.waterFallFlowCardLanguageChipTextColor(color)),
        ),
      ),
    );
  }

  Widget _buildDownloadIcon() => const Icon(Icons.download, size: 10);

  Widget _buildFavoriteIcon() => Icon(Icons.favorite, size: 10, color: UIConfig.favoriteTagColor[gallery.favoriteTagIndex!]);

  Widget _buildPageCount() => Text(gallery.pageCount.toString() + 'P', style: const TextStyle(fontSize: 9));

  Widget _buildLanguage() => Text(LocaleConsts.language2Abbreviation[gallery.language] ?? '', style: const TextStyle(fontSize: 9));

  Widget _buildRatingBar(BuildContext context) {
    return RatingBar.builder(
      unratedColor: UIConfig.galleryRatingStarUnRatedColor(context),
      initialRating: gallery.rating,
      itemCount: 5,
      allowHalfRating: true,
      itemSize: 11,
      ignoreGestures: true,
      itemBuilder: (context, _) => Icon(Icons.star, color: gallery.hasRated ? UIConfig.galleryRatingStarRatedColor(context) : UIConfig.galleryRatingStarColor),
      onRatingUpdate: (_) {},
    );
  }

  Widget _buildCategory() {
    final category = EHGalleryCategoryTag(
      category: gallery.category,
      textStyle: const TextStyle(fontSize: 8, color: UIConfig.galleryCategoryTagTextColor),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
    );
    return decorateCover == null && !UIConfig.isMacOS ? category : IntrinsicWidth(child: category);
  }

  Widget _buildTitle() {
    return Text(
      rank == null ? gallery.title.breakWord : '#$rank · ${gallery.title.breakWord}',
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: UIConfig.waterFallFlowCardTitleSize, height: 1.2),
    );
  }

  Widget _buildTags() {
    return WaterFallFlowCardTagWaterFlow(tags: gallery.tags);
  }
}

class WaterFallFlowCardTagWaterFlow extends StatelessWidget {
  final LinkedHashMap<String, List<GalleryTag>> tags;

  const WaterFallFlowCardTagWaterFlow({Key? key, required this.tags}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    List<GalleryTag> mergedList = [];
    tags.forEach((_, galleryTags) {
      mergedList.addAll(galleryTags);
    });

    return LayoutBuilder(builder: (_, constraints) {
      int computeRows = _computeRows(mergedList, constraints.maxWidth);
      return SizedBox(
        height: UIConfig.waterFallFlowCardTagsMaxHeight * computeRows,
        child: WaterfallFlow.builder(
          scrollDirection: Axis.horizontal,
          shrinkWrap: true,

          /// disable keepScrollOffset because we used [PageStorageKey], which leads to a conflict with this WaterfallFlow
          controller: ScrollController(keepScrollOffset: false),
          gridDelegate: SliverWaterfallFlowDelegateWithFixedCrossAxisCount(
            crossAxisCount: computeRows,
            mainAxisSpacing: 4,
            crossAxisSpacing: 4,
          ),
          itemCount: mergedList.length,
          itemBuilder: (_, int index) => WaterFallFlowTag(galleryTag: mergedList[index]),
        ).enableMouseDrag(withScrollBar: false),
      );
    });
  }

  int _computeRows(List<GalleryTag> mergedList, double maxWidth) {
    return min((mergedList.length / (maxWidth / 32)).ceil(), 3);
  }
}

class WaterFallFlowTag extends StatelessWidget {
  const WaterFallFlowTag({Key? key, required this.galleryTag}) : super(key: key);

  final GalleryTag galleryTag;

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: galleryTag.backgroundColor ?? UIConfig.ehTagBackGroundColor(context),
        borderRadius: BorderRadius.circular(6),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Text(
        galleryTag.tagData.tagName ?? galleryTag.tagData.key,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: UIConfig.waterFallFlowCardTagTextSize,
          height: 1,
          color: galleryTag.color ?? UIConfig.ehTagTextColor(context),
        ),
      ),
    );
  }
}
