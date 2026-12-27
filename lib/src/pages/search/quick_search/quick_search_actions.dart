import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../model/search_config.dart';
import '../../../service/quick_search_service.dart';
import '../../../utils/toast_util.dart';
import '../../../widget/eh_alert_dialog.dart';
import '../../../widget/eh_search_config_dialog.dart';
import '../search_name_dialog.dart';

Future<void> saveQuickSearch(String name, SearchConfig config) async {
  final conflict = await quickSearchService.addQuickSearch(name, config);
  if (conflict == null) {
    toast('saveSuccess'.tr);
  } else {
    toast(conflict == name ? 'sameNameExists'.tr : '${'sameConfigExists'.tr}: $conflict', isShort: false);
  }
}

Future<void> editQuickSearch(QuickSearchEntry entry) async {
  final service = quickSearchService;
  final result = await Get.dialog<Map<String, dynamic>>(
    EHSearchConfigDialog(type: EHSearchConfigDialogType.update, quickSearchName: entry.name, searchConfig: entry.config),
  );
  if (result == null) {
    return;
  }
  final delete = result['delete'] == true;
  final change = delete
      ? await service.removeQuickSearch(entry)
      : await service.updateQuickSearch(entry, name: result['quickSearchName'], config: result['searchConfig']);
  showQuickSearchChange(change, successKey: delete ? null : 'updateSuccess', staleKey: 'failed');
}

void showQuickSearchChange(QuickSearchChange change, {String? successKey, String staleKey = 'quickSearchListChanged'}) {
  final key = switch (change) {
    QuickSearchChange.changed || QuickSearchChange.unchanged => successKey,
    QuickSearchChange.invalidName => 'pleaseInputValidName',
    QuickSearchChange.nameTaken => 'sameNameExists',
    QuickSearchChange.stale => staleKey,
  };
  if (key != null) {
    toast(key.tr);
  }
}

Future<String?> _name(BuildContext context, String title, [String initial = '']) => showDialog<String>(
      context: context,
      builder: (_) => SearchNameDialog(title: title, label: 'groupName'.tr, initialName: initial),
    );

Future<void> chooseQuickSearchGroup(BuildContext context, QuickSearchEntry entry) async {
  final groups = quickSearchService.quickSearchGroups;
  final choice = await showDialog<({bool create, String? id})>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text('chooseGroup'.tr),
      contentPadding: const EdgeInsets.symmetric(vertical: 8),
      content: SizedBox(
        width: 320,
        child: ListView.builder(
          primary: false,
          shrinkWrap: true,
          itemCount: groups.length + 2,
          itemBuilder: (_, index) {
            if (index == 0) {
              return ListTile(
                leading: const Icon(Icons.create_new_folder_outlined),
                title: Text('quickSearchNewGroup'.tr),
                onTap: () => Navigator.pop(dialog, (create: true, id: null)),
              );
            }
            final group = index == 1 ? null : groups[index - 2];
            final selected = entry.group?.id == group?.id;
            return ListTile(
              selected: selected,
              leading: Icon(selected ? Icons.check : Icons.folder_outlined),
              title: Text(group?.name ?? 'quickSearchUngrouped'.tr),
              onTap: () => Navigator.pop(dialog, (create: false, id: group?.id)),
            );
          },
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: Text('cancel'.tr))],
    ),
  );
  if (choice == null || !context.mounted) {
    return;
  }
  if (choice.create) {
    final name = await _name(context, 'quickSearchNewGroup'.tr);
    if (name != null && context.mounted) {
      showQuickSearchChange(await quickSearchService.moveQuickSearchToNewGroup(entry, name));
    }
  } else {
    showQuickSearchChange(await quickSearchService.moveQuickSearch(entry, groupId: choice.id));
  }
}

class QuickSearchGroupMenu extends StatelessWidget {
  const QuickSearchGroupMenu({super.key, required this.group});

  final QuickSearchGroup group;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<VoidCallback>(
      tooltip: 'group'.tr,
      onSelected: (run) => run(),
      itemBuilder: (_) => [
        PopupMenuItem(value: () => _rename(context), child: Text('renameGroup'.tr)),
        PopupMenuItem(value: () => _remove(context), child: Text('deleteGroup'.tr)),
      ],
    );
  }

  Future<void> _rename(BuildContext context) async {
    final name = await _name(context, 'renameGroup'.tr, group.name);
    if (name != null) {
      showQuickSearchChange(await quickSearchService.renameQuickSearchGroup(group, name));
    }
  }

  Future<void> _remove(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => EHDialog(title: 'deleteGroup'.tr, content: 'quickSearchRemoveGroup'.trParams({'name': group.name})),
    );
    if (confirmed == true) {
      showQuickSearchChange(await quickSearchService.removeQuickSearchGroup(group));
    }
  }
}
