import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:html/dom.dart' show Text;
import 'package:html/parser.dart' show parse;

import '../exception/eh_site_exception.dart';

class RanklistCooldown extends EHSiteException {
  final DateTime until;

  RanklistCooldown(this.until) : super(type: EHSiteExceptionType.banned, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
}

/// One gate for toplist.php, shared by every period and caller.
class RanklistRequestGate {
  RanklistRequestGate({DateTime Function()? now, Duration Function()? elapsed})
      : _now = now ?? DateTime.now,
        _elapsed = elapsed ?? _makeElapsedClock();

  static const interval = Duration(seconds: 5);
  static const _fallbackCooldown = Duration(minutes: 5);

  final DateTime Function() _now;
  final Duration Function() _elapsed;
  Completer<void>? _active;
  Duration? _lastEnd;
  ({RanklistCooldown error, Duration end})? _cooldown;

  DateTime? get cooldownUntil => _cooldown?.error.until;

  static Duration Function() _makeElapsedClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  Future<Response<T>> request<T>({
    required CancelToken cancelToken,
    required Future<Response<T>> Function() send,
    bool allowAfterCooldown = false,
    void Function(bool waiting, DateTime? until)? onWaitChanged,
    bool Function()? canStart,
  }) async {
    final cooldownAtStart = _cooldown;
    void checkAllowed() {
      if (canStart?.call() == false) {
        cancelToken.cancel();
      }
      if (cancelToken.isCancelled) {
        throw cancelToken.cancelError!;
      }
      final cooldown = _cooldown;
      if (cooldown != null && (!allowAfterCooldown || cooldown != cooldownAtStart || _elapsed() < cooldown.end)) {
        throw cooldown.error;
      }
    }

    checkAllowed();
    while (_active != null) {
      onWaitChanged?.call(true, null);
      await Future.any([_active!.future, cancelToken.whenCancel]);
      checkAllowed();
    }
    final active = _active = Completer<void>();
    try {
      final lastEnd = _lastEnd;
      if (lastEnd != null) {
        for (var delay = lastEnd + interval - _elapsed(); delay > Duration.zero; delay = lastEnd + interval - _elapsed()) {
          onWaitChanged?.call(true, _now().add(delay));
          final ready = Completer<void>();
          final timer = Timer(delay, ready.complete);
          try {
            await Future.any([ready.future, cancelToken.whenCancel]);
          } finally {
            timer.cancel();
          }
          checkAllowed();
        }
      }
      onWaitChanged?.call(false, null);
      checkAllowed();
      _cooldown = null;

      Response<T> response;
      try {
        response = await send();
      } on DioException catch (error) {
        final failedResponse = error.response;
        if (failedResponse != null) {
          _checkResponse(failedResponse);
        }
        rethrow;
      } finally {
        // Pace from completion or transport cancellation. Cancelled queue entries never use a slot.
        _lastEnd = _elapsed();
      }
      _checkResponse(response);
      return response;
    } finally {
      _active = null;
      active.complete();
    }
  }

  void _checkResponse(Response<dynamic> response) {
    final retryAfter = response.headers[HttpHeaders.retryAfterHeader];
    final warning = _siteWarning(response.data);
    final status = response.statusCode ?? 0;
    if (status != 429 && retryAfter == null && warning == null) {
      return;
    }

    final now = _now();
    final deadlines = [
      for (final value in retryAfter ?? const <String>[]) _parseRetryAfter(value.trim(), now),
      if (warning != null) _parseBanExpiry(warning, now),
    ].nonNulls;
    final until = deadlines.fold<DateTime?>(null, (latest, date) => latest == null || date.isAfter(latest) ? date : latest);
    if (until == null && warning == null && status != 429 && status != 503) {
      return;
    }
    final error = RanklistCooldown(until ?? now.add(_fallbackCooldown));
    _cooldown = (error: error, end: _elapsed() + error.until.difference(now));
    throw error;
  }
}

final _warningPattern = RegExp(
  r'you are opening pages too fast\b|(?:your|this) ip address (?:has been|is) temporarily banned\b|'
  r'(?:your|this) ip address (?:has been|is) banned for excessive page\s*loads?\b',
  caseSensitive: false,
);

String? _siteWarning(Object? data) {
  if (data is! String || !_warningKeywords.hasMatch(data)) {
    return null;
  }
  final body = parse(data).body!;
  // Gallery titles and tags can quote the site. Exclude the entire results table.
  for (final table in body.querySelectorAll('table.itg, script, style, template')) {
    table.remove();
  }
  for (final lineBreak in body.querySelectorAll('br')) {
    lineBreak.replaceWith(Text(' '));
  }
  final text = body.text.replaceAll(RegExp(r'\s+'), ' ').trim();
  final warning = _warningPattern.firstMatch(text);
  return warning == null ? null : text.substring(warning.start);
}

final _warningKeywords = RegExp(r'\b(?:banned|opening\s+pages)\b', caseSensitive: false);

DateTime? _parseRetryAfter(String value, DateTime now) {
  if (RegExp(r'^\d+$').hasMatch(value)) {
    final seconds = BigInt.parse(value);
    final lastDate = DateTime.utc(275760, 9, 13);
    final supported = BigInt.from(lastDate.difference(now).inSeconds);
    return seconds > supported ? lastDate : now.add(Duration(seconds: seconds.toInt()));
  }
  return _parseHttpDate(value);
}

DateTime? _parseHttpDate(String value) {
  try {
    return HttpDate.parse(value);
  } on HttpException {
    return null;
  } on FormatException {
    return null;
  }
}

DateTime? _parseBanExpiry(String warning, DateTime now) {
  final lower = warning.toLowerCase();
  final relative = RegExp(r'(?:(?:your |the )?(?:temporary )?ban (?:expires|will expire)|(?:please )?try again) in\s+').firstMatch(lower);
  if (relative != null) {
    var rest = lower.substring(relative.end);
    var seconds = BigInt.zero;
    bool found = false;
    final unit = RegExp(r'^(\d+)\s*(days?|hours?|hrs?|minutes?|mins?|seconds?|secs?)\b');
    for (var match = unit.firstMatch(rest); match != null; match = unit.firstMatch(rest)) {
      found = true;
      final multiplier = switch (match.group(2)![0]) {
        'd' => 86400,
        'h' => 3600,
        'm' => 60,
        _ => 1,
      };
      seconds += BigInt.parse(match.group(1)!) * BigInt.from(multiplier);
      rest = rest.substring(match.end).replaceFirst(RegExp(r'^\s*(?:,\s*)?(?:and\s+)?'), '');
    }
    if (found) {
      return _parseRetryAfter(seconds.toString(), now);
    }
  }

  final absolute = RegExp(r'(?:ban (?:expires|will expire) (?:at|on)|banned until)\s+', caseSensitive: false).firstMatch(warning);
  if (absolute != null) {
    final value = warning.substring(absolute.end).split(RegExp(r'(?<=[A-Za-z0-9])\.(?:\s|$)')).first.trim();
    final date = _parseHttpDate(value);
    if (date != null) {
      return date;
    }
    final iso = value.replaceFirst(RegExp(r'\s+(?:UTC|GMT)$', caseSensitive: false), 'Z');
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})[T ]([01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:[Zz]|[+-](?:[01]\d|2[0-3]):?[0-5]\d)$').firstMatch(iso);
    if (match != null) {
      final month = int.parse(match.group(2)!);
      final day = int.parse(match.group(3)!);
      if (DateTime.utc(int.parse(match.group(1)!), month, day).month == month && day > 0) {
        return DateTime.tryParse(iso);
      }
    }
  }
  return null;
}
