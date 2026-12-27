import 'package:flex_color_picker/flex_color_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/tag_set.dart';

import '../utils/search_util.dart';

enum TagSetStatus { watched, hidden, nope }

typedef OnTagEdited = void Function(WatchedTag oldTag, WatchedTag newTag);
typedef OnTagDeleted = void Function(WatchedTag tag);

/// Detail editor for a single tag: status / weight / color / delete, all in one
/// panel. Changes are staged locally and committed via [onConfirm].
/// Rendered as a centered dialog on desktop and a bottom sheet on mobile.
class EHTagEditDialog extends StatefulWidget {
  final WatchedTag tag;
  final Color? tagSetBackgroundColor;
  final OnTagEdited? onConfirm;
  final OnTagDeleted? onDelete;
  final bool showSearchButton;
  final bool isDialog;

  const EHTagEditDialog({
    Key? key,
    required this.tag,
    this.tagSetBackgroundColor,
    this.onConfirm,
    this.onDelete,
    this.showSearchButton = false,
    required this.isDialog,
  }) : super(key: key);

  @override
  State<EHTagEditDialog> createState() => _EHTagEditDialogState();
}

class _EHTagEditDialogState extends State<EHTagEditDialog> {
  static const List<Color> presetColors = [
    Color(0xFF3377FF),
    Color(0xFFDF4646),
    Color(0xFFFCB417),
    Color(0xFFDDE500),
    Color(0xFF17B91B),
    Color(0xFF68C9DE),
    Color(0xFF9755F5),
    Color(0xFF9E9E9E),
  ];

  late TagSetStatus status;
  late int weight;
  late Color? color;

  TagSetStatus get _originalStatus => widget.tag.watched
      ? TagSetStatus.watched
      : widget.tag.hidden
          ? TagSetStatus.hidden
          : TagSetStatus.nope;

  bool get _hasChanges => status != _originalStatus || weight != widget.tag.weight || color != widget.tag.backgroundColor;

  @override
  void initState() {
    super.initState();
    _readTag();
  }

  @override
  void didUpdateWidget(EHTagEditDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.tag.tagData;
    final after = widget.tag.tagData;
    if (oldWidget.tag.tagId != widget.tag.tagId || before.namespace != after.namespace || before.key != after.key) {
      _readTag();
    }
  }

  void _readTag() {
    status = _originalStatus;
    weight = widget.tag.weight;
    color = widget.tag.backgroundColor;
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.tag.tagData;
    final name = '${data.namespace}:${data.key}';
    final translated = data.translatedNamespace;
    final inheritedColor = widget.tagSetBackgroundColor ??
        (status == TagSetStatus.hidden || weight < 0 ? UIConfig.ehHiddenTagDefaultBackGroundColor : UIConfig.ehWatchedTagDefaultBackGroundColor);
    return SizedBox(
      width: 400,
      child: Padding(
        padding: EdgeInsets.fromLTRB(24, widget.isDialog ? 20 : 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        translated == null ? name : '$translated:${data.tagName}',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      if (translated != null) Text(name, style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
                    ],
                  ),
                ),
                if (widget.showSearchButton)
                  IconButton(
                    icon: const Icon(Icons.search, size: 20),
                    tooltip: 'search'.tr,
                    onPressed: () {
                      if (_close(context)) {
                        newSearch(keyword: name);
                      }
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            _section('status', _statusSelector()),
            const SizedBox(height: 12),
            _section('weight', _weightSelector()),
            const SizedBox(height: 12),
            _section('color', _colorSelector(inheritedColor)),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: Icon(Icons.delete_outline, size: 18, color: UIConfig.alertColor(context)),
                    label: Text('delete'.tr, style: TextStyle(color: UIConfig.alertColor(context))),
                    onPressed: () {
                      if (_close(context)) {
                        widget.onDelete?.call(widget.tag);
                      }
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    icon: const Icon(Icons.check, size: 18),
                    label: Text('OK'.tr),
                    onPressed: _hasChanges ? _confirm : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(String title, Widget child) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title.tr, style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          const SizedBox(height: 4),
          child,
        ],
      );

  Widget _statusSelector() => SegmentedButton<TagSetStatus>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: TagSetStatus.watched, label: Text('watched'.tr), icon: const Icon(Icons.favorite, size: 16)),
          ButtonSegment(value: TagSetStatus.hidden, label: Text('hidden'.tr), icon: const Icon(Icons.not_interested, size: 16)),
          ButtonSegment(value: TagSetStatus.nope, label: Text('nope'.tr), icon: const Icon(Icons.question_mark, size: 16)),
        ],
        selected: {status},
        onSelectionChanged: (selection) => setState(() => status = selection.first),
      );

