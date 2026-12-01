import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:photo_view/photo_view.dart';
// PhotoView's combined double-tap and drag recognizer is specific to the pinned fork.
// ignore: implementation_imports
import 'package:photo_view/src/core/photo_view_gesture_detector.dart';

import 'reader_photo_transform.dart';

/// Uses the fork's combined recognizer so a second tap can still turn into
/// a one-finger drag. PhotoView continues to handle ordinary pan and pinch.
class ReaderZoomControls extends StatefulWidget {
  const ReaderZoomControls({super.key, required this.doubleTapFactor, required this.tapDrag, required this.handlesWheelZoom, required this.child});

  final double? doubleTapFactor;
  final bool tapDrag;
  final bool Function(PointerScrollEvent event) handlesWheelZoom;
  final Widget child;

  @override
  State<ReaderZoomControls> createState() => _ReaderZoomControlsState();
}

class _ReaderZoomControlsState extends State<ReaderZoomControls> {
  Offset? _doubleTapPoint;

  void _doubleTap() {
    final point = _doubleTapPoint;
    if (point == null) {
      return;
    }
    final photo = ReaderPhotoTransform.of(context);
    final fit = photo.scaleBoundaries.initialScale;
    final zoomIn = photo.scaleStateController.scaleState == PhotoViewScaleState.initial;
    photo.onScaleStart(ScaleStartDetails(focalPoint: point));
    photo.scaleStateController.setInvisibly(zoomIn ? PhotoViewScaleState.zoomedIn : PhotoViewScaleState.initial);
    photo.zoomAt(point, zoomIn ? fit * widget.doubleTapFactor! : fit, animate: true);
    _doubleTapPoint = null;
  }

  void _dragStart(TapDragZoomStartDetails details) {
    final photo = ReaderPhotoTransform.of(context);
    photo.onZoomStart(TapDragZoomStartDetails(focalPoint: details.focalPoint, localPoint: photo.viewportPoint(details.focalPoint)));
  }

  void _dragUpdate(TapDragZoomUpdateDetails details) {
    final photo = ReaderPhotoTransform.of(context);
    photo.onZoomUpdate(TapDragZoomUpdateDetails(focalPoint: details.focalPoint, localPoint: photo.viewportPoint(details.focalPoint)));
  }

  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !widget.handlesWheelZoom(event)) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final photo = ReaderPhotoTransform.of(context);
      photo.onScaleStart(ScaleStartDetails(focalPoint: event.position));
      // Keep the original wheel sensitivity. Apply each delta to the last
      // delivered transform, including multiple wheel ticks within one frame.
      photo.zoomAt(event.position, photo.scale - event.scrollDelta.dy * 0.05);
      if (photo.scale == photo.scaleBoundaries.initialScale) {
        photo.scaleStateController.setInvisibly(PhotoViewScaleState.initial);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final doubleTap = widget.doubleTapFactor != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        // A translucent sibling gets first refusal for modified wheel events
        // while the scrollable and the image menus still receive hit tests.
        Listener(
          behavior: HitTestBehavior.translucent,
          onPointerSignal: _wheel,
        ),
        if (doubleTap || widget.tapDrag)
          RawGestureDetector(
            behavior: HitTestBehavior.translucent,
            gestures: {
              DoubleTapAndTagDragZoomGestureRecognizer: GestureRecognizerFactoryWithHandlers<DoubleTapAndTagDragZoomGestureRecognizer>(
                () => DoubleTapAndTagDragZoomGestureRecognizer(allowedButtonsFilter: (buttons) => buttons == kPrimaryButton),
                (recognizer) => recognizer
                  ..onDoubleTapDown = doubleTap ? (details) => _doubleTapPoint = details.globalPosition : null
                  ..onDoubleTapCancel = doubleTap ? () => _doubleTapPoint = null : null
                  ..onDoubleTap = doubleTap ? _doubleTap : null
                  ..onZoomStart = widget.tapDrag ? _dragStart : null
                  ..onZoomUpdate = widget.tapDrag ? _dragUpdate : null
                  ..onZoomEnd = widget.tapDrag ? () => ReaderPhotoTransform.of(context).onZoomEnd() : null,
              ),
            },
          ),
      ],
    );
  }
}
