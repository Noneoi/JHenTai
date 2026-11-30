import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../service/gallery_download/gallery_download_service.dart';
import '../../../service/gallery_download/mac_download_notification_service.dart';
import '../../../setting/download_setting.dart';
import '../../../widget/eh_download_dialog.dart';

class MacGalleryGroupPreference extends StatelessWidget {
  const MacGalleryGroupPreference({super.key});

  String _label(GalleryDownloadGroupMode mode) => switch (mode) {
        GalleryDownloadGroupMode.automatic => 'default'.tr,
        GalleryDownloadGroupMode.lastUsed => 'lastUsedGalleryGroup'.tr,
        GalleryDownloadGroupMode.fixed => 'fixedGalleryGroup'.tr,
      };

  @override
  Widget build(BuildContext context) => Obx(() {
        final mode = downloadSetting.galleryDownloadGroupMode;
        return ListTile(
          title: Text('defaultGalleryGroup'.tr),
          subtitle: Text(mode == GalleryDownloadGroupMode.fixed ? '${_label(mode)} · ${downloadSetting.defaultGalleryGroup.value!}' : _label(mode)),
          trailing: const Icon(Icons.keyboard_arrow_right),
          onTap: () => _choose(context, mode),
          onLongPress: () => downloadSetting.saveDefaultGalleryGroup(null),
        );
      });

  Future<void> _choose(BuildContext context, GalleryDownloadGroupMode current) async {
    final mode = await showDialog<GalleryDownloadGroupMode>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('defaultGalleryGroup'.tr),
        children: [
          for (final mode in [GalleryDownloadGroupMode.automatic, GalleryDownloadGroupMode.lastUsed, GalleryDownloadGroupMode.fixed])
            Semantics(
              checked: current == mode,
              inMutuallyExclusiveGroup: true,
              child: SimpleDialogOption(
                onPressed: () => Navigator.pop(context, mode),
                child: Row(children: [
                  Icon(current == mode ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 20),
                  const SizedBox(width: 12),
                  Expanded(child: Text(_label(mode))),
                ]),
              ),
            ),
        ],
      ),
    );
    if (mode == null || !context.mounted) {
      return;
    }
    if (mode == GalleryDownloadGroupMode.fixed) {
      final result = await showDialog<({String group, bool downloadOriginalImage})>(
        context: context,
        builder: (_) => EHDownloadDialog(
          title: 'chooseGroup'.tr,
          currentGroup: downloadSetting.defaultGalleryGroup.value ?? 'default'.tr,
          candidates: galleryDownloadService.allGroups,
          preferredGroups: downloadSetting.preferredGalleryGroups,
        ),
      );
      if (result != null) {
        await downloadSetting.saveGalleryDownloadGroupMode(mode, fixedGroup: result.group);
      }
    } else {
      await downloadSetting.saveGalleryDownloadGroupMode(mode);
    }
  }
}

class MacActiveGalleryLimitPreference extends StatelessWidget {
  const MacActiveGalleryLimitPreference({super.key});

  @override
  Widget build(BuildContext context) => Obx(() {
        final limit = downloadSetting.activeGalleryLimit.value;
        return ListTile(
          title: Text('activeGalleryLimit'.tr),
          subtitle: Text('${limit ?? 'originalGalleryScheduling'.tr}\n${'activeGalleryLimitHint'.tr}'),
          trailing: const Icon(Icons.keyboard_arrow_right),
          onTap: () => _choose(context, limit),
        );
      });

  Future<void> _choose(BuildContext context, int? current) async {
    int? entered = current;
    final choice = await showDialog<({int? limit})>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          title: Text('activeGalleryLimit'.tr),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextFormField(
              initialValue: current?.toString(),
              decoration: InputDecoration(labelText: 'numberOfGalleries'.tr, hintText: '1'),
              keyboardType: TextInputType.number,
              onChanged: (text) => setState(() => entered = int.tryParse(text.trim(), radix: 10)),
              onFieldSubmitted: (_) {
                if (entered != null && entered! > 0) {
                  Navigator.pop(context, (limit: entered));
                }
              },
            ),
            TextButton(onPressed: () => Navigator.pop(context, (limit: null)), child: Text('originalGalleryScheduling'.tr)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text('cancel'.tr)),
            TextButton(onPressed: entered != null && entered! > 0 ? () => Navigator.pop(context, (limit: entered)) : null, child: Text('OK'.tr)),
          ],
        ),
      ),
    );
    if (choice != null) {
      await downloadSetting.saveActiveGalleryLimit(choice.limit);
    }
  }
}

class MacDownloadNotificationsPreference extends StatefulWidget {
  const MacDownloadNotificationsPreference({super.key});

  @override
  State<MacDownloadNotificationsPreference> createState() => _MacDownloadNotificationsPreferenceState();
}

class _MacDownloadNotificationsPreferenceState extends State<MacDownloadNotificationsPreference> {
  bool pending = false;

  @override
  Widget build(BuildContext context) => Obx(() {
        final service = macDownloadNotificationService;
        final enabled = service.enabled.value;
        final status = service.status.value;
        final String label;
        if (!enabled) {
          label = 'downloadNotificationsOff';
        } else if (status.canDisplay) {
          label = 'downloadNotificationsOn';
        } else if (status.isAuthorized) {
          label = 'downloadNotificationsHidden';
        } else if (status.authorization == MacDownloadNotificationAuthorization.denied) {
          label = 'downloadNotificationsDenied';
        } else if (status.authorization == MacDownloadNotificationAuthorization.notDetermined && !status.requestFailed) {
          label = 'downloadNotificationsUndecided';
        } else {
          label = 'downloadNotificationsUnavailable';
        }
        return SwitchListTile(
          title: Text('downloadNotifications'.tr),
          subtitle: Text(label.tr),
          value: enabled,
          onChanged: pending ? null : _toggle,
        );
      });

  Future<void> _toggle(bool value) async {
    if (pending) {
      return;
    }
    setState(() => pending = true);
    try {
      await macDownloadNotificationService.setEnabled(value);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('operationFailed'.tr)));
      }
    } finally {
      if (mounted) {
        setState(() => pending = false);
      }
    }
  }
}
