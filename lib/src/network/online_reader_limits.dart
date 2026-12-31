import 'dart:io';

import 'package:dio/dio.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:html/dom.dart' show Text;
import 'package:html/parser.dart' show parse;
import 'package:intl/intl.dart';

import '../consts/eh_consts.dart';
import '../database/dao/dio_cache_dao.dart';
import '../exception/eh_parse_exception.dart';
import '../exception/eh_site_exception.dart';
import '../model/detail_page_info.dart';
import 'ranklist_request_gate.dart';

/// Shared only by readers of one site on the same client. Nothing is queued
/// here. Normal requests keep the reader's existing executor and timing.
class OnlineReaderLimits {
  OnlineReaderLimits({DateTime Function()? now, Map<String, OnlineReaderLimits>? sites})
      : _now = now ?? DateTime.now,
        _sites = sites;

  final Map<String, OnlineReaderLimits>? _sites;

  // CDN and fronted addresses belong to the originating site. A canonical
  // cross-site page link or redirect follows the destination's restrictions.
  OnlineReaderLimits forAddress(Uri? uri) {
    final sites = _sites;
    if (sites == null || uri == null || (uri.host != 'e-hentai.org' && uri.host != 'exhentai.org')) {
      return this;
    }
    return sites.putIfAbsent(uri.host, () => OnlineReaderLimits(sites: sites));
  }

  final DateTime Function() _now;
  DateTime? _until;

  DateTime? get until {
    final end = _until;
    return end != null && end.isAfter(_now()) ? end : null;
  }

  String get message {
    final end = until;
    return end == null ? 'favoriteRateLimited'.tr : 'searchPositionPaused'.trParams({'time': DateFormat('yyyy-MM-dd HH:mm:ss').format(end.toLocal())});
  }

  // Use the same fallback as the other site requests only when the server
  // gave an explicit restriction without a usable deadline.
  void _pause(DateTime? deadline) {
    final next = deadline ?? _now().add(const Duration(minutes: 5));
    if (_until == null || next.isAfter(_until!)) {
      _until = next;
    }
  }

  bool observeHeaders(int status, List<String>? retryAfter) {
    if (status != 429 && status != 509 && retryAfter == null) {
      return false;
    }
    final deadline = retryAfterDeadline(retryAfter, _now().toUtc());
    if (deadline == null && status != 429 && status != 509) {
      return false;
    }
    _pause(deadline);
    return true;
  }

  static final _keywords = RegExp(r'banned|opening|exceeded|509\.gif|too many requests', caseSensitive: false);
  static final _refusal = RegExp(
    r'^(?:you are opening pages too fast\b|(?:your|this) ip address (?:has been|is) (?:temporarily )?banned\b|'
    r'you have exceeded your image\b|too many requests\b)',
    caseSensitive: false,
  );

  static String? warning(Object? data) {
    if (data is! String || !_keywords.hasMatch(data)) {
      return null;
    }
    var text = data;
    if (data.contains('<')) {
      final document = parse(data);
      final image = document.querySelector('#img')?.attributes['src'];
      if (image == EHConsts.EH509ImageUrl || image == EHConsts.EX509ImageUrl) {
        return 'You have exceeded your image limit';
      }
      final body = document.body;
      if (body == null || image != null || body.querySelector('#gdt') != null) {
        return null;
      }
      for (final node in body.querySelectorAll('script, style, template, textarea, blockquote, q, code, h1, h2, h3, h4, h5, h6, '
          '#gd2, #gn, #gj, #taglist, #cdiv, #i1, table.itg')) {
        node.remove();
      }
      for (final br in body.querySelectorAll('br')) {
        br.replaceWith(Text(' '));
      }
      text = body.text;
    }
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return _refusal.hasMatch(text) ? text : null;
  }

  bool observeWarning(Object? data, {bool limited = false}) {
    final refusal = warning(data);
    if (refusal == null) {
      return false;
    }
    final deadline = siteBanDeadline(refusal, _now().toUtc());
    if (deadline != null && deadline.isAfter(_now())) {
      _pause(deadline);
    } else if (!limited) {
      _pause(null);
    }
    return true;
  }

