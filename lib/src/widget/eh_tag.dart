import 'package:dotted_border/dotted_border.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:simple_animations/animation_controller_extension/animation_controller_extension.dart';
import 'package:simple_animations/animation_mixin/animation_mixin.dart';

import '../model/gallery_tag.dart';

class EHTag extends StatefulWidget {
  final GalleryTag tag;
  final bool addNameSpaceColor;
  final ValueChanged<GalleryTag>? onTap;
  final ValueChanged<GalleryTag>? onSecondaryTap;
  final ValueChanged<GalleryTag>? onLongPress;
  final bool showTagStatus;
  final bool inDeleteMode;

  /// Null outside multi-select mode.
  final bool? selected;

  const EHTag({
    Key? key,
    required this.tag,
    this.addNameSpaceColor = false,
    this.onTap,
    this.onSecondaryTap,
    this.onLongPress,
    this.showTagStatus = false,
    this.inDeleteMode = false,
    this.selected,
  }) : super(key: key);

  @override
  State<EHTag> createState() => _EHTagState();
}

class _EHTagState extends State<EHTag> with AnimationMixin {
  bool inDeleteMode = false;
  bool _showKeyboardFocus = false;
  bool _hover = false;

  late Animation<double> animation = Tween<double>(begin: 0, end: 1).animate(CurvedAnimation(parent: controller, curve: Curves.easeIn));

  @override
  void initState() {
    super.initState();

    inDeleteMode = widget.inDeleteMode;
  }

  @override
  void didUpdateWidget(covariant EHTag oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.inDeleteMode != widget.inDeleteMode) {
      inDeleteMode = widget.inDeleteMode;
      if (inDeleteMode) {
        controller.play();
      } else {
        controller.playReverse();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final interactive = UIConfig.isMacOS && widget.onSecondaryTap != null;
    final colors = Theme.of(context).colorScheme;
    Widget child = Text(
      (widget.tag.tagData.tagName ?? widget.tag.tagData.key) +
          (widget.tag.voteStatus == EHTagVoteStatus.up
              ? '↑'
              : widget.tag.voteStatus == EHTagVoteStatus.down
                  ? '↓'
                  : ''),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: interactive ? 13 : 12,
        height: interactive ? 1.3 : 1,
        color: widget.tag.color ?? (widget.addNameSpaceColor ? UIConfig.tagNameSpaceTextColor : UIConfig.ehTagTextColor(context)),
      ),
    );

    child = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.selected case final selected?) ...[
          Icon(
            selected ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
            size: 15,
            color: widget.tag.color ?? (selected ? Theme.of(context).colorScheme.primary : UIConfig.ehTagTextColor(context)),
          ),
          const SizedBox(width: 4),
        ],
        if (UIConfig.isMacOS && widget.onTap != null) Flexible(child: child) else child,
        AnimatedSwitcher(
          duration: UIConfig.ehTagAnimationDuration,
          child: inDeleteMode
              ? Container(
                  child: const Icon(Icons.close, size: 10),
                  margin: const EdgeInsets.only(left: 4),
                  padding: const EdgeInsets.all(1.5),
                  decoration: BoxDecoration(
                    color: UIConfig.ehTagDeleteButtonBackGroundColor(context),
                    borderRadius: BorderRadius.circular(8),
                  ),
                )
              : const SizedBox(),
        ),
      ],
    );

    child = Align(
      /// Assign [widthFactor] so that we can use it in [Wrap] in details page
      widthFactor: 1.0,
      alignment: Alignment.center,
      child: child,
    );

    if (widget.showTagStatus && widget.tag.tagStatus != EHTagStatus.confidence) {
      child = DottedBorder(
        customPath: (size) {
          return Path()
            ..moveTo(0, size.height)
            ..lineTo(size.width, size.height);
        },
        color: UIConfig.ehTagUnderLineColor(context),
        dashPattern: widget.tag.tagStatus == EHTagStatus.skepticism ? const <double>[3, 4] : const <double>[1, 2],
        padding: EdgeInsets.zero,
        strokeCap: widget.tag.tagStatus == EHTagStatus.skepticism ? StrokeCap.round : StrokeCap.butt,
        child: child,
      );
    }

    child = Container(
      height: interactive ? null : 24,
      constraints: interactive ? const BoxConstraints(minHeight: 28) : null,
      padding: EdgeInsets.symmetric(horizontal: interactive ? 9 : 6, vertical: interactive ? 5 : 3),
      decoration: BoxDecoration(
        color: widget.tag.backgroundColor ??
            (widget.addNameSpaceColor
                ? UIConfig.zhTagNameSpaceColor[widget.tag.tagData.key] ??
                    UIConfig.tagNameSpaceColor[widget.tag.tagData.key] ??
                    UIConfig.tagNameSpaceColor['default']
                : !interactive
                    ? UIConfig.ehTagBackGroundColor(context)
                    : widget.selected == true
                        ? colors.primaryContainer
                        : colors.surfaceContainer),
        borderRadius: BorderRadius.circular(8),
      ),
      foregroundDecoration: _showKeyboardFocus || _hover
          ? BoxDecoration(
              border: _showKeyboardFocus ? Border.all(color: colors.primary, width: 2) : null,
              color: _hover ? colors.primary.withValues(alpha: .12) : null,
              borderRadius: BorderRadius.circular(8),
            )
          : null,
      child: child,
    );

    if (widget.onTap != null || widget.onSecondaryTap != null || widget.onLongPress != null) {
      child = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: widget.onTap != null ? () => widget.onTap!(widget.tag) : null,
          onSecondaryTap: widget.onSecondaryTap != null ? () => widget.onSecondaryTap!(widget.tag) : null,
          onLongPress: widget.onLongPress != null
              ? () {
                  Feedback.forLongPress(context);
                  widget.onLongPress!(widget.tag);
                }
              : null,
          child: child,
        ),
      );
    }

    if (interactive) {
      void showActions() => widget.onSecondaryTap!(widget.tag);
      child = CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.f10, shift: true): showActions,
          const SingleActivator(LogicalKeyboardKey.contextMenu): showActions,
          if (widget.onTap != null) const SingleActivator(LogicalKeyboardKey.enter): () => widget.onTap!(widget.tag),
          if (widget.onTap != null) const SingleActivator(LogicalKeyboardKey.space): () => widget.onTap!(widget.tag),
        },
        child: FocusableActionDetector(
          onShowFocusHighlight: (value) => setState(() => _showKeyboardFocus = value),
          onShowHoverHighlight: (value) => setState(() => _hover = value),
          child: child,
        ),
      );
    }
    return widget.selected == null ? child : Semantics(checked: widget.selected, child: child);
  }
}
