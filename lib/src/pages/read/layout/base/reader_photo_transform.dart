import 'package:flutter/widgets.dart';
import 'package:photo_view/photo_view.dart';
// The pinned fork exposes the painted viewport and its pan limits only on the core.
// ignore: implementation_imports
import 'package:photo_view/src/core/photo_view_core.dart';

/// The same fitted child that PhotoView pans and pinches, including a spread
/// or a scrolled strip. All pointer locations are in the unscaled viewport.
extension ReaderPhotoTransform on PhotoViewCoreState {
  static PhotoViewCoreState of(BuildContext child) => child.findAncestorStateOfType<PhotoViewCoreState>()!;

  ReaderPhotoSnapshot snapshot() => ReaderPhotoSnapshot._(this);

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

  void zoomAt(Offset global, double factor) => _photo.zoomAt(global, _before.scale! * factor, from: _before);

  void restore() {
    _photo.controller.value = _before;
    _photo.scaleStateController.setInvisibly(_state);
  }
}
