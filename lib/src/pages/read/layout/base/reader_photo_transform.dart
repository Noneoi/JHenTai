import 'dart:math' as math;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/widgets.dart';
import 'package:photo_view/photo_view.dart';
// The pinned fork exposes the painted viewport and its pan limits only on the core.
// ignore: implementation_imports
import 'package:photo_view/src/core/photo_view_core.dart';

/// The same fitted child that PhotoView pans and pinches, including a spread
/// or a scrolled strip. All pointer locations are in the unscaled viewport.
extension ReaderPhotoTransform on PhotoViewCoreState {
  static PhotoViewCoreState of(BuildContext child) => child.findAncestorStateOfType<PhotoViewCoreState>()!;

  static final _temporary = Expando<ReaderPhotoSnapshot>();

  ReaderPhotoSnapshot? get temporaryZoom => _temporary[this];

  ReaderPhotoSnapshot beginTemporaryZoom() => _temporary[this] = ReaderPhotoSnapshot._(this);

  double get readingScale => temporaryZoom?._before.scale ?? scale;

  bool get isMagnified => readingScale > scaleBoundaries.initialScale + precisionErrorTolerance;

  // The custom child fills the viewport. A fitted image can be narrower or
  // shorter, and a fit-width page has its own scrollable behind that child.
  Offset imagePanLimit(Size fitted, double atScale) {
    final view = scaleBoundaries.outerSize;
    double limit(double image, double viewport) => math.max(0, (math.min(image, viewport) * atScale - viewport) / 2);
    return Offset(limit(fitted.width, view.width), limit(fitted.height, view.height));
  }

  Offset boundImagePosition(Offset pan, Offset limit) => Offset(pan.dx.clamp(-limit.dx, limit.dx), pan.dy.clamp(-limit.dy, limit.dy));

  /// Move the reading window towards a physical edge. Even an exhausted axis
  /// consumes the bound key while magnified.
  bool panReadingView(AxisDirection direction, {Size? fitted, ScrollPosition? innerScroll}) {
    if (scale <= scaleBoundaries.initialScale + precisionErrorTolerance) {
      return false;
    }
    onScaleStart(ScaleStartDetails());
    final view = scaleBoundaries.outerSize;
    final delta = switch (direction) {
      AxisDirection.up => Offset(0, view.height * 0.2),
      AxisDirection.down => Offset(0, -view.height * 0.2),
      AxisDirection.left => Offset(view.width * 0.2, 0),
      AxisDirection.right => Offset(-view.width * 0.2, 0),
    };
    final limit = imagePanLimit(fitted ?? view, scale);
    final start = boundImagePosition(position, limit);
    final next = boundImagePosition(start + delta, limit);
    controller.position = clampPosition(position: next);
    // Holding the magnifier preserves the underlying fit-width scroll offset.
    if (temporaryZoom == null && innerScroll != null && delta.dy != 0 && innerScroll.hasContentDimensions) {
      final remainder = delta.dy - (next.dy - start.dy);
      final pixels = (innerScroll.pixels - remainder / scale).clamp(innerScroll.minScrollExtent, innerScroll.maxScrollExtent);
      if (pixels != innerScroll.pixels) {
        innerScroll.jumpTo(pixels);
      }
    }
    return true;
  }

  Offset viewportPoint(Offset global) => (context.findRenderObject()! as RenderBox).globalToLocal(global);

  void zoomAt(Offset global, double target, {PhotoViewControllerValue? from, bool animate = false}) {
    final start = from ?? controller.value;
    final bounds = scaleBoundaries;
    final next = target.clamp(bounds.minScale, bounds.maxScale);
    final pointer = viewportPoint(global) - basePosition.alongSize(bounds.outerSize);
    final ratio = next / (start.scale ?? bounds.initialScale);
    final pan = pointer + (start.position - pointer) * ratio;
    final position = clampPosition(position: pan, scale: next);
    if (animate) {
      animateScale(scale, next);
      animatePosition(this.position, position);
    } else {
      updateMultiple(scale: next, position: position);
    }
  }
}

/// Retains both controller states for the duration of one temporary zoom.
class ReaderPhotoSnapshot {
  ReaderPhotoSnapshot._(this._photo)
      : _before = _photo.controller.value,
        _state = _photo.scaleStateController.scaleState;

  final PhotoViewCoreState _photo;
  final PhotoViewControllerValue _before;
  final PhotoViewScaleState _state;

  void zoomAt(Offset global, double factor) {
    if (_photo.temporaryZoom == this) {
      _photo.zoomAt(global, _before.scale! * factor, from: _before);
    }
  }

  void restore() {
    if (_photo.temporaryZoom != this) {
      return;
    }
    _photo.controller.value = _before;
    _photo.scaleStateController.setInvisibly(_state);
    ReaderPhotoTransform._temporary[_photo] = null;
  }
}
