import 'dart:io';

import 'package:extended_image/extended_image.dart' show ExtendedResizeImage;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../config/ui_config.dart';
import '../extension/widget_extension.dart';
import '../service/archive_download_service.dart';
import '../setting/advanced_setting.dart';
import 'eh_image.dart';

class EHArchiveCover extends StatelessWidget {
  const EHArchiveCover({super.key, required this.gid, required this.fallback});

  final int gid;
  final EHImage fallback;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) {
      return fallback;
    }

    return GetBuilder<ArchiveDownloadService>(
      id: '${ArchiveDownloadService.archiveStatusId}::$gid',
      builder: (service) => Obx(() {
        if (advancedSetting.inNoImageMode.isTrue) {
          return fallback;
        }

        final lookup = service.getLocalArchiveCover(gid);
        if (lookup == null) {
          return fallback;
        }

        return FutureBuilder<File?>(
          future: lookup,
          builder: (context, snapshot) {
            final ready = snapshot.connectionState == ConnectionState.done;
            // A pending snapshot can still contain the previous archive's file.
            final file = ready ? snapshot.data : null;
            if (ready && file == null) {
              return fallback;
            }

            final loading = Center(child: UIConfig.loadingAnimation(context));
            return Container(
              width: fallback.autoLayout ? double.infinity : fallback.containerWidth,
              height: fallback.autoLayout ? double.infinity : fallback.containerHeight,
              decoration: BoxDecoration(color: fallback.containerColor, borderRadius: fallback.borderRadius),
              child: file == null
                  ? loading
                  : Image(
                      image: ExtendedResizeImage.resizeIfNeeded(provider: _ArchiveFileImage(file), maxBytes: fallback.maxBytes),
                      fit: fallback.fit,
                      frameBuilder: (context, image, frame, synchronous) {
                        if (frame == null) {
                          return loading;
                        }
                        final clipped = ClipRRect(borderRadius: fallback.borderRadius, child: image);
                        return fallback.forceFadeIn || !synchronous ? clipped.fadeIn() : clipped;
                      },
                      errorBuilder: (context, error, stack) {
                        service.reportLocalArchiveCoverFailure(gid, lookup);
                        return fallback;
                      },
                    ),
            );
          },
        );
      }),
    );
  }
}

// Re-extracting an archive can replace the image bytes at exactly the same path.
class _ArchiveFileImage extends FileImage {
  const _ArchiveFileImage(super.file);

  @override
  bool operator ==(Object other) => other is _ArchiveFileImage && identical(file, other.file);

  @override
  int get hashCode => identityHashCode(file);
}
