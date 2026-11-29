import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../widget/loading_state_indicator.dart';
import 'ranklist_page_logic.dart';
import 'ranklist_page_state.dart';

/// A drag (including its fling) or one burst of wheel events can request one more screen.
class RanklistScrollIntent extends StatefulWidget {
  const RanklistScrollIntent({super.key, required this.logic, required this.owner, required this.child});

  final RanklistPageLogic logic;
  final Object owner;
  final Widget child;

  @override
  State<RanklistScrollIntent> createState() => _RanklistScrollIntentState();
}

class _RanklistScrollIntentState extends State<RanklistScrollIntent> {
  Timer? _wheelIdle;
  bool _dragging = false;
  bool _wheelDown = false;
  int _gesture = 0;
  int? _revision;

  void _beginGesture() {
    final state = widget.logic.state;
    _gesture++;
    if (state.filters.isEmpty && widget.logic.automaticLoadPausedByRules) {
      _revision = state.filterRevision;
      return;
    }
    // A gesture that began during other work cannot queue another round behind it.
    final ready = state.filters.isNotEmpty &&
        state.visibleGalleries.isNotEmpty &&
        state.loadingState != LoadingState.loading &&
        state.refreshState != LoadingState.loading;
    _revision = switch (state.filterStatus) {
      RanklistFilterStatus.idle || RanklistFilterStatus.awaitingScroll || RanklistFilterStatus.paused when ready => state.filterRevision,
      _ => null,
    };
  }

  void _atEnd(ScrollMetrics metrics) {
    final revision = _revision;
    final filtering = widget.logic.state.filters.isNotEmpty;
    if (revision == null || (filtering && metrics.extentBefore <= 0) || metrics.extentAfter > 1) {
      return;
    }
    _revision = null;
    final gesture = _gesture;
    // Scroll notifications may arrive during layout. Keep the original owner and revision.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        if (filtering) {
          widget.logic.requestMoreRanklistMatches(widget.owner, gestureId: gesture, revision: revision);
        } else {
          widget.logic.resumeUnfilteredRanklist(widget.owner, revision);
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0 || (widget.logic.state.filters.isEmpty && !widget.logic.automaticLoadPausedByRules)) {
      return;
    }
    if (_wheelIdle == null) {
      _beginGesture();
    }
    _dragging = false;
    _wheelDown = event.scrollDelta.dy > 0;
    _wheelIdle?.cancel();
    // The desktop wheel controller animates for 200 ms after its last event.
    _wheelIdle = Timer(const Duration(milliseconds: 250), () {
      _wheelIdle = null;
      _wheelDown = false;
      _revision = null;
    });
    final controller = widget.logic.state.scrollController;
    if (_wheelDown && controller.hasClients) {
      _atEnd(controller.position);
    }
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is ScrollStartNotification && notification.dragDetails != null) {
      _wheelIdle?.cancel();
      _wheelIdle = null;
      _wheelDown = false;
      _dragging = true;
      _beginGesture();
    } else if (notification is ScrollEndNotification && _dragging) {
      _dragging = false;
      _revision = null;
    } else if (_dragging || _wheelDown) {
      final delta = switch (notification) {
        ScrollUpdateNotification() => notification.scrollDelta ?? 0,
        OverscrollNotification() => notification.overscroll,
        _ => 0,
      };
      if (delta > 0) {
        _atEnd(notification.metrics);
      }
    }
    return false;
  }

  @override
  void dispose() {
    _wheelIdle?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerSignal: _onPointerSignal,
        child: NotificationListener<ScrollNotification>(onNotification: _onScroll, child: widget.child),
      );
}
