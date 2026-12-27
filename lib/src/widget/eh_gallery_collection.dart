import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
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

IconButton galleryCardAction(
  BuildContext context, {
  Key? key,
  required String tooltip,
  required IconData icon,
  required VoidCallback? onPressed,
  bool destructive = false,
  bool overlay = false,
  bool compact = true,
}) {
  final colors = Theme.of(context).colorScheme;
  return IconButton(
    key: key,
    tooltip: tooltip,
    icon: Icon(icon, size: 18),
    style: IconButton.styleFrom(
      visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
      minimumSize: compact ? null : const Size.square(44),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: colors.onSurfaceVariant,
      hoverColor: (destructive ? colors.error : colors.primary).withValues(alpha: .14),
      backgroundColor: overlay ? colors.surface.withValues(alpha: .93) : null,
    ),
    onPressed: onPressed,
  );
}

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
  void Function(Gallery row, int index, {required bool remove})? chooseFavorite,
  void Function(Gallery row, int index)? addToReadLater,
  CardContextMenuCallback? handleLongPressCard,
  CardContextMenuCallback? handleSecondaryTapCard,
  VoidCallback? handleLoadMore,
}) {
  final list = listMode == ListMode.flat || listMode == ListMode.flatWithoutTags || listMode == ListMode.listWithoutTags || listMode == ListMode.listWithTags;

  bool hasLegacyDownload(Gallery gallery) =>
      !UIConfig.isMacOS && (galleryDownloadService.containGallery(gallery.gid) || archiveDownloadService.containArchive(gallery.gid));

  Widget? quickAction(Gallery row, int index) {
    if (row.blockedByLocalRules) {
      return null;
    }
    Widget button(String id, String label, IconData icon, VoidCallback action) => galleryCardAction(
          context,
          key: ValueKey('gallery-$id-card-$index-${row.gid}'),
          tooltip: '${label.tr}\n${row.title}',
          icon: icon,
          destructive: id == 'remove-favorite',
          overlay: !list,
          onPressed: action,
        );

    if (chooseFavorite != null) {
      final folder = row.isFavorite ? Icons.folder_special : Icons.folder_special_outlined;
      return Wrap(alignment: WrapAlignment.end, spacing: 4, runSpacing: 4, children: [
        button('favorite', 'chooseFavoriteFolder', folder, () => chooseFavorite(row, index, remove: false)),
        button('remove-favorite', 'removeFromFavorites', Icons.heart_broken_outlined, () => chooseFavorite(row, index, remove: true)),
      ]);
    }
    return addToReadLater == null ? null : button('read-later', 'addToReadLater', Icons.bookmark_add_outlined, () => addToReadLater(row, index));
  }

  Widget interactiveCard(Gallery gallery, Widget card, {required double radius}) {
    if (!UIConfig.isMacOS || gallery.blockedByLocalRules) {
      return card;
    }
    return _MacGalleryCardTarget(radius: radius, onOpen: () => handleTapCard(gallery), child: card);
  }

  Widget _buildGalleryList(FlutterSliverListController? controller, {Key? sliverKey}) {
    // Align covers in mixed results. Minimal listings have no tag area to reserve.
    final withTags = (listMode == ListMode.listWithTags || listMode == ListMode.flat) && (!UIConfig.isMacOS || galleries.any((row) => row.tags.isNotEmpty));

    /// use FlutterSliverList to [keepPosition] when insert items at top
    return FlutterSliverList(
      key: sliverKey ?? key,
      controller: controller,
      delegate: FlutterListViewDelegate(
        (_, int index) {
          if (index == galleries.length - 1 && loadingState == LoadingState.idle && handleLoadMore != null) {
            SchedulerBinding.instance.addPostFrameCallback((_) => handleLoadMore());
          }
          final card = EHGalleryListItem(
            card: EHGalleryListCard(
              gallery: galleries[index],
              rank: rankOf?.call(galleries[index]),
              downloaded: hasLegacyDownload(galleries[index]),
              listMode: listMode,
              decorateCover: decorateCover,
              quickAction: quickAction(galleries[index], index),
              handleTapCard: (gallery) => handleTapCard(gallery),
              handleLongPressCard: handleLongPressCard == null ? null : (gallery, position) => handleLongPressCard(gallery, position),
              handleSecondaryTapCard: handleSecondaryTapCard == null ? null : (gallery, position) => handleSecondaryTapCard(gallery, position),
              withTags: withTags,
            ),
          );
          return decorateCard?.call(galleries[index], index, card) ?? card;
        },
        childCount: galleries.length,
        keepPosition: true,
        onItemKey: (index) => galleries[index].galleryUrl.url,
        preferItemHeight:
            (UIConfig.isMacOS ? withTags : listMode == ListMode.listWithTags) ? UIConfig.galleryCardHeight : UIConfig.galleryCardHeightWithoutTags,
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

            final card = interactiveCard(
                galleries[index],
                EHGalleryWaterFlowCard(
                  gallery: galleries[index],
                  rank: rankOf?.call(galleries[index]),
                  downloaded: hasLegacyDownload(galleries[index]),
                  listMode: listMode,
                  decorateCover: decorateCover,
                  quickAction: quickAction(galleries[index], index),
                  hasMultipleQuickActions: chooseFavorite != null,
                  handleTapCard: handleTapCard,
                  handleLongPressCard: handleLongPressCard == null ? null : (gallery, position) => handleLongPressCard(gallery, position),
                  handleSecondaryTapCard: handleSecondaryTapCard == null ? null : (gallery, position) => handleSecondaryTapCard(gallery, position),
                ),
                radius: 12);
            return decorateCard?.call(galleries[index], index, card) ?? card;
          },
          childCount: galleries.length,
        ),
      ),
    );
  }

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

/// List spacing, keyboard activation and hover treatment shared with local cards.
class EHGalleryListItem extends StatelessWidget {
  const EHGalleryListItem({super.key, required this.card});

  final EHGalleryListCard card;

  @override
  Widget build(BuildContext context) {
    final flat = card.listMode == ListMode.flat || card.listMode == ListMode.flatWithoutTags;
    return Container(
      decoration: flat
          ? BoxDecoration(
              color: UIConfig.backGroundColor(context),
              border: Border(bottom: BorderSide(width: 0.5, color: Theme.of(context).dividerColor)),
            )
          : null,
      padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 10),
      child: !UIConfig.isMacOS || card.gallery.blockedByLocalRules
          ? card
          : _MacGalleryCardTarget(radius: flat ? 0 : 12, onOpen: () => card.handleTapCard(card.gallery), child: card),
    );
  }
}

class _MacGalleryCardTarget extends StatefulWidget {
  const _MacGalleryCardTarget({required this.child, required this.radius, required this.onOpen});

  final Widget child;
  final double radius;
  final VoidCallback onOpen;

  @override
  State<_MacGalleryCardTarget> createState() => _MacGalleryCardTargetState();
}

class _MacGalleryCardTargetState extends State<_MacGalleryCardTarget> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowHoverHighlight: (value) => setState(() => _hover = value),
      onShowFocusHighlight: (value) => setState(() => _focus = value),
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space, includeRepeats: false): ActivateIntent(),
      },
      actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onOpen())},
      // Paint feedback above opaque covers, keeping the expensive child unchanged.
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          color: _hover ? primary.withValues(alpha: .06) : null,
          border: _focus ? Border.all(color: primary, width: 2) : null,
          borderRadius: BorderRadius.circular(widget.radius),
        ),
        child: widget.child,
      ),
    );
  }
}
