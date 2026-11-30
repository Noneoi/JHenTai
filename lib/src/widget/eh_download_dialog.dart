import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/utils/toast_util.dart';

import 'eh_group_name_selector.dart';

class EHDownloadDialog extends StatefulWidget {
  final String title;
  final String? currentGroup;
  final List<String> candidates;
  final bool showDownloadOriginalImageCheckBox;
  final bool downloadOriginalImage;
  final List<String> preferredGroups;

  const EHDownloadDialog({
    Key? key,
    required this.title,
    this.currentGroup,
    required this.candidates,
    this.showDownloadOriginalImageCheckBox = false,
    this.downloadOriginalImage = false,
    this.preferredGroups = const [],
  }) : super(key: key);

  @override
  State<EHDownloadDialog> createState() => _EHDownloadDialogState();
}

class _EHDownloadDialogState extends State<EHDownloadDialog> {
  late String group;
  late List<String> candidates;
  late bool downloadOriginalImage;

  @override
  void initState() {
    super.initState();

    group = widget.currentGroup ?? widget.candidates.firstOrNull ?? 'default'.tr;
    final validGroups = widget.candidates.toSet();
    candidates = <String>{...widget.preferredGroups.where(validGroups.contains), group, ...widget.candidates}.toList();
    if (!UIConfig.isMacOS && widget.currentGroup == null) {
      group = 'default'.tr;
    }
    downloadOriginalImage = widget.downloadOriginalImage;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      scrollable: UIConfig.isMacOS,
      insetPadding: EdgeInsets.symmetric(horizontal: UIConfig.isMacOS ? 16 : 40, vertical: 24),
      contentPadding: const EdgeInsets.only(left: 24, right: 24, bottom: 12, top: 24),
      actionsPadding: const EdgeInsets.only(left: 24, right: 20, bottom: 12),
      content: _buildBody(),
      actions: [
        TextButton(onPressed: _dismiss, child: Text('cancel'.tr)),
        TextButton(
          onPressed: _confirm,
          child: Text('OK'.tr),
        ),
      ],
    );
  }

  void _dismiss([({String group, bool downloadOriginalImage})? result]) {
    if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, result);
    }
  }

  void _confirm() {
    if (group.trim().isEmpty) {
      toast('invalid'.tr);
      if (!UIConfig.isMacOS) {
        _dismiss();
      }
      return;
    }
    _dismiss((group: group, downloadOriginalImage: downloadOriginalImage));
  }

  Widget _buildBody() {
    return SizedBox(
      width: UIConfig.downloadDialogWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          EHGroupNameSelector(
            currentGroup: group,
            candidates: candidates,
            listener: (g) => group = g,
            onSubmitted: UIConfig.isMacOS ? (_) => _confirm() : null,
          ),
          if (widget.showDownloadOriginalImageCheckBox) _buildDownloadOriginalImageCheckBox().marginOnly(top: 16),
        ],
      ),
    );
  }

  Widget _buildDownloadOriginalImageCheckBox() {
    if (UIConfig.isMacOS) {
      return CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('downloadOriginalImage'.tr, style: const TextStyle(fontSize: UIConfig.groupDialogCheckBoxTextSize)),
        subtitle: Text('originalImageQuotaHint'.tr),
        value: downloadOriginalImage,
        activeColor: UIConfig.groupDialogCheckBoxColor(context),
        onChanged: (value) => setState(() => downloadOriginalImage = value ?? false),
      );
    }
    return SizedBox(
      height: UIConfig.downloadDialogCheckBoxHeight,
      width: UIConfig.downloadDialogWidth,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.end,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text('downloadOriginalImage'.tr + ' ?', style: const TextStyle(fontSize: UIConfig.groupDialogCheckBoxTextSize)),
          Checkbox(
            value: downloadOriginalImage,
            activeColor: UIConfig.groupDialogCheckBoxColor(context),
            onChanged: (bool? value) => setState(() => downloadOriginalImage = (value ?? true)),
          ),
        ],
      ),
    );
  }
}