  Widget _weightSelector() => Row(
        children: [
          IconButton(icon: const Icon(Icons.remove), onPressed: () => _updateWeight(weight - 1)),
          Expanded(
            child: Center(
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _pick<int>(_WeightInputDialog(initialWeight: weight), _updateWeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Text('$weight', style: const TextStyle(fontSize: 16)),
                ),
              ),
            ),
          ),
          IconButton(icon: const Icon(Icons.add), onPressed: () => _updateWeight(weight + 1)),
        ],
      );

  // The color picker is also used by tag sets, where 'default' has a separate meaning.
  Future<void> _pick<T extends Object>(Widget picker, ValueChanged<T> apply) async {
    if (!mounted || !_current(context)) {
      return;
    }
    final tag = widget.tag;
    final result = await showDialog<Object>(context: context, builder: (_) => picker);
    if (result is T && mounted && _current(context) && identical(tag, widget.tag)) {
      apply(result);
    }
  }

  Widget _colorSelector(Color inheritedColor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              _colorChip(inheritedColor, null),
              for (final preset in presetColors) _colorChip(preset, preset),
            ],
          ),
        ),
        TextButton.icon(
          icon: const Icon(Icons.colorize, size: 16),
          label: Text('custom'.tr),
          onPressed: () => _pick<Color>(EHTagColorSettingDialog(initialColor: color ?? inheritedColor), (value) => setState(() => color = value)),
        ),
      ],
    );
  }

  Widget _colorChip(Color chipColor, Color? value) {
    final selected = color == value;
    return GestureDetector(
      onTap: () => setState(() => color = value),
      child: Container(
        width: 36,
        height: 36,
        margin: const EdgeInsets.only(right: 8),
        decoration: BoxDecoration(
          color: chipColor,
          shape: BoxShape.circle,
          border: Border.all(color: selected ? Theme.of(context).colorScheme.primary : Colors.transparent, width: 3),
        ),
        child: selected
            ? Icon(Icons.check, size: 18, color: ThemeData.estimateBrightnessForColor(chipColor) == Brightness.light ? Colors.black : Colors.white)
            : null,
      ),
    );
  }

  void _updateWeight(int newWeight) {
    final clamped = newWeight.clamp(-99, 99);
    if (clamped != weight) {
      setState(() => weight = clamped);
    }
  }

  void _confirm() {
    if (!mounted || !_close(context)) {
      return;
    }
    final updated = widget.tag.copyWith(
      weight: weight,
      watched: status == TagSetStatus.watched,
      hidden: status == TagSetStatus.hidden,
    );
    // copyWith treats a null color as unchanged.
    updated.backgroundColor = color;
    widget.onConfirm?.call(widget.tag, updated);
  }
}

bool _current(BuildContext context) => context.mounted && ModalRoute.of(context)?.isCurrent == true;

// A callback can fire again while the first pop is still animating.
bool _close(BuildContext context, [Object? result]) {
  if (!_current(context)) {
    return false;
  }
  Navigator.of(context).pop(result);
  return true;
}

class _WeightInputDialog extends StatefulWidget {
  final int initialWeight;

  const _WeightInputDialog({required this.initialWeight});

  @override
  State<_WeightInputDialog> createState() => _WeightInputDialogState();
}

class _WeightInputDialogState extends State<_WeightInputDialog> {
  late int? _value = widget.initialWeight;

  bool get _valid => _value != null && _value!.abs() <= 99;

  void _submit() {
    if (mounted && _valid) {
      _close(context, _value);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('weight'.tr),
      content: TextFormField(
        initialValue: '${widget.initialWeight}',
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(signed: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^-?\d{0,3}'))],
        decoration: InputDecoration(errorText: _valid ? null : 'invalid'.tr, hintText: '-99 ~ 99'),
        onChanged: (text) => setState(() => _value = int.tryParse(text)),
        onFieldSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(child: Text('cancel'.tr), onPressed: () => _close(context)),
        TextButton(child: Text('OK'.tr), onPressed: _submit),
      ],
    );
  }
}

class EHTagColorSettingDialog extends StatefulWidget {
  final Color initialColor;

  const EHTagColorSettingDialog({Key? key, required this.initialColor}) : super(key: key);

  @override
  State<EHTagColorSettingDialog> createState() => _EHTagColorSettingDialogState();
}

class _EHTagColorSettingDialogState extends State<EHTagColorSettingDialog> {
  late Color selectedColor = widget.initialColor;

  @override
  Widget build(BuildContext context) {
    return SimpleDialog(
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: ColorPicker(
            color: selectedColor,
            pickersEnabled: const <ColorPickerType, bool>{
              ColorPickerType.both: true,
              ColorPickerType.primary: false,
              ColorPickerType.accent: false,
              ColorPickerType.bw: false,
              ColorPickerType.custom: false,
              ColorPickerType.wheel: true,
            },
            pickerTypeLabels: <ColorPickerType, String>{
              ColorPickerType.both: 'preset'.tr,
              ColorPickerType.wheel: 'custom'.tr,
            },
            enableTonalPalette: true,
            showColorCode: true,
            colorCodeHasColor: true,
            colorCodeTextStyle: const TextStyle(fontSize: 18),
            width: 36,
            height: 36,
            columnSpacing: 16,
            onColorChanged: (Color color) {
              selectedColor = color;
            },
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            TextButton(child: Text('cancel'.tr), onPressed: () => _close(context)),
            TextButton(child: Text('reset'.tr), onPressed: () => _close(context, 'default')),
            TextButton(child: Text('OK'.tr), onPressed: () => _close(context, selectedColor)),
          ],
        ),
      ],
    );
  }
}
