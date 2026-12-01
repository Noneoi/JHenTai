import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../base/reader_photo_transform.dart';

/// Installed on the decoded image, inside the existing image-menu recognizer.
class ReaderHoldZoom extends StatefulWidget {
  const ReaderHoldZoom({
    super.key,
    required this.enabled,
    required this.page,
    required this.pages,
    required this.focus,
    required this.child,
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
  ReaderHoldZoom? _pressedPage;
  ReaderPhotoSnapshot? _before;
  int? _pointer;
  late int _viewId;

  bool get _onPage => widget.pages.hasClients && (widget.pages.page! - widget.page).abs() < precisionErrorTolerance;

  void _press(PointerDownEvent event) {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (_pointer != null ||
        event.kind != PointerDeviceKind.mouse ||
        event.buttons != kPrimaryButton ||
        !widget.focus.hasPrimaryFocus ||
        !_onPage ||
        ModalRoute.isCurrentOf(context) == false ||
        (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
      return;
    }
    _pointer = event.pointer;
    _pressedPage = widget;
    _viewId = View.of(context).viewId;
    widget.focus.addListener(_checkFocusAndPage);
    widget.pages.addListener(_checkFocusAndPage);
    WidgetsBinding.instance.addObserver(this);
  }

  void _start(LongPressStartDetails details) {
    if (_pressedPage == null) {
      return;
    }
    final photo = ReaderPhotoTransform.of(context);
    // Stop any settling animation before taking the transform we will restore.
    photo.onScaleStart(ScaleStartDetails(focalPoint: details.globalPosition));
    _before = photo.beginTemporaryZoom();
    _follow(details.globalPosition);
  }

  void _follow(Offset global) {
    _before?.zoomAt(global, 2);
  }

  void _checkFocusAndPage() {
    if (!widget.focus.hasPrimaryFocus || !_onPage) {
      _cancelPress();
    }
  }

  void _cancelPress() {
    final pointer = _pointer;
    if (pointer != null) {
      // Reject the underlying tap zone too, even if the button comes up
      // before the long-press deadline after focus or the page has changed.
      GestureBinding.instance.cancelPointer(pointer);
      _restore();
    }
  }

  void _restore() {
    final page = _pressedPage;
    if (page == null) {
      return;
    }
    _pressedPage = null;
    _pointer = null;
    page.focus.removeListener(_checkFocusAndPage);
    page.pages.removeListener(_checkFocusAndPage);
    WidgetsBinding.instance.removeObserver(this);
    _before?.restore();
    _before = null;
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.viewId == _viewId && event.state == ViewFocusState.unfocused) {
      _cancelPress();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _cancelPress();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) {
      _cancelPress();
    }
  }

  @override
  void didUpdateWidget(ReaderHoldZoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || widget.pages != oldWidget.pages || widget.page != oldWidget.page || widget.focus != oldWidget.focus) {
      _cancelPress();
    }
  }

  @override
  void dispose() {
    _cancelPress();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: widget.enabled ? _press : null,
      // Flutter's long-press cancel callback only covers *unaccepted* presses.
      onPointerCancel: widget.enabled
          ? (event) {
              if (event.pointer == _pointer) {
                _restore();
              }
            }
          : null,
      onPointerMove: widget.enabled
          ? (event) {
              if (event.pointer == _pointer && (event.buttons & kPrimaryButton) == 0) {
                _cancelPress();
              }
            }
          : null,
      child: GestureDetector(
        supportedDevices: const {PointerDeviceKind.mouse},
        excludeFromSemantics: true,
        onLongPressCancel: widget.enabled ? _restore : null,
        onLongPressStart: widget.enabled ? _start : null,
        onLongPressMoveUpdate: widget.enabled ? (details) => _follow(details.globalPosition) : null,
        onLongPressEnd: widget.enabled ? (_) => _restore() : null,
        child: widget.child,
      ),
    );
  }
}
