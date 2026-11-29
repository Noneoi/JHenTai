import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../config/ui_config.dart';
import '../../../model/thumbnail_group.dart';

const double _gutter = 5, _rowGap = 20;

/// Each server group keeps its own columns. Groups above the viewport center
/// grow upwards, while the images still read from top to bottom.
class ThumbnailGroupGrid extends StatefulWidget {
  final ThumbnailGroup group;
  final int? columns;
  final bool waterfall;
  final Widget Function(BuildContext, NumberedThumbnail) itemBuilder;

  const ThumbnailGroupGrid({super.key, required this.group, required this.columns, required this.waterfall, required this.itemBuilder});

  @override
  State<ThumbnailGroupGrid> createState() => _ThumbnailGroupGridState();
}

class _ThumbnailGroupGridState extends State<ThumbnailGroupGrid> {
  // Sliver constraints also change on every scroll. Only these inputs change tile geometry.
  ({ThumbnailGroup group, int? columns, bool waterfall, double width, double caption, bool backwards, bool rtl})? _inputs;
  late Widget _grid;
  late double _captionHeight;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final caption = TextPainter(
      text: TextSpan(text: '0', style: DefaultTextStyle.of(context).style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    _captionHeight = caption.height + 3;
    caption.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(builder: (context, constraints) {
      final inputs = (
        group: widget.group,
        columns: widget.columns,
        waterfall: widget.waterfall,
        width: constraints.crossAxisExtent,
        caption: _captionHeight,
        backwards: constraints.growthDirection == GrowthDirection.reverse,
        rtl: axisDirectionIsReversed(constraints.crossAxisDirection),
      );
      if (inputs != _inputs) {
        _inputs = inputs;
        final columns = math.max(1, inputs.columns ?? (inputs.width / (UIConfig.detailsPageThumbnailWidth + _gutter)).ceil());
        final tileWidth = math.max(0.0, (inputs.width - (columns - 1) * _gutter) / columns);
        _grid = inputs.waterfall ? _waterfall(tileWidth, columns, inputs.backwards, inputs.rtl) : _regularGrid(tileWidth, columns, inputs.backwards);
      }
      return _grid;
    });
  }

  Widget _regularGrid(double tileWidth, int columns, bool backwards) {
    final images = widget.group.images;
    final rows = (images.length + columns - 1) ~/ columns;
    final height = widget.columns == null ? UIConfig.detailsPageThumbnailHeight : tileWidth / UIConfig.detailsPageGridViewCardAspectRatio;
    return SliverGrid.builder(
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisExtent: math.max(height, _captionHeight + 1),
        mainAxisSpacing: _rowGap,
        crossAxisSpacing: _gutter,
      ),
      itemCount: backwards ? rows * columns : images.length,
      itemBuilder: (context, index) {
        // Reverse the rows, keeping the order within each row (including a partially filled last row).
        final source = backwards ? (rows - 1 - index ~/ columns) * columns + index % columns : index;
        return source < images.length ? widget.itemBuilder(context, images[source]) : const SizedBox.shrink();
      },
    );
  }

  Widget _waterfall(double tileWidth, int columns, bool backwards, bool rtl) {
    final layout = _WaterfallLayout(widget.group.images, tileWidth, columns, _captionHeight, backwards, rtl);
    return SliverGrid.builder(
      gridDelegate: layout,
      itemCount: layout.tiles.length,
      itemBuilder: (context, index) => widget.itemBuilder(context, layout.tiles[index].image),
    );
  }
}

typedef _Tile = ({NumberedThumbnail image, SliverGridGeometry geometry});

class _WaterfallLayout extends SliverGridLayout implements SliverGridDelegate {
  final List<_Tile> tiles = [];
  final List<double> _furthestEnd = [];
  final List<double> _starts = [];

  _WaterfallLayout(List<NumberedThumbnail> images, double tileWidth, int columns, double caption, bool backwards, bool rtl) {
    final ends = List.filled(columns, 0.0);
    for (final image in images) {
      final int column = ends.indexOf(ends.reduce(math.min));
      final ratio = (image.thumbnail.thumbHeight ?? 0) / (image.thumbnail.thumbWidth ?? 0);
      final imageHeight = ratio.isFinite && ratio > 0 ? tileWidth * ratio : tileWidth / UIConfig.detailsPageGridViewCardAspectRatio;
      final height = imageHeight.clamp(1.0, UIConfig.waterFallFlowCardMaxHeightBig) + caption;
      tiles.add((
        image: image,
        geometry: SliverGridGeometry(
          scrollOffset: ends[column],
          crossAxisOffset: (rtl ? columns - column - 1 : column) * (tileWidth + _gutter),
          mainAxisExtent: height,
          crossAxisExtent: tileWidth,
        )
      ));
      ends[column] += height + _rowGap;
    }
    if (backwards) {
      final extent = ends.reduce(math.max) - _rowGap;
      for (int i = 0; i < tiles.length; i++) {
        final tile = tiles[i];
        final g = tile.geometry;
        tiles[i] = (
          image: tile.image,
          geometry: SliverGridGeometry(
            scrollOffset: math.max(0, extent - g.trailingScrollOffset),
            crossAxisOffset: g.crossAxisOffset,
            mainAxisExtent: g.mainAxisExtent,
            crossAxisExtent: tileWidth,
          )
        );
      }
      tiles.sort((a, b) => a.geometry.scrollOffset.compareTo(b.geometry.scrollOffset));
    }
    double end = 0;
    for (final tile in tiles) {
      _starts.add(tile.geometry.scrollOffset);
      end = math.max(end, tile.geometry.trailingScrollOffset);
      _furthestEnd.add(end);
    }
  }

  // A tall image can overlap several shorter ones in the next column.
  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) => lowerBound(_furthestEnd, scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) => math.min(tiles.length - 1, lowerBound(_starts, scrollOffset));

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) => index < tiles.length
      ? tiles[index].geometry
      : SliverGridGeometry(scrollOffset: _furthestEnd.last, crossAxisOffset: 0, mainAxisExtent: 0, crossAxisExtent: 0);

  @override
  double computeMaxScrollOffset(int childCount) => _furthestEnd.last;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) => this;

  @override
  bool shouldRelayout(_WaterfallLayout oldDelegate) => oldDelegate != this;
}
