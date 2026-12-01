import 'dart:async';

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/gestures.dart' show PointerMoveEvent, kPrimaryButton;
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:photo_view/photo_view.dart';
// ignore: implementation_imports
import 'package:photo_view/src/core/photo_view_core.dart';

import '../../../../setting/read_setting.dart';
import '../base/reader_photo_transform.dart';

/// Belongs to one open book. Gallery pages own their transforms for exactly
/// as long as PhotoView keeps them mounted.
class ReaderSinglePageZoom {
  final locked = false.obs;
  double _factor = 1;
  final _mounted = <int, _ReaderSinglePageState>{};
  PageController? _pages;
  _ReaderSinglePageState? _active;

  void attach(PageController pages, ScrollPosition position) {
    _pages = pages;
    position.addListener(_select);
    position.isScrollingNotifier.addListener(_select);
  }

  void detach(ScrollPosition position) {
    position.removeListener(_select);
    position.isScrollingNotifier.removeListener(_select);
    _selectPage(null);
    _pages = null;
  }

  int? get _settledIndex {
    final pages = _pages;
    if (pages == null || !pages.hasClients || !pages.position.hasContentDimensions || pages.position.isScrollingNotifier.value) {
      return null;
    }
    final page = pages.page;
    return page != null && (page - page.round()).abs() < precisionErrorTolerance ? page.round() : null;
  }

  void _select() {
    final index = _settledIndex;
    if (index != null) {
      _selectPage(_mounted[index]);
    }
  }

  void _selectPage(_ReaderSinglePageState? next) {
    if (next == _active) {
      return;
    }
    final old = _active;
    if (locked.value && old != null && old._ready) {
      _factor = old._factor;
    }
    old?._leave();
    _active = next;
    next?._enter();
  }

  void toggleLock() {
    _select();
    final page = _active;
    if (locked.value) {
      locked.value = false;
      _factor = 1;
      if (page != null && _settledIndex == page.widget.index) {
        page._place();
      }
    } else {
      _factor = page != null && page._ready ? page._factor : 1;
      locked.value = true;
      if (page != null) {
        page._touchedByLock = true;
      }
    }
  }

  bool pan(AxisDirection direction) {
    _select();
    final page = _active;
    if (page == null || _settledIndex != page.widget.index) {
      return (locked.value && _factor > 1) || (page?.photo.isMagnified ?? false);
    }
    final fitted = page._fitted;
    if (fitted == null) {
      return page.photo.isMagnified || page.photo.temporaryZoom != null || (locked.value && _factor > 1);
    }
    if (!page._ready || (page.widget.corner.alignment != null && page._lastScale != page.photo.readingScale)) {
      page._place();
    }
    if (!page.photo.isMagnified && page.photo.temporaryZoom == null) {
      return false;
    }
    page._followCorner = false;
    return page.photo.panReadingView(direction, fitted: fitted, innerScroll: page._scrollPosition);
  }
}

class ReaderSinglePage extends StatefulWidget {
  const ReaderSinglePage({super.key, required this.session, required this.index, required this.fitWidth, required this.corner, required this.child});

  final ReaderSinglePageZoom session;
  final int index;
  final bool fitWidth;
  final ReaderStartCorner corner;
  final Widget child;

  // At this point EHImage has fitted the actual decoded (possibly cropped)
  // pixels. A placeholder or an uncropped container cannot supply this size.
  static Widget decoded(Size? source, BoxFit fit, Widget frame, {Widget? interactiveFrame}) => Builder(builder: (context) {
        final page = context.findAncestorStateOfType<_ReaderSinglePageState>();
        if (page == null) {
          return frame;
        }
        final decoded = (context: context, source: source, fit: fit);
        if (page._decoded != decoded) {
          page._decoded = decoded;
          page._schedule();
        }
        return SizeChangedLayoutNotifier(child: interactiveFrame ?? frame);
      });

  @override
  State<ReaderSinglePage> createState() => _ReaderSinglePageState();
}

class _ReaderSinglePageState extends State<ReaderSinglePage> {
  late PhotoViewCoreState photo;
  ScrollController? _scroll;
  ({BuildContext context, Size? source, BoxFit fit})? _decoded;
  StreamSubscription<PhotoViewControllerValue>? _zoom;
  bool _scheduled = false;
  bool _ready = false;
  bool _touchedByLock = false;
  bool _followCorner = true;
  double? _lastScale;
  ({Size image, Size view, ReaderStartCorner corner, bool fitWidth})? _geometry;
  Offset? _lastCornerPosition;

  double get _factor {
    final bounds = photo.scaleBoundaries;
    return photo.readingScale.clamp(bounds.minScale, bounds.maxScale) / bounds.initialScale;
  }

  Size? get _fitted {
    final decoded = _decoded;
    if (decoded == null || !decoded.context.mounted) {
      return null;
    }
    final image = decoded.context.findRenderObject();
    if (image is! RenderBox || !image.attached || !image.hasSize || image.size.isEmpty) {
      return null;
    }
    // A height-constrained portrait may be letterboxed inside its raw image
    // box. Match paintImage's destination, including the cropped source rect.
    final source = decoded.source;
    return source == null ? image.size : applyBoxFit(decoded.fit, source, image.size).destination;
  }

