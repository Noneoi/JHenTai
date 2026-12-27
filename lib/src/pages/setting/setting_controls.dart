import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../extension/widget_extension.dart';

Widget settingPage(BuildContext context, String title, List<Widget> Function() tiles) {
  return Scaffold(
    appBar: AppBar(centerTitle: true, title: Text(title.tr)),
    body: SafeArea(
      child: Obx(() => ListView(
            padding: const EdgeInsets.only(top: 16),
            children: tiles(),
          ).withListTileTheme(context)),
    ),
  );
}

Widget settingSwitch(String title, RxBool field, ValueChanged<bool> save, {String? hint}) {
  return SwitchListTile(
    title: Text(title.tr),
    subtitle: hint == null ? null : Text(hint),
    value: field.value,
    onChanged: save,
  );
}

Widget settingControl(String title, Widget Function(BuildContext context, bool stacked) control, {String? hint, double inlineWidth = 360}) {
  return LayoutBuilder(builder: (context, constraints) {
    final stacked = constraints.maxWidth < inlineWidth * MediaQuery.textScalerOf(context).scale(16) / 16;
    final description = hint == null ? null : Text(hint);
    return ListTile(
      title: Text(title.tr),
      subtitle: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [if (description != null) description, control(context, true)],
            )
          : description,
      trailing: stacked ? null : control(context, false),
    );
  });
}

Widget settingDropdown<T extends Object>(
  String title,
  T value,
  List<T> choices,
  ValueChanged<T> save, {
  String Function(T)? label,
  String? hint,
  Widget? unit,
  bool expanded = false,
}) {
  String text(T choice) => label?.call(choice) ?? (choice is Enum ? choice.name.tr : choice.toString());

  // A legacy default tab can still be active without being offered as a new choice.
  final available = choices.contains(value);
  return settingControl(
    title,
    (context, stacked) {
      final dropdown = DropdownButton<T>(
        value: available ? value : null,
        hint: available ? null : Text(text(value)),
        alignment: stacked ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
        isExpanded: stacked && unit == null,
        itemHeight: stacked ? null : kMinInteractiveDimension,
        elevation: 4,
        items: [for (final choice in choices) DropdownMenuItem(value: choice, child: Text(text(choice)))],
        onChanged: (next) {
          if (next != null) {
            save(next);
          }
        },
      );
      if (unit == null) {
        return dropdown;
      }
      return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        children: [dropdown, unit],
      );
    },
    hint: hint,
    inlineWidth: expanded ? double.infinity : value is int ? 340 : 560,
  );
}