  bool observeError(Object error, {bool limited = false}) {
    if (error case DioException(response: final response, error: final cause)) {
      if (response != null) {
        limited = limited || observeHeaders(response.statusCode ?? 0, response.headers[HttpHeaders.retryAfterHeader]);
        limited = observeWarning(response.data, limited: limited) || limited;
      }
      if (cause is EHSiteException || cause is EHParseException) {
        return observeError(cause!, limited: limited);
      }
      return limited;
    }
    if (error is EHSiteException && error.type == EHSiteExceptionType.banned && error is! SiteRequestCooldown) {
      return observeWarning(error.message, limited: limited) || limited;
    }
    if (error is SiteRequestCooldown ||
        error is EHSiteException && error.type == EHSiteExceptionType.exceedLimit ||
        error is EHParseException && error.type == EHParseExceptionType.exceedLimit) {
      if (!limited) {
        _pause(error is SiteRequestCooldown ? error.until : siteBanDeadline(error.toString(), _now().toUtc()));
      }
      return true;
    }
    return limited;
  }
}

enum ReaderCacheMiss { absent, snapshotChanged }

/// Attached only to the reader's metadata GETs. The adapter checks again
/// after a cache miss and after socket open, before it sends any bytes.
class OnlineReaderToken extends CancelToken {
  OnlineReaderToken(this._origin, this.current, this.wanted, {String? address, this.cacheGroup, bool cacheOnly = false})
      : _cacheOnly = cacheOnly,
        _read = address == null ? null : ImagePageRead(address);

  final bool Function(DetailPageInfo)? cacheGroup;

  final OnlineReaderLimits _origin;
  OnlineReaderLimits? _target;
  OnlineReaderLimits get limits => _target ?? _origin;
  OnlineReaderLimits? get redirectedSite => identical(_target, _origin) ? null : _target;
  void redirect(Uri target) => _target = limits.forAddress(target);

  // The group GET owns the response. Its subscribers need the same reason
  // for stopping, without replaying the warning or extending the deadline.
  void inheritRestriction(OnlineReaderToken request) {
    if (request.limited || request.limits.until != null) {
      _target = request.limits;
      limited = true;
    }
  }

  ImagePageRead? _read;
  bool get cleared => _read?.cleared == true;

  void watchAddress(String url) {
    _read?.close();
    _read = ImagePageRead(url);
  }

  void finishRead() {
    _read?.close();
    _read = null;
  }

  final bool Function() current;
  final bool Function() wanted;
  bool limited = false;

  bool _cacheOnly;
  // Only the cache can confirm a miss. A cancelled read, lost owner or
  // permission failure must not be mistaken for permission to fetch.
  ReaderCacheMiss? cacheMiss;
  bool get _active => !isCancelled && !cleared && current() && wanted() && !limited;
  bool get canSend => !_cacheOnly && _active && _origin.until == null && limits.until == null;

  bool observeWarning(Object? data) {
    if (!isCancelled && !cleared && current() && limits.observeWarning(data, limited: limited)) {
      limited = true;
      return true;
    }
    return false;
  }

  bool canRetry(Object error) {
    if (error is! DioException || CancelToken.isCancel(error) || !canSend) {
      return false;
    }
    final status = error.response?.statusCode;
    return status == null || status == HttpStatus.requestTimeout || status >= 500;
  }

  void observeHeaders(int status, List<String>? retryAfter) {
    if (!isCancelled && !cleared && current()) {
      limited = limits.observeHeaders(status, retryAfter) || limited;
    }
  }

  Future<T> run<T>(Future<T> Function() lookup, {required bool allowCache}) async {
    // Keep the original cache keys, lease checks and parsing. A lookup
    // admitted during a pause cannot turn into a GET even if the pause
    // expires while SQLite is reading or validating the entry.
    _cacheOnly = _cacheOnly || _origin.until != null || limits.until != null;
    // A retry starts at the original logical address, even if the transport
    // substitutes an IP. Keep pauses observed while backing off in force.
    if (!_cacheOnly) {
      _target = null;
    }
    if (!_active || (_cacheOnly && !allowCache)) {
      throw cancelError ?? DioException.requestCancelled(requestOptions: requestOptions ?? RequestOptions(), reason: null);
    }
    try {
      return await lookup();
    } catch (error) {
      if (!_cacheOnly && !isCancelled && !cleared && current()) {
        if (!limited || error is! DioException) {
          limited = limits.observeError(error, limited: limited);
        }
      }
      rethrow;
    }
  }
}
