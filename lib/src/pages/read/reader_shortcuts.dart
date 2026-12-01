import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../model/read_action.dart';
import '../../setting/keyboard_shortcut_setting.dart';

class ReaderShortcuts extends StatefulWidget {
  const ReaderShortcuts(
      {super.key, required this.focusNode, required this.actions, required this.allowReload, this.allowAction, this.dismissPanel, this.pan, required this.child});

  final FocusNode focusNode;
  final Map<ReadAction, VoidCallback> actions;
  final bool Function() allowReload;
  final bool Function(ReadAction)? allowAction;
  final bool Function()? dismissPanel;
  final bool Function(AxisDirection)? pan;
  final Widget child;

  @override
  State<ReaderShortcuts> createState() => _ReaderShortcutsState();
}

class _ReaderShortcutsState extends State<ReaderShortcuts> with WidgetsBindingObserver {
  late int _viewId;
  bool _viewFocused = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _viewId = View.of(context).viewId;
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.state == ViewFocusState.focused || event.viewId == _viewId) {
      _viewFocused = event.viewId == _viewId && event.state == ViewFocusState.focused;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    bool dispatch(ReadAction? ordinary, ReadAction? pan, {bool repeat = false}) {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (!_viewFocused || route?.isCurrent == false || (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
        return false;
      }
      if (!widget.focusNode.hasPrimaryFocus) {
        // An overlay's Back binding may close that overlay. An editor keeps
        // its input, and a focused child never turns the book's pages.
        if (repeat || ordinary != ReadAction.back || !widget.focusNode.hasFocus || widget.dismissPanel == null) {
          return false;
        }
        final focused = FocusManager.instance.primaryFocus?.context;
        if (focused?.widget is EditableText || focused?.findAncestorWidgetOfExactType<EditableText>() != null) {
          return false;
        }
        return widget.dismissPanel!();
      }
      if (pan != null && widget.allowAction?.call(pan) != false && widget.pan!(pan.panDirection!)) {
        return true;
      }
      if (ordinary == null || repeat || widget.allowAction?.call(ordinary) == false) {
        return false;
      }
      if (ordinary == ReadAction.reloadCurrentOnlinePage && !widget.allowReload()) {
        return false;
      }
      widget.actions[ordinary]!();
      return true;
    }

    return Obx(() {
      final actions = {for (final action in widget.actions.keys) action: action};
      final pans = {
        if (widget.pan != null)
          for (final action in ReadAction.values)
            if (action.panDirection != null) action: action
      };
      final keys = {LogicalKeyboardKey.escape: ReadAction.back, ...keyboardShortcutSetting.buildHandlerMap(actions)};
      final panKeys = keyboardShortcutSetting.buildHandlerMap(pans);
      final buttons = keyboardShortcutSetting.buildMouseHandlerMap(actions);
      final panButtons = keyboardShortcutSetting.buildMouseHandlerMap(pans);
      return Listener(
        onPointerDown: (event) {
          if (event.kind == PointerDeviceKind.mouse) {
            dispatch(buttons[event.buttons], panButtons[event.buttons]);
          }
        },
        child: Focus(
          autofocus: true,
          focusNode: widget.focusNode,
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
              return KeyEventResult.ignored;
            }
            final handled = dispatch(keys[event.logicalKey], panKeys[event.logicalKey], repeat: event is KeyRepeatEvent);
            return handled ? KeyEventResult.handled : KeyEventResult.ignored;
          },
          child: widget.child,
        ),
      );
    });
  }
}
