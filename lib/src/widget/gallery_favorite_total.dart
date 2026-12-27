import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';

import '../model/gallery_url.dart';
import '../network/eh_request.dart';
import '../setting/preference_setting.dart';

/// Read-only metadata, separate from the folder, heart and read-later controls.
class GalleryFavoriteTotalLabel extends StatelessWidget {
  const GalleryFavoriteTotalLabel({super.key, required this.address, this.compact = false, this.onCover = false});

  final GalleryUrl address;
  final bool compact;
  final bool onCover;

  static final _timestamp = DateFormat('yyyy-MM-dd HH:mm:ss', 'en_US');

  @override
  Widget build(BuildContext context) {
    final totals = ehRequest.favoriteTotals;
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: totals,
      builder: (context, _) {
        final value = totals.lookup(address.url);
        final utc = preferenceSetting.showUtcTime.isTrue;
        final message = value == null
            ? 'galleryTotalUnknown'.tr
            : 'galleryTotalDetails'.trParams({
                'count': '${value.count}',
                'time': utc ? '${_timestamp.format(value.fetchedAt.toUtc())} UTC' : _timestamp.format(value.fetchedAt.toLocal()),
              });
        final label = Text(
          'galleryTotal'.trParams({'count': value?.count.toString() ?? '—'}),
          semanticsLabel: message,
          style: TextStyle(
            fontSize: compact ? 10 : 12,
            height: 1.3,
            color: onCover ? Colors.white : colors.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
        return Tooltip(
          message: message,
          excludeFromSemantics: true,
          triggerMode: TooltipTriggerMode.manual,
          child: label,
        );
      },
    );
  }
}
