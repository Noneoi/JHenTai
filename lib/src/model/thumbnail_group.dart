import 'dart:math' as math;

import 'detail_page_info.dart';
import 'gallery_image_page_url.dart';
import 'gallery_thumbnail.dart';

typedef NumberedThumbnail = ({int imageIndex, GalleryThumbnail thumbnail});

class ThumbnailGroup {
  final int index;
  final List<NumberedThumbnail> images;

  const ThumbnailGroup(this.index, this.images);

  factory ThumbnailGroup.fromResponse(int index, int gid, int imageCount, DetailPageInfo info) => ThumbnailGroup._number(
        index,
        gid,
        info.thumbnails,
        info.imageNoFrom,
        math.min(info.imageNoTo, math.min(imageCount, info.imageCount) - 1),
        completeRange: info.imageNoTo - info.imageNoFrom + 1 == info.thumbnails.length,
      );

  // The inline preview only carries links. Ask the server for its range if a source page can't be identified.
  static ThumbnailGroup? fromPreview(int index, int gid, int imageCount, Iterable<GalleryThumbnail> thumbnails) {
    final group = ThumbnailGroup._number(index, gid, thumbnails, 0, imageCount - 1, completeRange: false);
    return group.images.isNotEmpty && group.images.length == thumbnails.length ? group : null;
  }

  factory ThumbnailGroup._number(int index, int gid, Iterable<GalleryThumbnail> thumbnails, int first, int last, {required bool completeRange}) {
    final images = <NumberedThumbnail>[];
    final seen = <int>{};
    for (final (offset, thumbnail) in thumbnails.indexed) {
      final page = sourcePage(thumbnail.href);
      if (page != null && page.gid != gid) {
        continue;
      }
      final int? imageIndex = page?.index ?? (completeRange ? first + offset : null);
      if (imageIndex != null && imageIndex >= 0 && imageIndex >= first && imageIndex <= last && seen.add(imageIndex)) {
        images.add((imageIndex: imageIndex, thumbnail: thumbnail));
      }
    }
    return ThumbnailGroup(index, images);
  }

  static final _mpvPage = RegExp(r'/mpv/(\d+)/[^/#]+/?#page(\d+)$');

  static ({int gid, int index})? sourcePage(String href) {
    // Relative links use the same /s path on both sites.
    final link = GalleryImagePageUrl.tryParse(href.startsWith('/') ? 'https://e-hentai.org$href' : href);
    if (link != null) {
      return (gid: link.gid, index: link.pageNo - 1);
    }
    final match = _mpvPage.firstMatch(href);
    if (match == null) {
      return null;
    }
    final gid = int.tryParse(match.group(1)!);
    final page = int.tryParse(match.group(2)!);
    return gid == null || page == null ? null : (gid: gid, index: page - 1);
  }
}
