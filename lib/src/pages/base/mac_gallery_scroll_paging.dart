import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../utils/route_util.dart';
import '../../widget/eh_wheel_scroll_listener.dart';
import '../layout/home_tab_scope.dart';
import 'base_page_logic.dart';

class MacGalleryScrollPaging extends StatefulWidget {
  const MacGalleryScrollPaging({super.key, required this.logic, required this.child});

  final BasePageLogic logic;
  final Widget child;

  @override
  State<MacGalleryScrollPaging> createState() => _MacGalleryScrollPagingState();
}

class _MacGalleryScrollPagingState extends State<MacGalleryScrollPaging> {
  int? _inputRevision;
  int? _pendingRevision;
  ValueListenable<String?>? _tab;
  ModalRoute<dynamic>? _route;
  VoidCallback? _unwatchRoute;

  void _cancelInput() {
    _inputRevision = null;
    _pendingRevision = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A resize or a brief visit to another tab can leave the wheel animation running.
    MediaQuery.sizeOf(context);
    _cancelInput();
    final tab = HomeTabScope.of(context);
    if (_tab != tab) {
      _tab?.removeListener(_cancelInput);
      _tab = tab;
      tab?.addListener(_cancelInput);
    }
    final route = ModalRoute.of(context);
    if (_route != route) {
      _unwatchRoute?.call();
      _route = route;
      _unwatchRoute = route == null ? null : RouteDepartureObserver.watchPageVisibility(route, (_) => _cancelInput());
    }
  }

  @override
  void dispose() {
    _tab?.removeListener(_cancelInput);
    _unwatchRoute?.call();
    super.dispose();
  }

  void _wheel(PointerScrollEvent event) {
    // The wheel controller can keep animating after Flutter finishes its native scroll.
    final positions = widget.logic.state.scrollController.positions;
    _inputRevision = event.scrollDelta.dy > 0 && positions.length == 1 && positions.single.isScrollingNotifier.value ? widget.logic.scrollPagingRevision : null;
  }

  void _requestPage() {
    final revision = _pendingRevision;
    _pendingRevision = null;
    if (!mounted || revision == null || revision != widget.logic.scrollPagingRevision) {
      return;
    }
    final route = _route;
    if ((_tab == null || _tab!.value == widget.logic.state.route) && (route == null || isRouteVisible(route))) {
      unawaited(widget.logic.loadMore());
    }
  }

  bool _scroll(ScrollNotification event) {
    final metrics = event.metrics;
    if (event.depth != 0 || metrics.axis != Axis.vertical) {
      return false;
    }
    if (event is UserScrollNotification) {
      _inputRevision = event.direction == ScrollDirection.reverse ? widget.logic.scrollPagingRevision : null;
    } else if (event is ScrollEndNotification) {
      _inputRevision = null;
    } else if (event is ScrollUpdateNotification && _inputRevision != null) {
      final delta = event.scrollDelta ?? 0;
      final canScroll = metrics.maxScrollExtent > metrics.minScrollExtent;
      final previousPixels = metrics.pixels - delta;
      if (delta > 0 && canScroll && previousPixels < metrics.maxScrollExtent && metrics.extentAfter <= 1) {
        _pendingRevision = _inputRevision;
        _inputRevision = null;
        // Finish this scroll notification before updating the page controls.
        scheduleMicrotask(_requestPage);
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => EHWheelListener(
        onPointerScroll: _wheel,
        child: NotificationListener<ScrollNotification>(onNotification: _scroll, child: widget.child),
      );
}
