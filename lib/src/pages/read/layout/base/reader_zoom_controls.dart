import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/src/core/photo_view_core.dart';
import 'package:photo_view/src/core/photo_view_gesture_detector.dart';

import 'reader_photo_transform.dart';

/// Uses the fork's combined recognizer so a second tap can still turn into
/// a one-finger drag. PhotoView continues to handle ordinary pan and pinch.
class ReaderZoomControls extends StatefulWidget {
  const ReaderZoomControls({super.key, required this.doubleTapFactor, required this.tapDrag, required this.child});

  final double? doubleTapFactor;
  final bool tapDrag;
  final Widget child;

  @override
  State<ReaderZoomControls> createState() => _ReaderZoomControlsState();
}

class _ReaderZoomControlsState extends State<ReaderZoomControls> {
  Offset? _doubleTapPoint;

  PhotoViewCoreState get _photo => context.findAncestorStateOfType<PhotoViewCoreState>()!;

  void _doubleTap() {
    final photo = _photo;
    final point = _doubleTapPoint!;
    final fit = photo.scaleBoundaries.initialScale;
    final zoomIn = photo.scaleStateController.scaleState == PhotoViewScaleState.initial;
    photo.onScaleStart(ScaleStartDetails(focalPoint: point));
    photo.scaleStateController.setInvisibly(zoomIn ? PhotoViewScaleState.zoomedIn : PhotoViewScaleState.initial);
    photo.zoomAt(point, zoomIn ? fit * widget.doubleTapFactor! : fit, animate: true);
    _doubleTapPoint = null;
  }

  void _dragStart(TapDragZoomStartDetails details) {
    final photo = _photo;
    photo.onZoomStart(TapDragZoomStartDetails(focalPoint: details.focalPoint, localPoint: photo.viewportPoint(details.focalPoint)));
  }

  void _dragUpdate(TapDragZoomUpdateDetails details) {
    final photo = _photo;
    photo.onZoomUpdate(TapDragZoomUpdateDetails(focalPoint: details.focalPoint, localPoint: photo.viewportPoint(details.focalPoint)));
  }

  @override
  Widget build(BuildContext context) {
    final doubleTap = widget.doubleTapFactor != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        RawGestureDetector(
          behavior: HitTestBehavior.translucent,
          gestures: {
            if (doubleTap || widget.tapDrag)
              DoubleTapAndTagDragZoomGestureRecognizer: GestureRecognizerFactoryWithHandlers<DoubleTapAndTagDragZoomGestureRecognizer>(
                () => DoubleTapAndTagDragZoomGestureRecognizer(allowedButtonsFilter: (buttons) => buttons == kPrimaryButton),
                (recognizer) => recognizer
                  ..onDoubleTapDown = doubleTap ? (details) => _doubleTapPoint = details.globalPosition : null
                  ..onDoubleTapCancel = doubleTap ? () => _doubleTapPoint = null : null
                  ..onDoubleTap = doubleTap ? _doubleTap : null
                  ..onZoomStart = widget.tapDrag ? _dragStart : null
                  ..onZoomUpdate = widget.tapDrag ? _dragUpdate : null
                  ..onZoomEnd = widget.tapDrag ? () => _photo.onZoomEnd() : null,
              ),
          },
        ),
      ],
    );
  }
}
