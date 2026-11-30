import 'package:jhentai/src/exception/internal_exception.dart';

class GalleryUrl {
  final bool isEH;

  final int gid;

  final String token;

  const GalleryUrl({required this.isEH, required this.gid, required this.token}) : assert(token.length == 10);

  static final _tokenPattern = RegExp(r'^[a-z0-9]{10}$');
  static final _urlPattern = RegExp(r'https://e([-x])hentai\.org/g/(\d+)/([a-z0-9]{10})');

  static bool isValidToken(String token) => _tokenPattern.hasMatch(token);

  static GalleryUrl? tryParse(String url) => _tryParseMatch(_urlPattern.firstMatch(url));

  /// Parses a complete HTTPS gallery address, discarding its query and fragment.
  static GalleryUrl? tryParseAddress(String address) {
    final uri = Uri.tryParse(address);
    if (uri == null || uri.scheme != 'https') {
      return null;
    }
    final location = '${uri.scheme}://${uri.authority}${uri.path}';
    final match = _urlPattern.matchAsPrefix(location);
    if (match == null || (match.end != location.length && location.substring(match.end) != '/')) {
      return null;
    }
    final gallery = _tryParseMatch(match);
    return gallery != null && gallery.gid > 0 ? gallery : null;
  }

  static GalleryUrl? _tryParseMatch(Match? match) {
    if (match == null) {
      return null;
    }
    final gid = int.tryParse(match.group(2)!);
    if (gid == null) {
      return null;
    }

    return GalleryUrl(
      isEH: match.group(1) == '-',
      gid: gid,
      token: match.group(3)!,
    );
  }

  static GalleryUrl parse(String url) {
    final match = _urlPattern.firstMatch(url);
    if (match == null) {
      throw InternalException(message: 'Parse gallery url failed, url:$url');
    }

    return GalleryUrl(
      isEH: match.group(1) == '-',
      gid: int.parse(match.group(2)!),
      token: match.group(3)!,
    );
  }

  String get url => isEH ? 'https://e-hentai.org/g/$gid/$token/' : 'https://exhentai.org/g/$gid/$token/';

  GalleryUrl copyWith({
    bool? isEH,
    int? gid,
    String? token,
  }) {
    return GalleryUrl(
      isEH: isEH ?? this.isEH,
      gid: gid ?? this.gid,
      token: token ?? this.token,
    );
  }

  @override
  String toString() {
    return 'GalleryUrl{isEH: $isEH, gid: $gid, token: $token}';
  }
}
