import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../config/ui_config.dart';
import '../../model/detail_action.dart';
import '../../setting/preference_setting.dart';
import '../../utils/toast_util.dart';
import '../../widget/icon_text_button.dart';

extension DetailActionLabel on DetailAction {
  String get label => this == DetailAction.hh ? 'H@H' : name.tr;
}

/// The pinned menu and the header share a partition of the same preference.
/// Only one of them builds each action, even as the split view changes width.
class MacDetailActionLayout {
  MacDetailActionLayout(double width, TextScaler scaler, DetailActionSettings settings) {
    final space = width - 2 * UIConfig.detailPagePadding;
    final unit = max(1.0, scaler.scale(14) / 14);
    final preferred = settings.order.where((action) => !settings.hidden.contains(action));
    final mainCount = (space / (88 * unit)).floor().clamp(1, 3);
    final extraCount = (space / (108 * unit)).floor().clamp(0, 5);
    primary = preferred.take(mainCount).toList();
    secondary = preferred.skip(mainCount).take(extraCount).toList();
    menu = settings.order.where((action) => !primary.contains(action) && !secondary.contains(action)).toList();
    besideCover = space >= 140 + 16 + 3 * 115 * unit;
    coverWidth = besideCover ? 140 : (space * .3).clamp(80.0, 120.0);
    showCustomizeLabel = width >= 520 * unit;
    showInfoLabel = width >= 350 * unit;
    metadataBelowCover = space - coverWidth - 16 < 185 * unit;
  }

  late final List<DetailAction> primary;
  late final List<DetailAction> secondary;
  late final List<DetailAction> menu;
  late final bool besideCover;
  late final double coverWidth;
  late final bool showCustomizeLabel;
  late final bool showInfoLabel;
  late final bool metadataBelowCover;
}

enum DetailActionLocation { stacked, primary, tonal, secondary, menu }

/// Both menu and toolbar use the same state listeners, labels and callbacks.
Widget detailActionButton(
  BuildContext context,
  DetailAction action,
  DetailActionLocation location, {
  required IconData icon,
  required VoidCallback? onPressed,
  VoidCallback? alternate,
  String? label,
  Color? color,
}) {
  final enabled = onPressed != null;
  final value = label ?? action.label;
  if (location == DetailActionLocation.stacked) {
    final disabled = UIConfig.detailsPageActionDisabledIconColor(context);
    return IconTextButton(
      width: UIConfig.detailsPageActionExtent,
      icon: Icon(icon, color: color ?? (enabled ? UIConfig.detailsPageActionIconColor(context) : disabled)),
      text: Text(value,
          maxLines: action == DetailAction.favorite ? 1 : null,
          overflow: action == DetailAction.favorite ? TextOverflow.ellipsis : null,
          style: TextStyle(fontSize: UIConfig.detailsPageActionTextSize, height: 1, color: enabled ? UIConfig.detailsPageActionTextColor(context) : disabled)),
      onPressed: onPressed,
      onLongPress: alternate,
      onSecondaryTap: alternate,
    );
  }

  final colors = Theme.of(context).colorScheme;
  final tooltip = value == action.label || action == DetailAction.torrent ? value : '${action.label} · $value';
  if (location == DetailActionLocation.menu) {
    return Builder(builder: (menuContext) {
      void openAlternate() {
        Navigator.pop(menuContext);
        alternate!();
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: alternate == null ? null : openAlternate,
        onSecondaryTap: alternate == null ? null : openAlternate,
        child: PopupMenuItem<int>(
          enabled: enabled,
          onTap: onPressed,
          height: 42,
          child: Row(children: [
            Expanded(child: Text(tooltip, maxLines: 2, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 10),
            Icon(icon, size: 20, color: enabled ? color : Theme.of(context).disabledColor),
          ]),
        ),
      );
    });
  }

  final primary = location == DetailActionLocation.primary;
  final tonal = location == DetailActionLocation.tonal;
  final style = TextButton.styleFrom(
    foregroundColor: primary
        ? colors.onPrimary
        : tonal
            ? colors.onSecondaryContainer
            : colors.onSurface,
    backgroundColor: primary
        ? colors.primary
        : tonal
            ? colors.secondaryContainer
            : null,
    disabledBackgroundColor: primary || tonal ? colors.surfaceContainerHighest : null,
    minimumSize: Size(0, primary || tonal ? 40 : 36),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.standard,
    textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 14, fontWeight: primary || tonal ? FontWeight.w600 : FontWeight.w500),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
  );
  final button = IconTextButton(
    inlineStyle: style,
    icon: Icon(icon, size: 19, color: !enabled || primary ? null : color),
    text: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
    onPressed: onPressed,
    onSecondaryTap: alternate,
    onLongPress: alternate,
  );
  return action == DetailAction.read && value == action.label && preferenceSetting.readFromCover.isTrue
      ? button
      : Tooltip(message: tooltip, waitDuration: const Duration(milliseconds: 600), child: button);
}

