import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../model/read_action.dart';
import '../../setting/keyboard_shortcut_setting.dart';

class ReaderShortcuts extends StatelessWidget {
  const ReaderShortcuts({super.key, required this.focusNode, required this.actions, required this.allowReload, required this.child});

  final FocusNode focusNode;
  final Map<ReadAction, VoidCallback> actions;
  final bool Function() allowReload;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    bool dispatch(VoidCallback? action) {
      if (action == null) {
        return false;
      }
      if (action == actions[ReadAction.reloadCurrentOnlinePage] && (!focusNode.hasPrimaryFocus || route?.isCurrent == false || !allowReload())) {
        return false;
      }
      action();
      return true;
    }

    return Obx(() {
      final keys = {LogicalKeyboardKey.escape: actions[ReadAction.back]!, ...keyboardShortcutSetting.buildHandlerMap(actions)};
      final buttons = keyboardShortcutSetting.buildMouseHandlerMap(actions);
      return Listener(
        onPointerDown: (event) {
          if (event.kind == PointerDeviceKind.mouse) {
            dispatch(buttons[event.buttons]);
          }
        },
        child: Focus(
          autofocus: true,
          focusNode: focusNode,
          onKeyEvent: (_, event) => event is KeyDownEvent && dispatch(keys[event.logicalKey]) ? KeyEventResult.handled : KeyEventResult.ignored,
          child: child,
        ),
      );
    });
  }
}
