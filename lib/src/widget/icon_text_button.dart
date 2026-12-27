import 'package:flutter/material.dart';

class IconTextButton extends StatelessWidget {
  final double? height;
  final double? width;
  final ButtonStyle? inlineStyle;
  final Icon icon;
  final Widget text;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;

  const IconTextButton({
    Key? key,
    this.height,
    this.width,
    this.inlineStyle,
    required this.icon,
    required this.text,
    this.onPressed,
    this.onLongPress,
    this.onSecondaryTap,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (inlineStyle != null) {
      return GestureDetector(
        onSecondaryTap: onSecondaryTap,
        onLongPress: onLongPress,
        child: TextButton(
          style: inlineStyle,
          onPressed: onPressed,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            icon,
            const SizedBox(width: 6),
            Flexible(child: text),
          ]),
        ),
      );
    }
    return SizedBox(
      height: height,
      width: width,
      child: GestureDetector(
        onLongPress: onLongPress,
        onSecondaryTap: onSecondaryTap,
        child: IconButton(
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          hoverColor: Colors.transparent,
          onPressed: onPressed,
          icon: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [icon, text],
          ),
        ),
      ),
    );
  }
}
