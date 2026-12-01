import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../setting/read_setting.dart';
import '../../../../utils/toast_util.dart';
import '../../read_page_state.dart';
import '../../reader_canvas.dart';

/// The index is an original image index, including in a two-page spread.
class DownloadPagePlaceholder extends StatelessWidget {
  final ReadPageState reader;
  final int index;

  const DownloadPagePlaceholder({super.key, required this.reader, required this.index});

  @override
  Widget build(BuildContext context) {
    final gallery = reader.downloadGallery;
    final background = ReaderCanvas.backgroundOf(context);
    if (gallery == null || index >= gallery.pageCount) {
      return _content('downloadPageUnavailable'.tr);
    }

    // Pause, resume and deletion also affect pages whose image URL is still unknown.
    return GetBuilder<GalleryDownloadService>(
      id: '${galleryDownloadService.galleryDownloadProgressId}::${gallery.gid}',
      filter: (_) => reader.currentDownload?.downloadProgress.downloadStatus ?? DownloadStatus.none,
      builder: (service) {
        final status = reader.currentDownload?.downloadProgress.downloadStatus;
        final paused = status == DownloadStatus.paused;
        if ((!paused && status != DownloadStatus.downloading) || gallery.downloadProgress.hasDownloaded[index]) {
          return _content('downloadPageUnavailable'.tr);
        }

        final retrying = !paused && service.isPageRetryInProgress(gallery, index);
        final transferring = gallery.imageAtSync(index) != null;
        final stage = switch (status) {
          DownloadStatus.paused => 'paused',
          _ when retrying => 'downloadPageRetrying',
          _ when transferring => 'downloading',
          _ when gallery.imageHrefs[index] == null => 'parsingPage',
          _ => 'parsingURL',
        };
        final enabled = !paused && !retrying;
        return _content(
          stage.tr,
          indicator: paused
              ? Icon(Icons.pause_circle_outline, color: background.foreground, size: 24)
              : transferring
                  ? _transferProgress(gallery, background.indicator)
                  : CircularProgressIndicator(strokeWidth: 2, color: background.indicator),
          button: GestureDetector(
            // The reader's tap zones also hit-test behind this control.
            // Consume repeated clicks while the button is disabled.
            excludeFromSemantics: true,
            onTap: enabled ? null : () {},
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: background.foreground,
                disabledForegroundColor: background == ReaderBackground.white ? Colors.black54 : Colors.white60,
                side: background == ReaderBackground.black ? null : BorderSide(color: background.foreground.withValues(alpha: 0.6)),
              ),
              onPressed: enabled ? () => _retry(service, gallery) : null,
              child: Text('retryDownloadPage'.tr, semanticsLabel: '$_pageNumber · ${'retryDownloadPage'.tr}'),
            ),
          ),
        );
      },
    );
  }

  String get _pageNumber => 'readerPageNumber'.trParams({'page': '${index + 1}'});

  Widget _content(String status, {Widget? indicator, Widget? button}) {
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (indicator != null) SizedBox.square(dimension: 24, child: indicator),
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(_pageNumber)),
          Semantics(liveRegion: true, child: Text(status)),
          if (button != null) Padding(padding: const EdgeInsets.only(top: 4), child: button),
        ]),
      ),
    );
  }

  Widget _transferProgress(GalleryDownloadInfo gallery, Color? color) {
    final speed = gallery.speedComputer;
    double fraction() {
      final total = speed.imageTotalBytes[index];
      return total > 0 ? (speed.imageDownloadedBytes[index] / total).clamp(0.0, 1.0) : -1;
    }

    return GetBuilder<GalleryDownloadService>(
      id: '${galleryDownloadService.galleryDownloadSpeedComputerId}::${gallery.gid}',
      filter: (_) => fraction(),
      builder: (_) {
        final value = fraction();
        return CircularProgressIndicator(value: value < 0 ? null : value, strokeWidth: 2, color: color);
      },
    );
  }

  Future<void> _retry(GalleryDownloadService service, GalleryDownloadInfo gallery) async {
    switch (await service.retryIncompletePage(gallery, index)) {
      case DownloadPageRetryResult.queued:
        toast('downloadPageRetryQueued'.trParams({'page': '${index + 1}'}), isCenter: false);
      case DownloadPageRetryResult.paused:
        toast('paused'.tr);
      case DownloadPageRetryResult.unavailable:
        toast('downloadPageUnavailable'.tr);
      case DownloadPageRetryResult.alreadyQueued:
      case DownloadPageRetryResult.completed:
        break;
    }
  }
}
