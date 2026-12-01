import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/src/core/photo_view_core.dart';

import '../base/reader_photo_transform.dart';

/// Installed on the decoded image, inside the existing image-menu recognizer.
class ReaderHoldZoom extends StatefulWidget {
  const ReaderHoldZoom({
    super.key, required this.enabled, required this.page, required this.pages,
    required this.focus, required this.child,
  });

  final bool enabled;
  final int page;
  final PageController pages;
  final FocusNode focus;
  final Widget child;

  @override
  State<ReaderHoldZoom> createState() => _ReaderHoldZoomState();
}

class _ReaderHoldZoomState extends State<ReaderHoldZoom> with WidgetsBindingObserver {
  PhotoViewCoreState? _photo;
  late PhotoViewControllerValue _before;
  late PhotoViewScaleState _scaleState;
  late int _viewId;

  bool get _onPage => widget.pages.hasClients && widget.pages.page == widget.page;

  void _start(LongPressStartDetails details) {
    if (!widget.focus.hasPrimaryFocus || !_onPage || ModalRoute.isCurrentOf(context) == false) return;
    final photo = context.findAncestorStateOfType<PhotoViewCoreState>()!;
    // Stop any settling animation before taking the transform we will restore.
    photo.onScaleStart(ScaleStartDetails(focalPoint: details.globalPosition));
    _photo = photo;
    _before = photo.controller.value;
    _scaleState = photo.scaleStateController.scaleState;
    _viewId = View.of(context).viewId;
    widget.focus.addListener(_checkFocusAndPage);
    widget.pages.addListener(_checkFocusAndPage);
    WidgetsBinding.instance.addObserver(this);
    _follow(details.globalPosition);
  }

  void _follow(Offset global) {
    _photo?.zoomAt(global, _before.scale! * 2, from: _before);
  }

  void _checkFocusAndPage() {
    if (!widget.focus.hasPrimaryFocus || !_onPage) _restore();
  }

  void _restore() {
    final photo = _photo;
    if (photo == null) return;
    _photo = null;
    widget.focus.removeListener(_checkFocusAndPage);
    widget.pages.removeListener(_checkFocusAndPage);
    WidgetsBinding.instance.removeObserver(this);
    photo.controller.value = _before;
    photo.scaleStateController.setInvisibly(_scaleState);
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.viewId == _viewId && event.state == ViewFocusState.unfocused) _restore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _restore();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _restore();
  }

  @override
  void didUpdateWidget(ReaderHoldZoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _restore();
  }

  @override
  void dispose() {
    _restore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      // Flutter's long-press cancel callback only covers *unaccepted* presses.
      onPointerCancel: widget.enabled ? (_) => _restore() : null,
      child: GestureDetector(
        supportedDevices: const {PointerDeviceKind.mouse},
        excludeFromSemantics: true,
        onLongPressStart: widget.enabled ? _start : null,
        onLongPressMoveUpdate: widget.enabled ? (details) => _follow(details.globalPosition) : null,
        onLongPressEnd: widget.enabled ? (_) => _restore() : null,
        child: widget.child,
      ),
    );
  }
}