  ScrollPosition? get _scrollPosition => widget.fitWidth && (_scroll?.hasClients ?? false) ? _scroll!.position : null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    photo = ReaderPhotoTransform.of(context);
    widget.session._mounted[widget.index] = this;
    _schedule();
  }

  void _enter() {
    _ready = false;
    _followCorner = true;
    _lastScale = null;
    _geometry = null;
    _lastCornerPosition = null;
    _observeZoom();
    _schedule();
  }

  void _leave() {
    _zoom?.cancel();
    _zoom = null;
    _ready = false;
  }

  void _observeZoom() {
    _zoom?.cancel();
    _zoom = null;
    if (widget.corner.alignment != null) {
      _zoom = photo.controller.outputStateStream.listen((_) {
        if (photo.temporaryZoom == null && photo.readingScale != _lastScale) {
          _schedule();
        }
      });
    }
  }

  @override
  void didUpdateWidget(ReaderSinglePage old) {
    super.didUpdateWidget(old);
    if (widget.session._active == this && (widget.corner != old.corner || widget.fitWidth != old.fitWidth)) {
      _followCorner = true;
      _geometry = null;
      _observeZoom();
      _schedule();
    }
  }

  void _schedule() {
    if (_scheduled || widget.session._settledIndex != widget.index) {
      return;
    }
    if (_ready && !_touchedByLock && !widget.session.locked.value && widget.corner == ReaderStartCorner.automatic) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || widget.session._settledIndex != widget.index) {
        return;
      }
      widget.session._select();
      if (widget.session._active == this) {
        _place();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _place() {
    final fitted = _fitted;
    if (fitted == null) {
      return;
    }
    final session = widget.session;
    final unlock = !session.locked.value && _touchedByLock;
    final inherit = !_ready && session.locked.value;
    if (unlock) {
      photo.temporaryZoom?.restore();
    }
    if (photo.temporaryZoom != null) {
      return;
    }
    final bounds = photo.scaleBoundaries;
    final fit = bounds.initialScale;
    double scale = photo.scale;
    if (unlock) {
      scale = fit;
    } else if (inherit) {
      scale = (fit * session._factor).clamp(bounds.minScale, bounds.maxScale);
    }
    final geometry = (image: fitted, view: bounds.outerSize, corner: widget.corner, fitWidth: widget.fitWidth);
    final changed = geometry != _geometry;
    final cornerChanged = _geometry?.corner != widget.corner;
    final zoomStarted = (_lastScale ?? fit) <= fit + precisionErrorTolerance && scale > fit + precisionErrorTolerance;
    if (zoomStarted || cornerChanged) {
      _followCorner = true;
    }
    // A user may have panned with a gesture, a key or an external controller.
    if (changed && !cornerChanged && _lastCornerPosition != null && photo.position != _lastCornerPosition) {
      _followCorner = false;
    }
    final alignment = widget.corner.alignment;
    final align = alignment != null && scale > fit + precisionErrorTolerance && _followCorner && (changed || _lastScale != scale);
    final limit = photo.imagePanLimit(fitted, scale);
    if (inherit || unlock || align) {
      if (inherit || unlock) {
        photo.onScaleStart(ScaleStartDetails());
      }
      final position = align ? Offset(-alignment.x * limit.dx, -alignment.y * limit.dy) : Offset.zero;
      photo.updateMultiple(position: photo.clampPosition(position: position, scale: scale), scale: scale);
      if (inherit || unlock) {
        photo.scaleStateController.setInvisibly(scale > fit ? PhotoViewScaleState.zoomedIn : PhotoViewScaleState.initial);
      }
      _lastCornerPosition = position;
      final scroll = _scrollPosition;
      if (scroll != null && scroll.hasContentDimensions) {
        final pixels = align && alignment.y > 0 ? scroll.maxScrollExtent : scroll.minScrollExtent;
        if (pixels != scroll.pixels) {
          scroll.jumpTo(pixels);
        }
      }
    } else if (_ready && changed && (session.locked.value || alignment != null)) {
      photo.controller.position = photo.boundImagePosition(photo.position, limit);
    }
    _geometry = geometry;
    _lastScale = scale;
    _ready = true;
    _touchedByLock = session.locked.value;
  }

  void _interact() {
    if (_followCorner && photo.temporaryZoom == null && photo.isMagnified) {
      _followCorner = false;
    }
  }

  void _pointerMoved(PointerMoveEvent event) {
    if ((event.buttons & kPrimaryButton) != 0) {
      _interact();
    }
  }

  @override
  Widget build(BuildContext context) {
    final corner = widget.corner.alignment;
    Widget child = widget.child;
    if (widget.fitWidth) {
      child = Center(child: SingleChildScrollView(controller: _scroll ??= ScrollController(), child: child));
    }
    return NotificationListener<Notification>(
      onNotification: (notification) {
        if (notification is SizeChangedLayoutNotification) {
          _schedule();
        } else if (corner != null && notification is ScrollUpdateNotification && notification.metrics.axis == Axis.vertical) {
          final scroll = notification.metrics;
          if (scroll.pixels != (corner.y > 0 ? scroll.maxScrollExtent : scroll.minScrollExtent)) {
            _interact();
          }
        }
        return false;
      },
      child: SizeChangedLayoutNotifier(
        child: Listener(
          // A stationary press can open a menu while the page is awaiting a crop.
          onPointerMove: corner == null ? null : _pointerMoved,
          onPointerPanZoomUpdate: corner == null ? null : (_) => _interact(),
          child: child,
        ),
      ),
    );
  }

  @override
  void dispose() {
    final session = widget.session;
    if (session._active == this) {
      session._selectPage(null);
    }
    if (session._mounted[widget.index] == this) {
      session._mounted.remove(widget.index);
    }
    _scroll?.dispose();
    super.dispose();
  }
}
