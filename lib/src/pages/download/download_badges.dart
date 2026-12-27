import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../config/ui_config.dart';
import '../../service/super_resolution_service.dart';

List<Widget> downloadBadges(
  BuildContext context, {
  required int? gid,
  required SuperResolutionType? type,
  required bool isOriginal,
  bool grid = false,
}) {
  Widget badge(String label, {SuperResolutionStatus? status}) {
    final color = grid ? UIConfig.onBackGroundColor(context) : UIConfig.resumePauseButtonColor(context);
    final original = status == null;
    final circle = status == SuperResolutionStatus.success;
    return Container(
      margin: switch ((grid, original)) {
        (true, true) => null,
        (true, false) => const EdgeInsets.only(right: 4),
        (false, true) when type == SuperResolutionType.archive => const EdgeInsets.only(right: 8),
        _ => const EdgeInsets.symmetric(horizontal: 6),
      },
      padding: EdgeInsets.symmetric(horizontal: grid || original ? 2 : 4),
      decoration: BoxDecoration(
        color: grid ? UIConfig.backGroundColor(context) : null,
        border: Border.all(color: color),
        borderRadius: circle ? null : BorderRadius.circular(4),
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          color: color,
          fontWeight: original && !grid ? FontWeight.bold : null,
          decoration: status == SuperResolutionStatus.paused ? TextDecoration.lineThrough : null,
        ),
      ),
    );
  }

  return [
    if (isOriginal && !grid) badge('original'.tr),
    if (gid != null && gid > 0 && type != null)
      GetBuilder<SuperResolutionService>(
        id: '${SuperResolutionService.superResolutionId}::$gid',
        builder: (service) {
          final info = service.get(gid, type);
          if (info == null || info.type != type) {
            return const SizedBox.shrink();
          }
          final pages = info.imageStatuses;
          final label = info.status == SuperResolutionStatus.running
              ? 'AI(${pages.where((status) => status == SuperResolutionStatus.success).length}/${pages.length})'
              : 'AI';
          return badge(label, status: info.status);
        },
      ),
    if (isOriginal && grid) badge('original'.tr),
  ];
}