class DetailActionMenuEntry extends PopupMenuEntry<int> {
  const DetailActionMenuEntry({super.key, required this.child});
  final Widget child;

  @override
  double get height => 42;

  @override
  bool represents(int? value) => false;

  @override
  State<DetailActionMenuEntry> createState() => _DetailActionMenuEntryState();
}

class _DetailActionMenuEntryState extends State<DetailActionMenuEntry> {
  @override
  Widget build(BuildContext context) => ConstrainedBox(constraints: BoxConstraints(minHeight: widget.height), child: widget.child);
}

Future<void> customizeDetailActions(BuildContext context) async {
  final result = await showDialog<DetailActionSettings>(context: context, builder: (_) => const _CustomizeDialog());
  if (result == null) {
    return;
  }
  try {
    await preferenceSetting.saveMacDetailActions(result);
  } on Exception {
    toast('saveFailed'.tr);
  }
}

class _CustomizeDialog extends StatefulWidget {
  const _CustomizeDialog();

  @override
  State<_CustomizeDialog> createState() => _CustomizeDialogState();
}

class _CustomizeDialogState extends State<_CustomizeDialog> {
  final _order = preferenceSetting.macDetailActions.value.order.toList();
  final _hidden = preferenceSetting.macDetailActions.value.hidden.toSet();

  void _move(int from, int to) => setState(() {
        _order.insert(to, _order.removeAt(from));
      });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = WidgetsLocalizations.of(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: ReorderableListView.builder(
          shrinkWrap: true,
          primary: false,
          buildDefaultDragHandles: false,
          padding: const EdgeInsets.fromLTRB(18, 20, 18, 14),
          header: Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('customizeDetailActions'.tr, style: theme.textTheme.titleLarge?.copyWith(fontSize: 19, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Text('detailActionsHint'.tr, style: TextStyle(color: theme.colorScheme.onSurfaceVariant, fontSize: 14)),
            ]),
          ),
          onReorderItem: _move,
          itemCount: _order.length,
          itemBuilder: (context, index) {
            final action = _order[index];
            final shown = !_hidden.contains(action);
            void toggle() => setState(() => shown ? _hidden.add(action) : _hidden.remove(action));
            return Row(key: ValueKey(action), children: [
              ReorderableDragStartListener(
                index: index,
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: Padding(padding: const EdgeInsets.all(6), child: Icon(Icons.drag_indicator, color: theme.colorScheme.onSurfaceVariant)),
                ),
              ),
              Checkbox(
                semanticLabel: action.label,
                value: shown,
                onChanged: (_) => toggle(),
              ),
              Expanded(
                child: InkWell(
                  canRequestFocus: false,
                  excludeFromSemantics: true,
                  borderRadius: BorderRadius.circular(6),
                  onTap: toggle,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: Text(action.label, style: TextStyle(fontSize: 15, color: shown ? theme.colorScheme.onSurface : theme.colorScheme.onSurfaceVariant)),
                  ),
                ),
              ),
              IconButton(
                tooltip: strings.reorderItemUp,
                icon: const Icon(Icons.arrow_upward_rounded, size: 19),
                onPressed: index == 0 ? null : () => _move(index, index - 1),
              ),
              IconButton(
                tooltip: strings.reorderItemDown,
                icon: const Icon(Icons.arrow_downward_rounded, size: 19),
                onPressed: index == _order.length - 1 ? null : () => _move(index, index + 1),
              ),
            ]);
          },
          footer: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                    onPressed: () => setState(() {
                          _order
                            ..clear()
                            ..addAll(DetailAction.values);
                          _hidden.clear();
                        }),
                    child: Text('rankRestoreTiming'.tr)),
                TextButton(onPressed: () => Navigator.pop(context), child: Text('cancel'.tr)),
                FilledButton(onPressed: () => Navigator.pop(context, DetailActionSettings(_order, _hidden)), child: Text('OK'.tr)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
