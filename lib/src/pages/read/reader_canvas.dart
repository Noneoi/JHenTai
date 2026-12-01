import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../config/ui_config.dart';
import '../../setting/read_setting.dart';

extension ReaderBackgroundColors on ReaderBackground {
  Color get foreground => this == ReaderBackground.white ? Colors.black87 : UIConfig.readPageForeGroundColor;
  Color get warning => this == ReaderBackground.white ? Colors.deepOrange.shade900 : UIConfig.readPageWarningButtonColor;
  Color? get indicator => this == ReaderBackground.black ? null : foreground;
}

/// Shared by all page layouts. Reader controls and thumbnails live outside this canvas.
class ReaderCanvas extends StatelessWidget {
  const ReaderCanvas({super.key, required this.child});

  final Widget child;

  static ReaderBackground backgroundOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_CanvasBackground>()?.background ?? ReaderBackground.black;

  /// Apply the tint to the decoded pixels in their own image paint, retaining
  /// transparency and avoiding an extra compositing layer for each cached page.
  static Widget buildImage(BuildContext context, Widget Function(Color? tint) builder) {
    if (context.getInheritedWidgetOfExactType<_ImageTint>() == null) {
      return builder(null);
    }
    return Builder(builder: (context) => builder(context.dependOnInheritedWidgetOfExactType<_ImageTint>()?.color));
  }

  @override
  Widget build(BuildContext context) {
    if (!GetPlatform.isMacOS) {
      return ColoredBox(color: UIConfig.readPageBackGroundColor, child: child);
    }
    final pages = Obx(() {
      final brightness = readSetting.readerImageBrightness.value;
      return _ImageTint(color: brightness == 100 ? null : Colors.black.withValues(alpha: 1 - brightness / 100), child: child);
    });
    return Obx(() {
      final background = readSetting.readerBackground.value;
      return _CanvasBackground(
        background: background,
        child: ColoredBox(
          color: background.color,
          child: DefaultTextStyle.merge(style: TextStyle(color: background.foreground), child: pages),
        ),
      );
    });
  }
}

class _ImageTint extends InheritedWidget {
  const _ImageTint({required this.color, required super.child});

  final Color? color;

  @override
  bool updateShouldNotify(_ImageTint oldWidget) => oldWidget.color != color;
}

class _CanvasBackground extends InheritedWidget {
  const _CanvasBackground({required this.background, required super.child});

  final ReaderBackground background;

  @override
  bool updateShouldNotify(_CanvasBackground oldWidget) => oldWidget.background != background;
}
