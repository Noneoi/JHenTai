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

  factory ThumbnailGroup.fromResponse(int index, int gid, int imageCount, DetailPageInfo info) {
    final empty = info.thumbnails.isEmpty && info.imageNoFrom == -1 && info.imageNoTo == -1;
    if (index < 0 ||
        info.currentPageNo != index + 1 ||
        index >= info.pageCount ||
        info.imageCount != imageCount ||
        (!empty && (info.imageNoFrom < 0 || info.imageNoTo < info.imageNoFrom || info.imageNoTo >= imageCount))) {
      throw const FormatException('Thumbnail response does not match the requested group or gallery length');
    }
    return ThumbnailGroup.fromPreview(index, gid, imageCount, info.thumbnails, range: (first: info.imageNoFrom, last: info.imageNoTo));
  }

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
  final ThumbnailGroup? _preview;
  final _groups = <int, ThumbnailGroup>{};
  final _retainedImages = <int, NumberedThumbnail>{};
  int _layoutRevision = 0;

  GalleryThumbnailGroups(this.gid, this.imageCount, {int? groupCount, ThumbnailGroup? preview})
      : _groupCount = groupCount,
        _preview = preview {
    if (preview != null && (preview.images.isNotEmpty || preview.range != null)) {
      _groups[0] = preview;
    }
  }

  ThumbnailGroup? operator [](int index) => _groups[index];
  int get layoutRevision => _layoutRevision;
  List<NumberedThumbnail> get previewImages => (this[0] ?? _preview)?.images ?? const [];

  Iterable<NumberedThumbnail> get loadedImages sync* {
    yield* _retainedImages.values;
    for (final group in _groups.values) {
      yield* group.images;
    }
  }

  int? get firstGroupSize {
    final range = this[0]?.range;
    return range != null && range.first == 0 && range.last >= 0 ? range.last + 1 : null;
  }

  ThumbnailGroup remember(int index, DetailPageInfo info) {
    final group = ThumbnailGroup.fromResponse(index, gid, imageCount, info);
    final previousRange = this[index]?.range;
    if ((_groupCount != null && _groupCount != info.pageCount) || (previousRange != null && previousRange != group.range)) {
      _discardLayout();
    }
    if (this[index] case final old?) {
      _retainImages(old);
    }
    _groupCount = info.pageCount;
    if (_retainedImages.isNotEmpty) {
      for (final image in group.images) {
        _retainedImages.remove(image.imageIndex);
      }
    }
    return _groups[index] = group;
  }

  void _retainImages(ThumbnailGroup group) {
    for (final image in group.images) {
      _retainedImages[image.imageIndex] = image;
    }
  }

  void _discardLayout({ThumbnailGroup? keep}) {
    // Original hrefs survive a change in how the site groups those pages.
    _groups.removeWhere((_, old) {
      if (old.range == null || identical(old, keep)) {
        return false;
      }
      _retainImages(old);
      return true;
    });
    if (keep != null) {
      for (final image in keep.images) {
        _retainedImages.remove(image.imageIndex);
      }
    }
    _layoutRevision++;
  }

  /// Narrow the search using advertised ranges, with one restart after a layout change.
  Future<GalleryThumbnail?> resolve(
    int imageIndex,
    int defaultGroupSize,
    Future<DetailPageInfo?> Function(int index, {required bool refresh}) fetch, {
    bool refreshMissing = false,
    Future<DetailPageInfo?> Function(int index)? resolveGap,
    bool Function()? accept,
    void Function(ThumbnailGroup, DetailPageInfo)? onLoaded,
  }) async {
    for (var search = 0; search < 2; search++) {
      if (_retainedImages[imageIndex] case final known?) {
        return known.thumbnail;
      }
      final lastGroup = (_groupCount ?? imageCount) - 1;
      var low = 0;
      var high = lastGroup;
      var guess = imageIndex ~/ math.max(1, firstGroupSize ?? defaultGroupSize);
      ThumbnailGroup? covering;
      for (final group in _groups.values) {
        final range = group.range;
        if (range != null && range.last < 0) {
          continue;
        }
        if (range != null && imageIndex < range.first) {
          high = math.min(high, group.index - 1);
        } else if (range != null && imageIndex > range.last) {
          low = math.max(low, group.index + 1);
        } else if (group.imageAt(imageIndex) case final thumbnail?) {
          return thumbnail;
        } else if (range != null) {
          covering = group;
        }
      }
      // An advertised range can lack just this original. Revisit that
      // group without treating the gap as evidence of a new layout.
      final gap = search == 0 && covering != null && low <= covering.index && covering.index <= high ? resolveGap : null;
      // If another owner replaced the layout, a past gap no longer
      // justifies restarting from group zero. Preserve explicit refreshes
      // and the normal search for conflicting ranges.
      final force = refreshMissing && (resolveGap == null || (covering != null && gap == null));
      if (covering != null) {
        if (!force && gap == null) {
          return null;
        }
        guess = covering.index;
      }

      final recheck = force && search == 0;
      final conflictingBounds = low > high;
      if (conflictingBounds || (recheck && covering == null && _groupCount != null)) {
        low = 0;
        high = lastGroup;
        guess = covering?.index ?? 0;
      }

      while (low <= high) {
        final index = guess.clamp(low, high);
        final cached = this[index];
        var group = cached;
        var layoutChanged = false;
        final revisit = gap != null && covering?.index == index;
        if (cached?.range == null || recheck || conflictingBounds || revisit) {
          final revision = _layoutRevision;
          final refresh = force || conflictingBounds || revision > 0 || search > 0;
          final info = revisit ? await gap(index) : await fetch(index, refresh: refresh);
          if (info == null || info.pageCount <= 0 || accept?.call() == false) {
            return null;
          }
          if (revision != _layoutRevision) {
            break;
          }
          // An index beyond the current last group can return a valid group at a different index.
          final actual = index >= info.pageCount ? info.currentPageNo - 1 : index;
          final shared = this[actual];
          group = !refresh && actual == index && !identical(shared, cached) && shared?.range != null ? shared! : remember(actual, info);
          onLoaded?.call(group, info);
          layoutChanged = revision != _layoutRevision || actual != index;
          high = math.min(high, info.pageCount - 1);
        }

        final range = group?.range;
        if (range == null || range.last < 0) {
          return null;
        }
        if (imageIndex >= range.first && imageIndex <= range.last) {
          return group?.imageAt(imageIndex);
        }
        if (layoutChanged) {
          break;
        }
        if (imageIndex < range.first) {
          high = index - 1;
        } else {
          low = index + 1;
        }
        if (low > high && search == 0 && !conflictingBounds) {
          _discardLayout(keep: group);
        }
        guess = (low + high) ~/ 2;
      }
    }
    return null;
  }
}
