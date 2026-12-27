import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../setting/user_setting.dart';
import 'ranklist_filter.dart';
import 'ranklist_page_logic.dart';
import 'ranklist_timing_dialog.dart';

class RanklistFilterBar extends StatefulWidget {
  final RanklistPageLogic logic;

  const RanklistFilterBar({super.key, required this.logic});

  @override
  State<RanklistFilterBar> createState() => _RanklistFilterBarState();
}

class _RanklistFilterBarState extends State<RanklistFilterBar> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  bool _exclude = false;
  String? _errorKey;

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _submit() {
    if (_input.value.isComposingRangeValid && !_input.value.composing.isCollapsed) {
      return;
    }
    final result = widget.logic.addFilter(_input.text, exclude: _exclude);
    if (result == RanklistFilterAddResult.added) {
      _input.clear();
    }
    setState(() {
      _errorKey = switch (result) {
        RanklistFilterAddResult.added => null,
        RanklistFilterAddResult.invalid => 'rankInvalidFilter',
        RanklistFilterAddResult.duplicate => 'rankDuplicateFilter',
      };
    });
    _focus.requestFocus();
  }

  void _clear() {
    widget.logic.clearFilters();
    _input.clear();
    setState(() {
      _errorKey = null;
      _exclude = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final filters = widget.logic.state.filters;
    final mode = PopupMenuButton<bool>(
      initialValue: _exclude,
      position: PopupMenuPosition.under,
      onSelected: (exclude) {
        setState(() {
          _exclude = exclude;
          _errorKey = null;
        });
        _focus.requestFocus();
      },
      itemBuilder: (_) => [
        PopupMenuItem(value: false, child: Text('rankInclude'.tr)),
        PopupMenuItem(value: true, child: Text('rankExclude'.tr)),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: Text(_exclude ? 'rankExclude'.tr : 'rankInclude'.tr, style: theme.textTheme.labelLarge)),
          const Icon(Icons.arrow_drop_down),
        ]),
      ),
    );
    final input = TextField(
      controller: _input,
      focusNode: _focus,
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        isDense: true,
        border: const OutlineInputBorder(),
        labelText: 'rankFilterInput'.tr,
        hintText: 'language:chinese',
        suffixIcon: IconButton(icon: const Icon(Icons.add), tooltip: 'rankAddFilter'.tr, onPressed: _submit),
      ),
      onChanged: (_) {
        if (_errorKey != null) {
          setState(() => _errorKey = null);
        }
      },
      onEditingComplete: () {}, // Keep the field focused for the next condition.
      onSubmitted: (_) => _submit(),
    );
    final settings = IconButton(
      icon: const Icon(Icons.settings_outlined),
      tooltip: 'rankTimingTitle'.tr,
      onPressed: () => showDialog<void>(
        context: context,
        builder: (context) => Localizations.override(context: context, locale: Get.locale, child: const RanklistTimingDialog()),
      ),
    );

    final hidden = widget.logic.state.useHiddenTags;
    final tagSwitch = Obx(() {
      final signedIn = userSetting.hasLoggedIn();
      return Tooltip(
        message: signedIn ? 'rankHiddenScope'.tr : 'needLoginToOperate'.tr,
        child: TextButton.icon(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          onPressed: signedIn ? () => widget.logic.toggleHiddenTags(!hidden) : null,
          icon: Icon(hidden ? Icons.check_box_outlined : Icons.check_box_outline_blank, size: 17),
          label: Wrap(spacing: 5, children: [
            Text('rankHiddenTags'.tr),
            if (hidden) Text('(${widget.logic.state.hiddenTagCount})'),
          ]),
        ),
      );
    });

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(builder: (context, constraints) {
            if (constraints.maxWidth < MediaQuery.textScalerOf(context).scale(266) + kMinInteractiveDimension) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  input,
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Flexible(child: mode), settings]),
                ],
              );
            }
            return Row(children: [mode, const SizedBox(width: 12), Expanded(child: input), settings]);
          }),
          if (_errorKey != null)
            Semantics(
              liveRegion: true,
              child: Text(_errorKey!.tr, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            ),
          Wrap(
            spacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('rankFilterScope'.tr, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              Semantics(checked: hidden, child: tagSwitch),
            ],
          ),
          if (filters.isNotEmpty)
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final filter in filters) _buildChip(filter),
                TextButton(onPressed: _clear, child: Text('rankClearFilters'.tr)),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildChip(RanklistFilter filter) {
    final mode = filter.exclude ? 'rankExclude'.tr : 'rankInclude'.tr;
    final label = '$mode · ${filter.label}';
    return InputChip(
      key: ValueKey(filter),
      label: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
      tooltip: label,
      onDeleted: () => widget.logic.removeFilter(filter),
      deleteButtonTooltipMessage: 'removeSearchFilter'.trParams({'filter': label}),
    );
  }
}
