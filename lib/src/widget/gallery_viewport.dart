import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_list_view/flutter_list_view.dart';

import '../model/gallery.dart';

/// The mounted gallery sliver, including its actual list order and masonry geometry.
class GalleryViewportController {
  _GalleryViewportState? _view;

  List<Gallery> get visibleGalleries => _view?.visibleGalleries ?? const [];

  Future<bool> reveal(Gallery gallery, {required bool Function() isCurrent}) async {
    return await _view?.reveal(gallery, isCurrent) ?? false;
  }
}

class GalleryViewport extends StatefulWidget {
  const GalleryViewport({super.key, required this.controller, required this.galleries, required this.isList, required this.builder});

  final GalleryViewportController controller;
  final List<Gallery> galleries;
  final bool isList;
  final Widget Function(FlutterSliverListController listController, Key gridKey) builder;

  @override
  State<GalleryViewport> createState() => _GalleryViewportState();
}

class _GalleryViewportState extends State<GalleryViewport> {
  final _list = FlutterSliverListController();
  final _gridKey = GlobalKey();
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

  RenderSliverMultiBoxAdaptor? get _grid => _gridKey.currentContext?.findRenderObject() as RenderSliverMultiBoxAdaptor?;

  List<Gallery> get visibleGalleries {
    final source = widget.galleries;
    final first = _firstLayoutRow;
    if (source.isEmpty || first == null) {
      return [];
    }
    final shift = identical(source.first, first) ? 0 : source.indexOf(first);
    if (shift < 0) {
      return [];
    }
    final rows = <Gallery>[];
    void include(int layoutIndex) {
      final index = shift + layoutIndex;
      if (index >= 0 && index < source.length && !source[index].blockedByLocalRules) {
        rows.add(source[index]);
      }
    }

    if (widget.isList) {
      for (final item in _painted) {
        include(item.index);
      }
      return rows;
    }
    final grid = _grid;
    if (grid == null || grid.geometry == null) {
      return [];
    }
    final top = grid.constraints.scrollOffset;
    final bottom = top + grid.geometry!.paintExtent;
    for (var box = grid.firstChild; box != null; box = grid.childAfter(box)) {
      final offset = grid.childScrollOffset(box);
      if (offset != null && offset < bottom && offset + box.size.height > top) {
        include(grid.indexOf(box));
      }
    }
    return rows;
  }

  Future<bool> reveal(Gallery target, bool Function() isCurrent) async {
    final index = widget.galleries.indexOf(target);
    if (index < 0 || !isCurrent()) {
      return false;
    }
    if (widget.isList) {
      _list.jumpToIndex(index);
      await WidgetsBinding.instance.endOfFrame;
      return mounted && isCurrent() && visibleGalleries.contains(target);
    }

    // Masonry rows have variable heights. Seek once by the estimated extent, then
    // advance in overlapping viewports until the actual target box is laid out.
    final position = Scrollable.of(context).position;
    for (var step = 0; step <= widget.galleries.length; step++) {
      final grid = _grid;
      if (!isCurrent() || grid?.firstChild == null || index >= widget.galleries.length || !identical(widget.galleries[index], target)) {
        return false;
      }
      for (var box = grid!.firstChild; box != null; box = grid.childAfter(box)) {
        if (grid.indexOf(box) == index) {
          await position.ensureVisible(box, alignment: 0);
          await WidgetsBinding.instance.endOfFrame;
          return mounted && isCurrent() && visibleGalleries.contains(target);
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
    return widget.builder(_list, _gridKey);
  }
}
