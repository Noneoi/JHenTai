import 'dart:async';

import 'package:animate_do/animate_do.dart';
import 'package:blur/blur.dart';
import 'package:flutter/material.dart';
import 'package:flutter_rating_bar/flutter_rating_bar.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:waterfall_flow/waterfall_flow.dart';

import '../consts/locale_consts.dart';
import '../utils/date_util.dart';
import 'eh_image.dart';
import 'gallery_favorite_total.dart';
import 'gallery_library_badges.dart';
import 'eh_tag.dart';
import 'eh_gallery_category_tag.dart';
import '../service/read_progress_service.dart';

typedef CardCallback = FutureOr<void> Function(Gallery gallery);
typedef CardContextMenuCallback = void Function(Gallery gallery, Offset position);
typedef GalleryCoverBuilder = Widget Function(Gallery gallery, Widget cover);

class EHGalleryListCard extends StatelessWidget {
  static const _fadeDuration = Duration(milliseconds: 100);

  final Gallery gallery;
  final int? rank;
  final bool downloaded;
  final ListMode listMode;
  final CardCallback handleTapCard;
  final GalleryCoverBuilder? decorateCover;
  final Widget? quickAction;
  final CardContextMenuCallback? handleLongPressCard;
  final CardContextMenuCallback? handleSecondaryTapCard;
  final bool withTags;

  /// Saved cards use the same layout with only the metadata in their snapshot.
  final Widget? savedSource;
  final bool showCover;
  bool get _saved => savedSource != null;
  bool get _hasUploader => gallery.uploader?.isNotEmpty == true;

