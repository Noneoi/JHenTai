import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../model/gallery.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../widget/eh_image.dart';

Widget buildMacosSearchCardCover(Gallery gallery, Widget cover) {
  if (gallery.blockedByLocalRules) {
    return cover;
  }

  final button = Padding(
    padding: const EdgeInsets.all(4),
    child: GetBuilder<GalleryDownloadService>(
      key: ValueKey(gallery.gid),
      global: false,
      init: galleryDownloadService,
      autoRemove: false,
      id: galleryDownloadService.galleryCountChangedId,
      filter: (service) => service.containGallery(gallery.gid),
      builder: (service) => _DownloadButton(gallery: gallery, inDownloads: service.containGallery(gallery.gid)),
    ),
  );
  // In dense waterfall grids the bottom badges can cover the download target.
  if (cover is EHImage && (cover.containerHeight ?? double.infinity) < 88) {
    return Column(children: [button, cover]);
  }
  return Stack(alignment: AlignmentDirectional.topStart, children: [cover, button]);
}

class _DownloadButton extends StatefulWidget {
  const _DownloadButton({required this.gallery, required this.inDownloads});

  final Gallery gallery;
  final bool inDownloads;

  @override
  State<_DownloadButton> createState() => _DownloadButtonState();
}

class _DownloadButtonState extends State<_DownloadButton> {
  bool _pending = false;

  @override
  Widget build(BuildContext context) {
    final gallery = widget.gallery;
    final inDownloads = widget.inDownloads;
    final label = _pending
        ? 'addingToDownloads'
        : inDownloads
            ? 'alreadyInDownloads'
            : 'downloadToDefaultGroup';
    return IconButton.filledTonal(
      key: ValueKey('macos-search-download-${gallery.gid}'),
      tooltip: '${label.tr}\n${gallery.title}',
      iconSize: 20,
      style: IconButton.styleFrom(
        backgroundColor: Theme.of(context).colorScheme.surface.withValues(alpha: .94),
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: const Size.square(36),
        visualDensity: VisualDensity.standard,
      ),
      icon: _pending
          ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : Icon(inDownloads ? Icons.playlist_add_check : Icons.file_download_outlined),
      onPressed: _enqueue,
    );
  }

  Future<void> _enqueue() async {
    // Keep handling taps while pending so a double click cannot open the parent card.
    if (_pending) {
      return;
    }

    final gallery = widget.gallery;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _pending = true);
    final result = await galleryDownloadService.enqueueGalleryWithDefaults(gallery);
    if (mounted) {
      setState(() => _pending = false);
    }

    // The card can scroll away while the tab remains open, or the tab itself can close.
    if (!messenger.mounted) {
      return;
    }
    final message = switch (result) {
      GalleryEnqueueResult.queued => 'addedToDownloads',
      GalleryEnqueueResult.alreadyExists => 'alreadyInDownloads',
      GalleryEnqueueResult.failed => 'addToDownloadsFailed',
      GalleryEnqueueResult.cancelled => null,
    };
    if (message == null) {
      return;
    }
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text('${message.tr}\n${gallery.title}', maxLines: 3, overflow: TextOverflow.ellipsis)));
  }
}
