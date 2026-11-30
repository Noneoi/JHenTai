import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../service/archive_download_service.dart';
import '../service/gallery_download/gallery_download_service.dart';

/// Only existing tasks need per-gallery status listeners. Scrolling past an
/// uncollected gallery leaves no entry for its GID in either controller.
class GalleryLibraryBadges extends StatelessWidget {
  const GalleryLibraryBadges({super.key, required this.gid, this.color, this.onCover = false});

  final int gid;
  final Color? color;
  final bool onCover;

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      GetBuilder<GalleryDownloadService>(
        global: false,
        init: galleryDownloadService,
        autoRemove: false,
        id: galleryDownloadService.galleryCountChangedId,
        filter: (service) => service.galleryDownloadInfos[gid] ?? false,
        builder: (service) => service.containGallery(gid)
            ? GetBuilder<GalleryDownloadService>(
                global: false,
                init: service,
                autoRemove: false,
                id: '${service.galleryDownloadSuccessId}::$gid',
                builder: (_) {
                  final complete = service.galleryDownloadInfos[gid]?.downloadProgress.downloadStatus == DownloadStatus.downloaded;
                  return _badge(context, complete ? Icons.download_done : Icons.downloading,
                      complete ? 'galleryDownloadComplete' : 'galleryDownloadIncomplete');
                },
              )
            : const SizedBox.shrink(),
      ),
      GetBuilder<ArchiveDownloadService>(
        global: false,
        init: archiveDownloadService,
        autoRemove: false,
        id: archiveDownloadService.galleryCountChangedId,
        filter: (service) => service.archiveDownloadInfos[gid] ?? false,
        builder: (service) => service.containArchive(gid)
            ? GetBuilder<ArchiveDownloadService>(
                global: false,
                init: service,
                autoRemove: false,
                id: '${ArchiveDownloadService.archiveStatusId}::$gid',
                filter: (_) => service.archiveDownloadInfos[gid]?.archiveStatus == ArchiveStatus.completed,
                builder: (_) {
                  final complete = service.archiveDownloadInfos[gid]?.archiveStatus == ArchiveStatus.completed;
                  return _badge(context, complete ? Icons.archive : Icons.inventory_2_outlined,
                      complete ? 'galleryArchiveComplete' : 'galleryArchiveIncomplete');
                },
              )
            : const SizedBox.shrink(),
      ),
    ]);
  }

  Widget _badge(BuildContext context, IconData icon, String labelKey) {
    final label = labelKey.tr;
    return Tooltip(
      message: label,
      triggerMode: TooltipTriggerMode.manual,
      excludeFromSemantics: true,
      child: Container(
        margin: const EdgeInsetsDirectional.only(end: 3),
        padding: onCover ? const EdgeInsets.all(2) : null,
        decoration: onCover ? BoxDecoration(color: Theme.of(context).colorScheme.surface, borderRadius: BorderRadius.circular(4)) : null,
        child: Icon(icon, size: 14, color: color ?? Theme.of(context).colorScheme.onSurface, semanticLabel: label),
      ),
    );
  }
}
