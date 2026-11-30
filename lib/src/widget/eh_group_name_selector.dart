import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:simple_animations/animation_controller_extension/animation_controller_extension.dart';
import 'package:simple_animations/animation_mixin/animation_mixin.dart';

import '../config/ui_config.dart';

class EHGroupNameSelector extends StatefulWidget {
  final String? currentGroup;
  final List<String> candidates;
  final ValueChanged<String>? listener;
  final ValueChanged<String>? onSubmitted;

  const EHGroupNameSelector({Key? key, this.currentGroup, required this.candidates, this.listener, this.onSubmitted}) : super(key: key);

  @override
  State<EHGroupNameSelector> createState() => _EHGroupNameSelectorState();
}

class _EHGroupNameSelectorState extends State<EHGroupNameSelector> {
  late final TextEditingController textEditingController;
  Set<String>? _candidateNames;
  String? _chipToSelect;
  final _wrappedChips = <String, ChoiceChip>{};

  Set<String> get _names => _candidateNames ??= widget.candidates.toSet();

  @override
  void initState() {
    super.initState();
    textEditingController = TextEditingController(text: widget.currentGroup);
    _chipToSelect = widget.currentGroup;
  }

  @override
  void didUpdateWidget(EHGroupNameSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The same list can be edited to include a name the user already typed.
    _candidateNames = null;
    _chipToSelect = textEditingController.text;
    _wrappedChips.removeWhere((name, _) => !_names.contains(name));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _wrappedChips.clear();
  }

  @override
  void dispose() {
    textEditingController.dispose();
    super.dispose();
  }

  void _changed(String value) {
    if (value != _chipToSelect && (_names.contains(value) || _names.contains(_chipToSelect))) {
      setState(() => _chipToSelect = value);
    }
    widget.listener?.call(value);
  }

  void _choose(String name) {
    textEditingController.value = TextEditingValue(text: name, selection: TextSelection.collapsed(offset: name.length));
    _changed(name);
  }

  @override
  Widget build(BuildContext context) {
    final mac = UIConfig.isMacOS;
    return SizedBox(
      height: mac ? null : UIConfig.groupSelectorHeight,
      width: mac ? double.infinity : UIConfig.groupSelectorWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.candidates.isNotEmpty) ...[
            Container(
              constraints: const BoxConstraints(minHeight: UIConfig.groupSelectorChipsHintHeight),
              alignment: AlignmentDirectional.centerStart,
              padding: const EdgeInsetsDirectional.only(start: 4),
              child: Text('existingGroup'.tr, style: const TextStyle(fontSize: UIConfig.groupSelectorChipsHintTextSize)),
            ),
            if (mac) _buildWrappedChips(context) else _buildHorizontalChips(),
          ],
          _buildTextField().marginOnly(left: 4, top: mac ? 8 : 0),
        ],
      ),
    );
  }

  Widget _buildWrappedChips(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: (MediaQuery.sizeOf(context).height * 0.3).clamp(64.0, 240.0)),
      child: SingleChildScrollView(
        primary: false,
        child: Wrap(
          spacing: 5,
          runSpacing: 4,
          children: [for (final name in widget.candidates) _wrappedChip(name)],
        ),
      ),
    );
  }

  ChoiceChip _wrappedChip(String name) {
    final selected = _chipToSelect == name;
    final chip = _wrappedChips[name];
    if (chip != null && chip.selected == selected) {
      return chip;
    }
    return _wrappedChips[name] = ChoiceChip(
      key: ValueKey(name),
      label: Text(name),
      labelStyle: TextStyle(fontSize: UIConfig.groupSelectorChipTextSize, color: UIConfig.groupSelectorTextColor(context)),
      backgroundColor: UIConfig.groupSelectorChipColor(context),
      selectedColor: UIConfig.groupSelectorSelectedChipColor(context),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      selected: selected,
      onSelected: (_) => _choose(name),
    );
  }

  Widget _buildHorizontalChips() {
    return SizedBox(
      height: UIConfig.groupSelectorChipsHeight,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.zero,
        itemCount: widget.candidates.length,
        itemBuilder: (_, index) {
          final name = widget.candidates[index];
          return GroupChip(text: name, selected: _chipToSelect == name, onTap: () => _choose(name)).marginOnly(right: 4);
        },
      ).enableMouseDrag(withScrollBar: false),
    );
  }

  Widget _buildTextField() {
    return Center(
      child: TextField(
        decoration: InputDecoration(
          isDense: true,
          alignLabelWithHint: true,
          labelText: 'groupName'.tr,
          labelStyle: const TextStyle(fontSize: UIConfig.groupSelectorTextFieldLabelTextSize),
        ),
        style: const TextStyle(fontSize: UIConfig.groupSelectorTextFieldTextSize),
        controller: textEditingController,
        onChanged: _changed,
        onSubmitted: widget.onSubmitted,
      ),
    );
  }
}

class GroupChip extends StatefulWidget {
  final String text;
  final bool selected;
  final VoidCallback? onTap;

  const GroupChip({Key? key, required this.text, required this.selected, this.onTap}) : super(key: key);

  @override
  State<GroupChip> createState() => _GroupChipState();
}

class _GroupChipState extends State<GroupChip> with AnimationMixin {
  bool _selected = false;

  late Animation<double> animation = CurvedAnimation(parent: controller, curve: Curves.easeInOut);

  @override
  void initState() {
    super.initState();

    _selected = widget.selected;
    if (_selected) {
      controller.forward(from: 1);
    }
  }

  @override
  void didUpdateWidget(covariant GroupChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      _selected = widget.selected;
      if (_selected) {
        controller.play(duration: const Duration(milliseconds: 200));
      } else {
        controller.playReverse(duration: const Duration(milliseconds: 200));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
          height: 26,
          decoration: BoxDecoration(
            color: _selected ? UIConfig.groupSelectorSelectedChipColor(context) : UIConfig.groupSelectorChipColor(context),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                heightFactor: animation.value,
                widthFactor: animation.value,
                child: Transform.scale(scale: animation.value, child: Icon(Icons.check, size: 12, color: UIConfig.groupSelectorTextColor(context))),
              ).marginOnly(right: animation.value),
              Text(
                widget.text,
                style: TextStyle(fontSize: UIConfig.groupSelectorChipTextSize, height: 1, color: UIConfig.groupSelectorTextColor(context)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
