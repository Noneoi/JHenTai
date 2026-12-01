import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../consts/eh_consts.dart';
import 'gallery.dart';
import 'gallery_page.dart';
import 'gallery_url.dart';
import 'search_config.dart';

enum SearchResumeSite {
  eh(EHConsts.EHIndex),
  ex(EHConsts.EXIndex);

  const SearchResumeSite(this.indexUrl);

  final String indexUrl;

  static SearchResumeSite get current => EHConsts.EIndex == EHConsts.EHIndex ? eh : ex;
}

enum SearchResumeOutcome { found, nearby, queryStart, noVisibleResults, unavailable }

typedef SearchResumeResult = ({SearchResumeOutcome outcome, Gallery? gallery});

/// A locally saved position in a gallery results list.
class SearchResumePosition {
  factory SearchResumePosition.capture({
    required SearchConfig config,
    required SearchResumeSite site,
    required Gallery target,
    required GalleryPageRequest request,
  }) {
    return SearchResumePosition._(
      config: config,
      site: site,
      gid: target.gid,
      token: target.token,
      request: (prevGid: validGalleryPageCursor(request.prevGid), nextGid: validGalleryPageCursor(request.nextGid), seek: request.seek),
      publishedDay: galleryPublishedDay(target),
      savedAt: DateTime.now().toUtc(),
    );
  }

  SearchResumePosition._({
    required SearchConfig config,
    required this.site,
    required int gid,
    required String token,
    required this.request,
    required this.publishedDay,
    required this.savedAt,
  })  : _config = config.copyWith(),
        gallery = GalleryUrl(isEH: site == SearchResumeSite.eh, gid: gid, token: token),
        id = idFor(config, site);

  final String id;
  final SearchConfig _config;
  final SearchResumeSite site;
  final GalleryUrl gallery;
  final GalleryPageRequest request;
  final DateTime? publishedDay;
  final DateTime savedAt;

  SearchConfig get config => _config.copyWith();

  static String idFor(SearchConfig config, SearchResumeSite site) {
    final query = jsonEncode([
      site.name,
      config.searchType.name,
      if (config.searchType == SearchType.gallery) config.publishDateOrder.name,
      SplayTreeMap<String, dynamic>.of(config.effectiveQueryParameters()),
    ]);
    return sha256.convert(utf8.encode(query)).toString();
  }

  bool matchesGallery(Gallery candidate) => candidate.gid == gallery.gid && candidate.token == gallery.token;

  String encode() => jsonEncode({
        'version': 1,
        'site': site.name,
        'config': _config,
        'gid': gallery.gid,
        'token': gallery.token,
        if (request.prevGid != null) 'prev': request.prevGid,
        if (request.nextGid != null) 'next': request.nextGid,
        if (request.seek case final seek?) 'seek': _formatDay(seek),
        if (publishedDay case final day?) 'publishedDay': _formatDay(day),
      });

  static SearchResumePosition? decode(String encoded, {required String id, required String timestamp}) {
    try {
      final data = jsonDecode(encoded) as Map<String, dynamic>;
      final site = switch (data['site']) {
        'eh' => SearchResumeSite.eh,
        'ex' => SearchResumeSite.ex,
        _ => null,
      };
      final gid = data['gid'];
      final token = data['token'];
      final micros = int.tryParse(timestamp);
      if (data['version'] != 1 || site == null || gid is! int || gid <= 0 || token is! String || !GalleryUrl.isValidToken(token) || micros == null) {
        return null;
      }

      final config = SearchConfig.fromJson(data['config'] as Map<String, dynamic>);
      if (config.searchType != SearchType.gallery) {
        return null;
      }
      final position = SearchResumePosition._(
        config: config,
        site: site,
        gid: gid,
        token: token,
        request: (prevGid: validGalleryPageCursor(data['prev']), nextGid: validGalleryPageCursor(data['next']), seek: _parseDay(data['seek'])),
        publishedDay: _parseDay(data['publishedDay']),
        savedAt: DateTime.fromMicrosecondsSinceEpoch(micros, isUtc: true),
      );
      return position.id == id ? position : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  static final _publishedDayPattern = RegExp(r'^(\d{4}-\d{2}-\d{2})(?:\s|$)');

  static DateTime? galleryPublishedDay(Gallery gallery) => _parseDay(_publishedDayPattern.firstMatch(gallery.publishTime.trim())?.group(1));

  static DateTime? _parseDay(Object? value) {
    if (value is! String || value.length != 10) {
      return null;
    }
    final day = DateTime.tryParse(value);
    return day != null && _formatDay(day) == value ? day : null;
  }

  static String _formatDay(DateTime day) => day.toIso8601String().substring(0, 10);
}