  const EHGalleryListCard({
    Key? key,
    required this.gallery,
    this.rank,
    required this.downloaded,
    required this.listMode,
    required this.handleTapCard,
    this.decorateCover,
    this.quickAction,
    this.withTags = true,
    this.savedSource,
    this.showCover = true,
    this.handleLongPressCard,
    this.handleSecondaryTapCard,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => handleTapCard(gallery),
      onLongPressStart: handleLongPressCard == null ? null : (details) => handleLongPressCard!(gallery, details.globalPosition),
      onSecondaryTapDown: handleSecondaryTapCard == null ? null : (details) => handleSecondaryTapCard!(gallery, details.globalPosition),
      child: FadeIn(
        duration: _fadeDuration,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: withTags ? UIConfig.galleryCardHeight : UIConfig.galleryCardHeightWithoutTags),
          child: listMode == ListMode.flat || listMode == ListMode.flatWithoutTags ? buildFlatGalleryCard(context) : buildRoundGalleryCard(context),
        ),
      ),
    );
  }

  Widget buildRoundGalleryCard(BuildContext context) {
    final mac = UIConfig.isMacOS;
    final radius = BorderRadius.circular(mac ? 12 : 15);
    return Container(
      decoration: BoxDecoration(
        color: _background(context),
        boxShadow: [
          BoxShadow(
            color: mac ? Colors.black.withValues(alpha: 0.08) : UIConfig.galleryCardShadowColor(context),
            blurRadius: mac ? 5 : 3,
            offset: mac ? const Offset(0, 1) : const Offset(2, 2),
          )
        ],
        borderRadius: radius,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: buildFlatGalleryCard(context),
      ),
    );
  }

  Color _background(BuildContext context) {
    if (!UIConfig.isMacOS || listMode == ListMode.flat || listMode == ListMode.flatWithoutTags) {
      return UIConfig.backGroundColor(context);
    }
    final colors = Theme.of(context).colorScheme;
    return colors.brightness == Brightness.dark ? colors.surfaceContainerLow : colors.surfaceContainerLowest;
  }

  Widget buildFlatGalleryCard(BuildContext context) {
    final infoPadding = UIConfig.isMacOS ? const EdgeInsets.fromLTRB(12, 8, 10, 10) : const EdgeInsets.fromLTRB(6, 6, 10, 5);
    final cardHeight = withTags ? UIConfig.galleryCardHeight : UIConfig.galleryCardHeightWithoutTags;
    List<Widget> children = [
      buildGalleryCardCover(context),
      Expanded(
        child: Padding(
          padding: infoPadding,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: cardHeight - infoPadding.vertical),
            child: buildGalleryCardInfo(context),
          ),
        ),
      ),
    ];

    if (styleSetting.moveCover2RightSide.isTrue) {
      children = children.reversed.toList();
    }

    Widget child = ColoredBox(
      color: _background(context),
      child: Row(children: children),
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

  Widget buildGalleryCardCover(BuildContext context, {double? width, double? height}) {
    final color = UIConfig.galleryCardBackGroundColor(context);
    height ??= withTags ? UIConfig.galleryCardHeight : UIConfig.galleryCardHeightWithoutTags;
    width ??= withTags ? UIConfig.galleryCardCoverWidth : UIConfig.galleryCardCoverWidthWithoutTags;
    Widget placeholder() => Center(child: Icon(Icons.menu_book_rounded, size: 26, color: Theme.of(context).colorScheme.outline));
    if (_saved && (!showCover || gallery.cover.url.isEmpty)) {
      return Container(width: width, height: height, color: color, child: placeholder());
    }
    final cover = EHImage(
      key: _saved ? ValueKey(gallery.cover.url) : null,
      galleryImage: gallery.cover,
      containerColor: color,
      containerHeight: height,
      containerWidth: width,
      heroTag: _saved || gallery.blockedByLocalRules ? null : gallery.cover,
      // Late covers and compact saved rows still need their own fade.
      asyncFadeInDuration: UIConfig.isMacOS && !gallery.blockedByLocalRules ? _fadeDuration : null,
      fit: BoxFit.fitWidth,
      loadingProgressWidgetBuilder: _saved ? (_) => placeholder() : null,
      failedWidgetBuilder:
          _saved ? (state) => Center(child: IconButton(tooltip: 'refresh'.tr, onPressed: state.reLoadImage, icon: const Icon(Icons.refresh_rounded))) : null,
    );
    return decorateCover?.call(gallery, cover) ?? cover;
  }

  Widget buildGalleryCardInfo(BuildContext context) {
    final sections = [
      buildGalleryCardInfoHeader(context),
      if (withTags && gallery.tags.isNotEmpty) buildGalleryCardTagWaterFlow(context),
      if (UIConfig.isMacOS || _saved) ..._macMetadata(context) else buildGalleryInfoFooter(context),
    ];
    return Column(
      mainAxisAlignment: _saved && sections.length == 1 ? MainAxisAlignment.center : MainAxisAlignment.spaceBetween,
      spacing: UIConfig.isMacOS ? 4 : 0,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: sections,
    );
  }

  Widget buildGalleryCardInfoHeader(BuildContext context) {
    final title = Text(
      rank == null ? gallery.title : '#$rank · ${gallery.title}',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: UIConfig.isMacOS
          ? const TextStyle(fontSize: UIConfig.galleryCardTitleSize, height: 1.38, fontWeight: FontWeight.w600)
          : const TextStyle(fontSize: UIConfig.galleryCardTitleSize, height: 1.2),
    );
    if (UIConfig.isMacOS || _saved) {
      final author = gallery.uploader;
      final uploader = author == null || author.isEmpty
          ? null
          : Text(author, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant));
      final actions = quickAction;
      if (actions == null) {
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [title, if (uploader != null) uploader.marginOnly(top: 3)]);
      }
      if (uploader == null && !_saved) {
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: title), actions.marginOnly(left: 4)]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        title,
        Row(children: [Expanded(child: uploader ?? savedSource!), actions.marginOnly(left: 4)]),
      ]);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (quickAction case final button?) Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: title), button]) else title,
        if (gallery.uploader != null)
          Text(
            gallery.uploader!,
            style: TextStyle(fontSize: UIConfig.galleryCardTextSize, color: UIConfig.galleryCardTextColor(context)),
          ).marginOnly(top: 2),
      ],
    );
  }

  Widget buildGalleryCardTagWaterFlow(BuildContext context) {
    List<GalleryTag> mergedList = [];
    gallery.tags.forEach((namespace, galleryTags) {
      mergedList.addAll(galleryTags);
    });
    mergedList.sort((a, b) {
      bool aWatched = a.backgroundColor != null;
      bool bWatched = b.backgroundColor != null;
      if (aWatched && !bWatched) {
        return -1;
      } else if (!aWatched && bWatched) {
        return 1;
      } else {
        return 0;
      }
    });

    final mac = UIConfig.isMacOS || _saved;
    final rows = mac ? (mergedList.length <= 5 ? 1 : 2) : 3;
    final tagHeight = MediaQuery.textScalerOf(context).scale(12).clamp(16.0, double.infinity) + 6;
    return SizedBox(
      height: mac ? rows * (tagHeight + 4) - 4 : UIConfig.galleryCardTagsHeight,
      child: WaterfallFlow.builder(
        scrollDirection: Axis.horizontal,

        /// disable keepScrollOffset because we used [PageStorageKey], which leads to a conflict with this WaterfallFlow
        controller: ScrollController(keepScrollOffset: false),
        gridDelegate: SliverWaterfallFlowDelegateWithFixedCrossAxisCount(
          crossAxisCount: rows,
          mainAxisSpacing: 4,
          crossAxisSpacing: 4,
        ),
        itemCount: mergedList.length,
        itemBuilder: (_, int index) => EHTag(tag: mergedList[index]),
      ).enableMouseDrag(withScrollBar: false),
    );
  }

  List<Widget> _macMetadata(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    final language = LocaleConsts.language2Abbreviation[gallery.language?.toLowerCase()];
    final style = TextStyle(fontSize: UIConfig.galleryCardTextSize, color: color);
    final showRating = !_saved || gallery.rating > 0;
    final showTime = !_saved || gallery.publishTime.isNotEmpty;
    return [
      if (!_saved || _hasUploader || gallery.category.isNotEmpty || language != null || gallery.pageCount != null)
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          spacing: 8,
          overflowSpacing: 4,
          children: [
            Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (!_saved || gallery.category.isNotEmpty) MacGalleryCategory(category: gallery.category),
              if (language != null && language.isNotEmpty) Text(language, style: style),
              if (gallery.pageCount != null) Text('${gallery.pageCount}P', style: style),
            ]),
            if (!_saved) GalleryFavoriteTotalLabel(address: gallery.galleryUrl) else if (_hasUploader) savedSource!,
          ],
        ),
      if (showRating || showTime)
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          spacing: 6,
          overflowSpacing: 4,
          children: [
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (showRating) _buildRatingBar(context),
              if (!_saved) ...[
                if (gallery.pageCount != null) _buildReadingProgress(context).marginOnly(left: 6),
                GalleryLibraryBadges(key: ValueKey(gallery.gid), gid: gallery.gid, color: color),
                if (gallery.isFavorite) _buildFavoriteIcon().marginOnly(left: 2),
              ],
            ]),
            if (showTime) _buildTime(context),
          ],
        ),
    ];
  }

  Widget buildGalleryInfoFooter(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          overflowAlignment: OverflowBarAlignment.start,
          children: [
            IntrinsicWidth(child: EHGalleryCategoryTag(category: gallery.category)),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (gallery.pageCount != null) _buildReadingProgress(context).marginOnly(right: 8),
                if (downloaded) _buildDownloadIcon(context).marginOnly(right: 4),
                if (gallery.isFavorite) _buildFavoriteIcon().marginOnly(right: 4),
                if (gallery.language != null) _buildLanguage(context).marginOnly(right: 4),
                if (gallery.pageCount != null) _buildPageCount(context),
              ],
            ),
          ],
        ),
        const SizedBox(height: 2),
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          overflowAlignment: OverflowBarAlignment.start,
          children: [
            _buildRatingBar(context),
            _buildTime(context),
          ],
        ),
      ],
    );
  }

  Widget _buildRatingBar(BuildContext context) {
    return RatingBar.builder(
      unratedColor: UIConfig.galleryRatingStarUnRatedColor(context),
      initialRating: gallery.rating,
      itemCount: 5,
      allowHalfRating: true,
      itemSize: UIConfig.isMacOS ? 14 : 16,
      ignoreGestures: true,
      itemBuilder: (context, _) => Icon(
        Icons.star,
        color: gallery.hasRated ? UIConfig.galleryRatingStarRatedColor(context) : UIConfig.galleryRatingStarColor,
      ),
      onRatingUpdate: (rating) {},
    );
  }

  Widget _buildReadingProgress(BuildContext context) {
    return GetBuilder<ReadProgressService>(
      init: Get.find<ReadProgressService>(),
      id: '${ReadProgressService.readProgressUpdateId}::${gallery.gid}',
      builder: (_) {
        return FutureBuilder<int>(
          future: readProgressService.getReadProgress(gallery.gid),
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SizedBox.shrink();
            }

            final readIndex = snapshot.data ?? 0;

            double progress = gallery.pageCount != null && gallery.pageCount! > 0 ? ((readIndex + 1) / gallery.pageCount!).clamp(0.0, 1.0) : 0.0;

            // Don't show indicator if no progress
            if (readIndex == 0.0) {
              return const SizedBox.shrink();
            }

            return SizedBox(
              width: UIConfig.galleryCardReadProgressIndicatorSize,
              height: UIConfig.galleryCardReadProgressIndicatorSize,
              child: CircularProgressIndicator(
                value: progress,
                strokeWidth: 2,
                backgroundColor: UIConfig.galleryCardTextColor(context).withValues(alpha: 0.2),
                valueColor: AlwaysStoppedAnimation<Color>(UIConfig.galleryCardTextColor(context)),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildDownloadIcon(BuildContext context) => Icon(Icons.downloading, size: 11, color: UIConfig.galleryCardTextColor(context));

  Widget _buildFavoriteIcon() => Icon(Icons.favorite, size: 11, color: UIConfig.favoriteTagColor[gallery.favoriteTagIndex!]);

  Text _buildPageCount(BuildContext context) =>
      Text(gallery.pageCount.toString() + 'P', style: TextStyle(fontSize: UIConfig.galleryCardTextSize, color: UIConfig.galleryCardTextColor(context)));

  Text _buildLanguage(BuildContext context) {
    return Text(
      LocaleConsts.language2Abbreviation[gallery.language] ?? '',
      style: TextStyle(fontSize: UIConfig.galleryCardTextSize, color: UIConfig.galleryCardTextColor(context)),
    );
  }

  Text _buildTime(BuildContext context) {
    return Text(
      preferenceSetting.showUtcTime.isTrue ? gallery.publishTime : DateUtil.transformUtc2LocalTimeString(gallery.publishTime),
      style: TextStyle(
          fontSize: UIConfig.galleryCardTextSize,
          color: UIConfig.isMacOS ? Theme.of(context).colorScheme.onSurfaceVariant : UIConfig.galleryCardTextColor(context),
          decoration: gallery.isExpunged ? TextDecoration.lineThrough : null),
    );
  }
}
