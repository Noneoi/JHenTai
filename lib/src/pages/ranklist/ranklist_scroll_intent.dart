import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../widget/loading_state_indicator.dart';
import 'ranklist_page_logic.dart';
import 'ranklist_page_state.dart';

/// One drag, wheel burst or key press can request one more screen.
class RanklistScrollIntent extends StatefulWidget {
  const RanklistScrollIntent({super.key, required this.logic, required this.owner, required this.child});

  final RanklistPageLogic logic;
  final Object owner;
  final Widget child;

  @override
  State<RanklistScrollIntent> createState() => _RanklistScrollIntentState();
}

enum _ScrollInput { drag, wheel, keyboard }

class _RanklistScrollIntentState extends State<RanklistScrollIntent> {
  Timer? _wheelIdle;
  _ScrollInput? _input;
  int _gesture = 0;
  int? _revision;

  bool get _needsIntent => widget.logic.state.filters.isNotEmpty || widget.logic.automaticLoadPaused;

  void _beginGesture() {
    final state = widget.logic.state;
    _gesture++;
    if (state.filters.isEmpty && widget.logic.automaticLoadPaused) {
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
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0 || !_needsIntent) {
      return;
    }
    if (_wheelIdle == null) {
      _beginGesture();
    }
    _input = event.scrollDelta.dy > 0 ? _ScrollInput.wheel : null;
    _wheelIdle?.cancel();
    // The desktop wheel controller animates for 200 ms after its last event.
    _wheelIdle = Timer(const Duration(milliseconds: 250), () {
      _wheelIdle = null;
      _input = null;
      _revision = null;
    });
    final controller = widget.logic.state.scrollController;
    if (_input == _ScrollInput.wheel && controller.positions.length == 1) {
      _atEnd(controller.position);
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    const down = SingleActivator(LogicalKeyboardKey.pageDown);
    const lineDown = SingleActivator(LogicalKeyboardKey.arrowDown, meta: true);
    final keyboard = HardwareKeyboard.instance;
    if (_needsIntent && (down.accepts(event, keyboard) || lineDown.accepts(event, keyboard))) {
      final focus = FocusManager.instance.primaryFocus?.context;
      final position = focus == null ? null : Scrollable.maybeOf(focus)?.position;
      if (position != null && widget.logic.state.scrollController.positions.contains(position) && focus!.findAncestorStateOfType<EditableTextState>() == null) {
        _wheelIdle?.cancel();
        _wheelIdle = null;
        if (event is KeyDownEvent) {
          _beginGesture();
        }
        _input = _ScrollInput.keyboard;
        _atEnd(position);
        // A focused control may consume the key without moving the list.
        scheduleMicrotask(() {
          if (mounted && _input == _ScrollInput.keyboard && !position.isScrollingNotifier.value) {
            _input = null;
          }
        });
      }
    }
    // Let Flutter's ScrollAction perform the usual keyboard movement.
    return KeyEventResult.ignored;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is ScrollStartNotification && notification.dragDetails != null) {
      _wheelIdle?.cancel();
      _wheelIdle = null;
      _input = _ScrollInput.drag;
      _beginGesture();
    } else if (notification is ScrollEndNotification && _input != _ScrollInput.wheel) {
      if (_input == _ScrollInput.drag) {
        _revision = null;
      }
      // A held scroll key may move the same gesture again after the animation ends.
      _input = null;
    } else if (_input != null) {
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
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        onKeyEvent: _onKeyEvent,
        child: Listener(
          onPointerSignal: _onPointerSignal,
          child: NotificationListener<ScrollNotification>(onNotification: _onScroll, child: widget.child),
        ),
      );
}
