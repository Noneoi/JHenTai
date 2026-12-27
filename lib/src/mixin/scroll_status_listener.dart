import 'dart:async';

import 'package:flutter/material.dart';
import 'package:jhentai/src/mixin/scroll_status_listener_state.dart';

mixin ScrollStatusListener<T extends StatefulWidget> on State<T> {
  ScrollStatusListerState get scrollStatusListerState;

  Timer? _scrollEndTimer;
  final _scrolls = <WeakReference<ScrollableState>>[];

  void _cancelScrollEnd() {
    _scrollEndTimer?.cancel();
    _scrollEndTimer = null;
  }

  static bool _moving(WeakReference<ScrollableState> ref) {
    final scroll = ref.target;
    return scroll != null && scroll.mounted && scroll.position.isScrollingNotifier.value;
  }

  void _startScroll(BuildContext? source) {
    _cancelScrollEnd();
    scrollStatusListerState.isScrolling = true;
    final scroll = source is Element && source.mounted && source.renderObject?.attached == true
        ? source.findAncestorStateOfType<ScrollableState>()
        : null;
    if (scroll == null || !identical(scroll.notificationContext, source) || !scroll.position.isScrollingNotifier.value) {
      // jumpTo emits its end synchronously on an idle position. Only arm
      // a fallback if an unverified start was left without a matching end.
      scheduleMicrotask(() {
        if (mounted && _scrollEndTimer == null && !_scrolls.any(_moving)) {
          _scheduleScrollEnd();
        }
      });
      return;
    }

    // A Scrollable can replace its position while an animation is running.
    if (!_scrolls.any((ref) => ref.target == scroll)) {
      _scrolls.removeWhere((ref) => !_moving(ref));
      _scrolls.add(WeakReference(scroll));
    }
  }

  void _scheduleScrollEnd() {
    _scrollEndTimer?.cancel();
    _scrollEndTimer = Timer(const Duration(milliseconds: 300), () {
      _scrollEndTimer = null;
      // The page and its fit-width image can stop in either order.
      _scrolls.removeWhere((ref) => !_moving(ref));
      scrollStatusListerState.isScrolling = _scrolls.isNotEmpty;
    });
  }

  // Replacing a layout can dispose an active position without a scroll end.
  void checkScrollLayout() {
    if (scrollStatusListerState.isScrolling && (_scrollEndTimer == null || _scrolls.any(_moving))) {
      _scheduleScrollEnd();
    }
  }

  @override
  void dispose() {
    _cancelScrollEnd();
    _scrolls.clear();
    scrollStatusListerState.isScrolling = false;
    super.dispose();
  }

  Widget wrapScrollListener(Widget child) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollStartNotification) {
          _startScroll(notification.context);
        } else if (notification is ScrollEndNotification && scrollStatusListerState.isScrolling) {
          _scheduleScrollEnd();
        }
        return false;
      },
      child: child,
    );
  }
}
