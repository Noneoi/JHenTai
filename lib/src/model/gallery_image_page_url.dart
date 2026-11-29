import 'package:jhentai/src/exception/internal_exception.dart';

import 'gallery_thumbnail.dart';

class GalleryImagePageUrl {
  final bool isEH;

  final String imageToken;

  final int gid;

  final int pageNo;

  const GalleryImagePageUrl({
    required this.isEH,
    required this.gid,
    required this.imageToken,
    required this.pageNo,
  }) : assert(imageToken.length == 10);

  static final _page = RegExp(r'https://e([-x])hentai\.org/s/([a-z0-9]{10})/(\d+)-(\d+)');
  static final _hrefSuffix = RegExp(r'^/?(?:[?#].*)?$');
  static final _mpv = RegExp(r'^https://e([-x])hentai\.org/mpv/(\d+)/[a-z0-9]{10}/?#page(\d+)$');
  static final _originalHash = RegExp(r'^[0-9a-fA-F]{40}$');
  static final _imageToken = RegExp(r'^[0-9a-f]{10}$');

  // EH's f_shash and data-orghash contain the full SHA-1. /s/ uses its first ten hex digits.
  static String? tokenFromHash(String? hash) => hash != null && _originalHash.hasMatch(hash) ? hash.substring(0, 10).toLowerCase() : null;

  static GalleryImagePageUrl? tryParse(String text) => _fromMatch(_page.firstMatch(text));

  static String _absolute(String href, bool relativeToEH) => href.startsWith('/') ? 'https://${relativeToEH ? 'e-hentai' : 'exhentai'}.org$href' : href;

  /// A thumbnail href is a URL, while a pasted search string may contain surrounding text.
  static GalleryImagePageUrl? fromHref(String href, {bool relativeToEH = true}) {
    final url = _absolute(href, relativeToEH);
    final match = _page.matchAsPrefix(url);
    if (match == null || !_imageToken.hasMatch(match[2]!) || (match.end < url.length && !_hrefSuffix.hasMatch(url.substring(match.end)))) {
      return null;
    }
    return _fromMatch(match);
  }

  static ({bool isEH, int gid, int pageNo})? mpvPage(String href, {bool relativeToEH = true}) {
    final match = _mpv.firstMatch(_absolute(href, relativeToEH));
    if (match == null) {
      return null;
    }
    final gid = int.tryParse(match[2]!);
    final pageNo = int.tryParse(match[3]!);
    return gid == null || pageNo == null || pageNo < 1 ? null : (isEH: match[1] == '-', gid: gid, pageNo: pageNo);
  }

  static GalleryImagePageUrl? _fromMatch(Match? match) {
    if (match == null) {
      return null;
    }

    final gid = int.tryParse(match.group(3)!);
    final pageNo = int.tryParse(match.group(4)!);
    if (gid == null || pageNo == null) {
      return null;
    }
    return GalleryImagePageUrl(
      isEH: match.group(1) == '-',
      imageToken: match.group(2)!,
      gid: gid,
      pageNo: pageNo,
    );
  }

  bool matchesThumbnail(GalleryThumbnail thumbnail) {
    final hash = thumbnail.originImageHash;
    if (hash != null && hash.isNotEmpty && tokenFromHash(hash) != imageToken) {
      return false;
    }
    final other = thumbnail.pageUrl(pageNo, relativeToEH: isEH);
    return other != null && other.gid == gid && other.pageNo == pageNo && other.imageToken == imageToken;
  }

  static GalleryImagePageUrl parse(String url) {
    GalleryImagePageUrl? galleryImagePageUrl = tryParse(url);

    if (galleryImagePageUrl == null) {
      throw InternalException(message: 'Parse gallery image page url failed, url:$url');
    }
    return galleryImagePageUrl;
  }

  String get url => isEH ? 'https://e-hentai.org/s/$imageToken/$gid-$pageNo' : 'https://exhentai.org/s/$imageToken/$gid-$pageNo';
}
