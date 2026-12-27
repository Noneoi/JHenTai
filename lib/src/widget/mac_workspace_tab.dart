import 'package:flutter/material.dart';

/// A search or gallery tab. The active marker stays visible when focus moves to the other pane.
class MacWorkspaceTab extends StatelessWidget {
  const MacWorkspaceTab({
    super.key,
    required this.title,
    required this.selected,
    required this.onSelect,
    this.onClose,
    this.closeTooltip,
    this.closeKey,
  });

  final String title;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback? onClose;
  final String? closeTooltip;
  final Key? closeKey;

  static double stripHeight(BuildContext context) => (MediaQuery.textScalerOf(context).scale(13) * 1.4 + 20).clamp(42.0, double.infinity);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(7);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Material(
        color: selected ? colors.surface : Colors.transparent,
        borderRadius: radius,
        child: Stack(children: [
          Row(children: [
            Expanded(
              child: Semantics(
                selected: selected,
                button: true,
                child: Tooltip(
                  message: title,
                  waitDuration: const Duration(milliseconds: 650),
                  child: InkWell(
                    onTap: onSelect,
                    borderRadius: radius,
                    hoverColor: colors.onSurface.withValues(alpha: .08),
                    focusColor: colors.primary.withValues(alpha: .18),
                    child: Container(
                      alignment: AlignmentDirectional.centerStart,
                      padding: const EdgeInsetsDirectional.only(start: 10, end: 4),
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.3,
                          color: selected ? colors.primary : colors.onSurfaceVariant,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (onClose != null)
              IconButton(
                key: closeKey,
                tooltip: closeTooltip ?? MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded, size: 16),
                color: colors.onSurfaceVariant,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              ),
          ]),
          if (selected)
            PositionedDirectional(
              start: 9,
              end: 9,
              bottom: 0,
              height: 2,
              child: IgnorePointer(child: ColoredBox(color: colors.primary)),
            ),
        ]),
      ),
    );
  }
}
