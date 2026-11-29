import 'dart:math' as math;

import 'detail_page_info.dart';
import 'gallery_image_page_url.dart';
import 'gallery_thumbnail.dart';

typedef NumberedThumbnail = ({int imageIndex, GalleryThumbnail thumbnail});
typedef ThumbnailRange = ({int first, int last});

class ThumbnailGroup {
  final int index;
  final List<NumberedThumbnail> images;
  // Inclusive, zero-based original pages advertised by the site, even if some hrefs are absent.
  final ThumbnailRange? range;

  const ThumbnailGroup(this.index, this.images, {this.range});

  factory ThumbnailGroup.fromResponse(int index, int gid, int imageCount, DetailPageInfo info) =>
      ThumbnailGroup.fromPreview(index, gid, imageCount, info.thumbnails, range: (first: info.imageNoFrom, last: info.imageNoTo));

  factory ThumbnailGroup.fromPreview(int index, int gid, int imageCount, Iterable<GalleryThumbnail> thumbnails, {ThumbnailRange? range}) {
    final images = <NumberedThumbnail>[];
    final seen = <int>{};
    for (final thumbnail in thumbnails) {
      final page = sourcePage(thumbnail.href);
      if (page != null &&
          page.gid == gid &&
          page.index >= 0 &&
          page.index < imageCount &&
          (range == null || (page.index >= range.first && page.index <= range.last)) &&
          seen.add(page.index)) {
        images.add((imageIndex: page.index, thumbnail: thumbnail));
      }
    }
    return ThumbnailGroup(index, images, range: range);
  }

  GalleryThumbnail? imageAt(int index) => images.where((entry) => entry.imageIndex == index).firstOrNull?.thumbnail;

  static ({int gid, int index})? sourcePage(String href) {
    final link = GalleryImagePageUrl.fromHref(href);
    if (link != null) {
      return (gid: link.gid, index: link.pageNo - 1);
    }
    final mpv = GalleryImagePageUrl.mpvPage(href);
    return mpv == null ? null : (gid: mpv.gid, index: mpv.pageNo - 1);
  }
}

/// Thumbnail responses belonging to one edition, shared by its detail, previews and online reader.
class GalleryThumbnailGroups {
  final int gid;
  final int imageCount;
  int? _groupCount;
  final _groups = <int, ThumbnailGroup>{};

  GalleryThumbnailGroups(this.gid, this.imageCount, {int? groupCount, ThumbnailGroup? preview}) : _groupCount = groupCount {
    if (preview != null && (preview.images.isNotEmpty || preview.range != null)) {
      _groups[0] = preview;
    }
  }

  ThumbnailGroup? operator [](int index) => _groups[index];
  Iterable<ThumbnailGroup> get loaded => _groups.values;

  int? get firstGroupSize {
    final range = this[0]?.range;
    return range != null && range.first == 0 && range.last >= 0 ? range.last + 1 : null;
  }

  ThumbnailGroup remember(int index, DetailPageInfo info) {
    final empty = info.thumbnails.isEmpty && info.imageNoFrom == -1 && info.imageNoTo == -1;
    if (info.currentPageNo != index + 1 ||
        index >= info.pageCount ||
        info.imageCount != imageCount ||
        (!empty && (info.imageNoFrom < 0 || info.imageNoTo < info.imageNoFrom || info.imageNoTo >= imageCount))) {
      throw const FormatException('Thumbnail response does not match the requested group or gallery length');
    }
    _groupCount = info.pageCount;
    return _groups[index] = ThumbnailGroup.fromResponse(index, gid, imageCount, info);
  }

  /// Use the first group's span as a hint. A site's actual ranges can be uneven.
  Future<ThumbnailGroup?> resolve(int imageIndex, int defaultGroupSize, Future<DetailPageInfo?> Function(int) fetch,
      {bool refreshMissing = false, void Function(ThumbnailGroup)? onLoaded}) async {
    int low = 0;
    int high = (_groupCount ?? imageCount) - 1;
    int guess = imageIndex ~/ math.max(1, firstGroupSize ?? defaultGroupSize);
    ThumbnailGroup? covering;
    for (final group in loaded) {
      final range = group.range;
      if (range != null && range.last < 0) {
        continue;
      }
      if (range != null && imageIndex < range.first) {
        high = math.min(high, group.index - 1);
      } else if (range != null && imageIndex > range.last) {
        low = math.max(low, group.index + 1);
      } else if (group.imageAt(imageIndex) != null) {
        return group;
      } else if (range != null) {
        covering = group;
      }
    }
    if (covering != null) {
      if (!refreshMissing) {
        return covering;
      }
      guess = covering.index;
    }
    while (low <= high) {
      final index = guess.clamp(low, high);
      var group = this[index];
      final cached = group?.range;
      if (cached == null || (refreshMissing && imageIndex >= cached.first && imageIndex <= cached.last)) {
        final info = await fetch(index);
        if (info == null || info.pageCount <= 0) {
          return null;
        }
        high = math.min(high, info.pageCount - 1);
        if (index > high) {
          continue;
        }
        final shared = this[index];
        group = refreshMissing || shared == null || shared.range == null ? remember(index, info) : shared;
        onLoaded?.call(group);
      }
      final range = group?.range;
      if (range == null || range.last < 0) {
        return null;
      }
      if (imageIndex < range.first) {
        high = index - 1;
      } else if (imageIndex > range.last) {
        low = index + 1;
      } else {
        return group;
      }
      guess = (low + high) ~/ 2;
    }
    return null;
  }
}
