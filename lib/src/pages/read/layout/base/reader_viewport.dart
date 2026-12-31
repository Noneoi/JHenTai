import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'reader_photo_transform.dart';

/// Combines the physical pages painted in one frame. A long list jump can
/// briefly paint two instances of the same page while the lists cross-fade.
class ReaderViewport {
  ReaderViewport({required this.pageCount, required void Function(List<int> visible, int? readIndex) onChanged}) : _onChanged = onChanged;

  final int pageCount;
  void Function(List<int> visible, int? readIndex)? _onChanged;
  final key = GlobalKey();
  final _mountedPages = <_RenderReaderPage>{};
  final _visible = <_RenderReaderPage, ({int index, bool readable})>{};
  bool _scheduled = false;

  /// Both pages in a spread share a PhotoView, as do visible pages in a
  /// continuous strip. Prefer the current visible original, then the first
  /// visible decoded page in reading order.
  bool panVisible(int preferred, AxisDirection direction, {int? spreadIndex}) {
    _RenderReaderPage? target;
    for (final page in _visible.keys) {
      if (page.decoded == null || !page.attached || page.spreadIndex != spreadIndex) {
        continue;
      }
      if (page.index == preferred) {
        target = page;
        break;
      }
      if (target == null || page.index < target.index) {
        target = page;
      }
    }
    if (target != null) {
      return ReaderPhotoTransform.of(target.context).panReadingView(direction);
    }
    // A zoomed strip or spread can show just a gutter. Its own mounted
    // originals still identify the transform that can bring it back.
    final surface = _mountedPages.where((page) => page.spreadIndex == spreadIndex);
    final decoded = surface.firstWhereOrNull((page) => page.decoded != null);
    if (decoded != null) {
      return ReaderPhotoTransform.of(decoded.context).panReadingView(direction);
    }
    final placeholder = surface.firstOrNull;
    return placeholder != null && ReaderPhotoTransform.of(placeholder.context).isMagnified;
  }

  // The published list positions can still describe the placeholders.
  // Measure the current render object in the list which owns this turn.
  double? listOffset(int index, ScrollPosition position) {
    for (final page in _mountedPages) {
      if (page.index != index || !page.attached || !page.hasSize || Scrollable.maybeOf(page.context)?.position != position) {
        continue;
      }
      final viewport = RenderAbstractViewport.maybeOf(page);
      if (viewport != null) {
        final offset = viewport.getOffsetToReveal(page, 0).offset;
        if (offset.isFinite) {
          return offset;
        }
      }
    }
    return null;
  }

  // The indexed list lays out at least two screens on either side for
  // jumps. Use its actual cells, including unfitted placeholders, for the
  // smaller online preload window. Never infer a screen from a page count.
  Set<int> listPreloadWindow(ScrollPosition position, int screens) {
    final extent = position.viewportDimension;
    final margin = extent * screens;
    final vertical = position.axis == Axis.vertical;
    final indices = <int>{};
    for (final page in _mountedPages) {
      if (!page.attached || !page.hasSize || Scrollable.maybeOf(page.context)?.position != position) {
        continue;
      }
      final viewport = RenderAbstractViewport.maybeOf(page);
      if (viewport == null) {
        continue;
      }
      final offset = page.localToGlobal(Offset.zero, ancestor: viewport);
      final start = vertical ? offset.dy : offset.dx;
      final end = start + (vertical ? page.size.height : page.size.width);
      if (start < extent + margin && end > -margin) {
        indices.add(page.index);
      }
    }
    return indices;
  }

  void dispose() {
    _onChanged = null;
    _mountedPages.clear();
    _visible.clear();
  }

  void _report(_RenderReaderPage page, {required bool visible, bool readable = false}) {
    if (_onChanged == null) {
      return;
    }
    if (visible) {
      final entry = (index: page.index, readable: readable);
      if (_visible[page] == entry) {
        return;
      }
      _visible[page] = entry;
    } else if (_visible.remove(page) == null) {
      return;
    }

    if (_scheduled) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      final onChanged = _onChanged;
      if (onChanged == null) {
        return;
      }
      final pages = _visible.values;
      final indices = pages.map((page) => page.index).toSet().toList()..sort();
      final readable = pages.where((page) => page.readable).map((page) => page.index);
      final last = pageCount - 1;
      onChanged(indices, readable.contains(last) ? last : readable.minOrNull);
    });
  }
}

/// Includes loading placeholders in the visible set. Once decoded, measure the
/// fitted image itself, which may occupy only part of the original cell.
class ReaderPageRegion extends SingleChildRenderObjectWidget {
  const ReaderPageRegion({super.key, required this.viewport, required this.index, this.spreadIndex, required this.rightToLeft, required super.child});

  final ReaderViewport viewport;
  final int index;
  final int? spreadIndex;
  final bool rightToLeft;

  @override
  _RenderReaderPage createRenderObject(BuildContext context) => _RenderReaderPage(context, viewport, index, spreadIndex, rightToLeft);

