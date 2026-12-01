import 'package:flutter/widgets.dart';
import 'package:photo_view/photo_view.dart';
// The pinned PhotoView fork exposes its live viewport and pan limits on the core.
import 'package:photo_view/src/core/photo_view_core.dart';

/// The same fitted child that PhotoView pans and pinches, including a spread
/// or a scrolled strip. All pointer locations are in the unscaled viewport.
extension ReaderPhotoTransform on PhotoViewCoreState {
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
