import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_list_view/flutter_list_view.dart';

import '../model/gallery.dart';

/// The mounted gallery sliver, including its actual list order and masonry geometry.
class GalleryViewportController {
  _GalleryViewportState? _view;

  List<Gallery> get visibleGalleries => _view?.visibleRows.map((row) => row.gallery).toList() ?? const [];

  ({int index, Gallery gallery})? get firstVisibleRow => _view?.visibleRows.firstOrNull;

  Future<bool> reveal(Gallery gallery, {int? index, required bool Function() isCurrent}) async {
    return await _view?.reveal(gallery, index, isCurrent) ?? false;
  }
}

class GalleryViewport extends StatefulWidget {
  const GalleryViewport({super.key, required this.controller, required this.galleries, required this.isList, required this.builder});

  final GalleryViewportController controller;
  final List<Gallery> galleries;
  final bool isList;
  final Widget Function(FlutterSliverListController listController, Key sliverKey) builder;

  @override
  State<GalleryViewport> createState() => _GalleryViewportState();
}

class _GalleryViewportState extends State<GalleryViewport> {
  final _list = FlutterSliverListController();
  final _sliverKey = GlobalKey();
  List<FlutterListViewItemPosition> _painted = const [];
  Gallery? _firstLayoutRow;

  @override
  void initState() {
    super.initState();
    widget.controller._view = this;
    // The list already collects these positions for painting. Resolve their rows
    // on an explicit save, including a prepend between this frame and the click.
    _list.onPaintItemPositionsCallback = (_, items) => _painted = items;
  }

  @override
  void didUpdateWidget(GalleryViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (identical(oldWidget.controller._view, this)) {
        oldWidget.controller._view = null;
      }
      widget.controller._view = this;
    }
  }

  @override
  void dispose() {
    if (identical(widget.controller._view, this)) {
      widget.controller._view = null;
    }
    _list.onPaintItemPositionsCallback = null;
    _list.dispose();
    super.dispose();
  }

  RenderSliverMultiBoxAdaptor? get _grid {
    final sliver = _sliverKey.currentContext?.findRenderObject();
    return sliver is RenderSliverMultiBoxAdaptor ? sliver : null;
  }

  Iterable<({int index, Gallery gallery})> get visibleRows sync* {
    final source = widget.galleries;
    final first = _firstLayoutRow;
    if (source.isEmpty || first == null) {
      return;
    }
    final shift = identical(source.first, first) ? 0 : source.indexOf(first);
    if (shift < 0) {
      return;
    }
    ({int index, Gallery gallery})? rowAt(int layoutIndex) {
      final index = shift + layoutIndex;
      return index >= 0 && index < source.length && !source[index].blockedByLocalRules ? (index: index, gallery: source[index]) : null;
    }

    if (widget.isList) {
      for (final item in _painted) {
        final row = rowAt(item.index);
        if (row != null) {
          yield row;
        }
      }
      return;
    }
    final grid = _grid;
    if (grid == null || grid.geometry == null) {
      return;
    }
    final top = grid.constraints.scrollOffset;
    final bottom = top + grid.geometry!.paintExtent;
    for (var box = grid.firstChild; box != null; box = grid.childAfter(box)) {
      final offset = grid.childScrollOffset(box);
      if (offset != null && offset < bottom && offset + box.size.height > top) {
        final row = rowAt(grid.indexOf(box));
        if (row != null) {
          yield row;
        }
      }
    }
  }

  Future<bool> reveal(Gallery target, int? knownIndex, bool Function() isCurrent) async {
    final index = knownIndex ?? widget.galleries.indexOf(target);
    if (index < 0 || index >= widget.galleries.length || !identical(widget.galleries[index], target) || !isCurrent()) {
      return false;
    }
    final position = Scrollable.of(context).position;
    if (widget.isList) {
      // A short tail cannot fill the viewport beneath its first card. Lay it
      // out at the legal end, then use its actual box to align as far as possible.
      if (widget.galleries.length - index <= _painted.length && !_painted.any((item) => item.index == index)) {
        position.jumpTo(position.maxScrollExtent);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !widget.isList || !isCurrent()) {
          return false;
        }
      }
      RenderObject? painted;
      if (_painted.any((item) => item.index == index)) {
        _sliverKey.currentContext?.visitChildElements((child) {
          if (child.slot == index) {
            painted = child.renderObject;
          }
        });
      }
      if (painted != null) {
        await position.ensureVisible(painted!, alignment: 0);
      } else {
        _list.jumpToIndex(index);
      }
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && widget.isList && isCurrent() && position.outOfRange) {
        // A short last batch cannot fill a screen below its first row. The
        // sliver's index correction may initially place it past the scroll end.
        position.jumpTo(position.pixels.clamp(position.minScrollExtent, position.maxScrollExtent));
        await WidgetsBinding.instance.endOfFrame;
      }
      return mounted && isCurrent() && visibleRows.any((row) => identical(row.gallery, target));
    }

    // Masonry rows have variable heights. Seek once by the estimated extent, then
    // advance in overlapping viewports until the actual target box is laid out.
    for (var step = 0; step <= widget.galleries.length; step++) {
      final grid = _grid;
      if (!isCurrent() || grid?.firstChild == null || index >= widget.galleries.length || !identical(widget.galleries[index], target)) {
        return false;
      }
      for (var box = grid!.firstChild; box != null; box = grid.childAfter(box)) {
        if (grid.indexOf(box) == index) {
          await position.ensureVisible(box, alignment: 0);
          await WidgetsBinding.instance.endOfFrame;
          return mounted && isCurrent() && visibleRows.any((row) => identical(row.gallery, target));
        }
      }
      final forward = index > grid.indexOf(grid.lastChild!);
      final stride = math.max(1.0, position.viewportDimension * .8);
      final estimate = position.maxScrollExtent * index / widget.galleries.length;
      final next = step == 0 && (forward ? estimate > position.pixels : estimate < position.pixels) ? estimate : position.pixels + (forward ? stride : -stride);
      final offset = next.clamp(position.minScrollExtent, position.maxScrollExtent);
      if (offset == position.pixels) {
        return false;
      }
      position.jumpTo(offset);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) {
        return false;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    _firstLayoutRow = widget.galleries.firstOrNull;
    return widget.builder(_list, _sliverKey);
  }
}