  @override
  void updateRenderObject(BuildContext context, _RenderReaderPage renderObject) {
    renderObject
      ..index = index
      ..spreadIndex = spreadIndex
      ..rightToLeft = rightToLeft;
  }
}

class _RenderReaderPage extends RenderProxyBox {
  _RenderReaderPage(this.context, this.viewport, this.index, this.spreadIndex, this.rightToLeft);

  final BuildContext context;
  final ReaderViewport viewport;
  int index;
  int? spreadIndex;
  bool rightToLeft;
  _RenderDecodedReaderImage? decoded;
  VoidCallback? _removeObserver;

  @override
  void paint(PaintingContext context, Offset offset) {
    _removeObserver?.call();
    _removeObserver = context.addCompositionCallback(_observe);
    super.paint(context, offset);
  }

  // Only painted regions have composition observers. Keep their ancestry
  // between frames so a retained layer can move or zoom without re-layout.
  final _ancestors = <RenderObject>[];
  final _transform = Matrix4.identity();

  void _observe(Layer layer) {
    if (!attached || !layer.attached) {
      viewport._report(this, visible: false);
      return;
    }
    final frame = viewport.key.currentContext?.findRenderObject();
    final image = decoded ?? this;
    if (frame is! RenderBox || !frame.hasSize || !image.hasSize) {
      viewport._report(this, visible: false);
      return;
    }

    if (_ancestors.isEmpty || _ancestors.first != image || _ancestors.last != frame) {
      _ancestors.clear();
      for (RenderObject? node = image; node != null; node = node.parent) {
        _ancestors.add(node);
        if (node == frame) {
          break;
        }
      }
      if (_ancestors.last != frame) {
        viewport._report(this, visible: false);
        return;
      }
    }
    Rect clip = frame.paintBounds;
    _transform.setIdentity();
    for (int i = _ancestors.length - 1; i > 0; i--) {
      final parent = _ancestors[i];
      final child = _ancestors[i - 1];
      if (!parent.paintsChild(child)) {
        viewport._report(this, visible: false);
        return;
      }
      final parentClip = parent.describeApproximatePaintClip(child);
      if (parentClip != null) {
        clip = clip.intersect(MatrixUtils.transformRect(_transform, parentClip));
      }
      parent.applyPaintTransform(child, _transform);
    }
    final bounds = MatrixUtils.transformRect(_transform, image.paintBounds);
    final visible = bounds.intersect(clip);
    if (!visible.isEmpty) {
      decoded?.onDisplaySize?.call(bounds.size);
    }
    final readable = decoded != null && (index != viewport.pageCount - 1 || _atEnd(bounds, visible, frame.size));
    viewport._report(this, visible: !visible.isEmpty, readable: readable);
  }

  bool _atEnd(Rect bounds, Rect visible, Size viewportSize) {
    // Rendering transforms can put an aligned edge a fraction of a pixel out.
    const epsilon = precisionErrorTolerance;
    final atHorizontalEnd = rightToLeft ? visible.left - bounds.left <= epsilon : bounds.right - visible.right <= epsilon;
    final fullWidth = visible.width + epsilon >= bounds.width;
    final fullHeight = visible.height + epsilon >= bounds.height;
    return (fullWidth || (bounds.width > viewportSize.width && atHorizontalEnd)) &&
        (fullHeight || (bounds.height > viewportSize.height && bounds.bottom - visible.bottom <= epsilon));
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    viewport._mountedPages.add(this);
  }

  @override
  void detach() {
    viewport._mountedPages.remove(this);
    _removeObserver?.call();
    _removeObserver = null;
    _ancestors.clear();
    viewport._report(this, visible: false);
    super.detach();
  }
}

/// Present only while the decoder's current frame is displayed at its fitted size.
class DecodedReaderImage extends SingleChildRenderObjectWidget {
  const DecodedReaderImage({super.key, this.onDisplaySize, required super.child});

  final ValueChanged<Size>? onDisplaySize;

  @override
  _RenderDecodedReaderImage createRenderObject(BuildContext context) => _RenderDecodedReaderImage()..onDisplaySize = onDisplaySize;

  @override
  void updateRenderObject(BuildContext context, _RenderDecodedReaderImage renderObject) => renderObject.onDisplaySize = onDisplaySize;
}

class _RenderDecodedReaderImage extends RenderProxyBox {
  _RenderReaderPage? _page;
  ValueChanged<Size>? onDisplaySize;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    RenderObject? node = parent;
    while (node != null && node is! _RenderReaderPage) {
      node = node.parent;
    }
    _page = node as _RenderReaderPage?;
    _page?.decoded = this;
    _page?._ancestors.clear();
  }

  @override
  void detach() {
    if (_page?.decoded == this) {
      _page?.decoded = null;
      _page?._ancestors.clear();
    }
    _page = null;
    super.detach();
  }
}
