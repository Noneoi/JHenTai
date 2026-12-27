import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:html/dom.dart' show Text;
import 'package:html/parser.dart' show parse;
import 'package:uuid/uuid.dart';

import '../exception/eh_site_exception.dart';
import '../service/log.dart';
import '../setting/ranklist_setting.dart';
import 'ranklist_cooldown_store.dart';
import 'ranklist_http_adapter.dart';

class SiteRequestCooldown extends EHSiteException {
  final DateTime until;

  SiteRequestCooldown(this.until) : super(type: EHSiteExceptionType.banned, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
}

typedef RanklistCooldown = SiteRequestCooldown;
typedef _Cooldown = ({SiteRequestCooldown error, Duration expiresAt});

/// One gate for toplist.php, shared by every period and caller.
class RanklistRequestGate extends SiteRequestGate {
  RanklistRequestGate({super.timing, super.cooldownStore, super.now, super.elapsed});
}

/// Serializes requests to an endpoint and honors its explicit cooldowns.
class SiteRequestGate {
  SiteRequestGate({
    ValueListenable<RanklistTiming>? timing,
    RanklistCooldownStore? cooldownStore,
    DateTime Function()? now,
    Duration Function()? elapsed,
    RanklistTiming defaultTiming = RanklistSetting.defaults,
    String? Function(Object?) siteWarning = siteRateLimitWarning,
    String endpointName = 'ranklist',
  })  : _timing = timing,
        _defaultTiming = defaultTiming,
        _siteWarning = siteWarning,
        _endpointName = endpointName,
        _cooldownStore = cooldownStore,
        _now = now ?? DateTime.now,
        _elapsed = elapsed ?? _makeElapsedClock();

  // Keep native timer delays in range even for a very large user-entered interval.
  static const _maxTimerDelay = Duration(days: 1);

  final ValueListenable<RanklistTiming>? _timing;
  final RanklistTiming _defaultTiming;
  final String? Function(Object?) _siteWarning;
  final String _endpointName;
  final RanklistCooldownStore? _cooldownStore;
  final DateTime Function() _now;
  final Duration Function() _elapsed;
  Completer<void>? _active;
  Completer<void>? _pendingCooldownWrite;
  Duration? _lastEnd;
  _Cooldown? _independentCooldown;
  _Cooldown? _networkCooldown;
  _Cooldown? _siteCooldown;
  int _limitsSeen = 0;
  // Throttle failed attempts even if the configured request interval is tiny.
  Duration _nextRecheck = Duration.zero;
  // A late or cancelled response may still establish its own header fallback.
  final _provisionalCooldowns = <String, _Cooldown>{};
  _Cooldown? _cooldown;

  DateTime? get cooldownUntil => _cooldown?.error.until;
  DateTime? get activeCooldownUntil => switch (_cooldown) {
        final cooldown? when _elapsed() < cooldown.expiresAt => cooldown.error.until,
        _ => null,
      };

  DateTime? get activeSiteDeadline => switch (_siteCooldown) {
        final limit? when _elapsed() < limit.expiresAt => limit.error.until,
        _ => null,
      };

  bool get canRecheckNetwork =>
      this is RanklistRequestGate && _networkCooldown != null && activeSiteDeadline == null && activeCooldownUntil != null && _elapsed() >= _nextRecheck;

  Future<void> restoreCooldown() async {
    try {
      if (_cooldownStore case final store?) {
        _applySnapshot(await store.snapshot());
      }
    } catch (error, stack) {
      log.error('Could not restore the $_endpointName cooldown', error, stack);
    }
  }

  Future<void> finishCooldownWrites() async {
    while (_pendingCooldownWrite != null) {
      await _pendingCooldownWrite!.future;
    }
  }

  RanklistTiming get _currentTiming => _timing?.value ?? _defaultTiming;

  static Duration Function() _makeElapsedClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  Future<Response<T>> request<T>({
    required CancelToken cancelToken,
    required Future<Response<T>> Function() send,
    bool allowAfterCooldown = false,
    Future<void> Function(Response<T>)? validateNetworkRecheck,
    void Function(bool waiting, DateTime? until)? onWaitChanged,
    bool Function()? canStart,
  }) async {
    final cooldownAtStart = _cooldown;
    final recheck = validateNetworkRecheck != null;
    final limitsAtStart = _limitsSeen;
    if (recheck && (_active != null || !canRecheckNetwork)) {
      throw cooldownAtStart?.error ?? StateError('No network cooldown to recheck');
    }
    void checkAllowed() {
      if (!cancelToken.isCancelled && canStart?.call() == false) {
        cancelToken.cancel();
      }
      if (cancelToken.isCancelled) {
        throw cancelToken.cancelError!;
      }
      final cooldown = _cooldown;
      if (cooldown == null) {
        return;
      }
      final blocked = recheck ? _limitsSeen != limitsAtStart || activeSiteDeadline != null : !allowAfterCooldown || _elapsed() < cooldown.expiresAt;
      if (cooldown != cooldownAtStart || blocked) {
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
    final store = _cooldownStore;
    DateTime? acknowledged;
    try {
      if (!recheck && cooldownAtStart != null && store != null) {
        await restoreCooldown();
        checkAllowed();
      }
      CooldownSnapshot? before;
      final lastEnd = _lastEnd;
      while (true) {
        final interval = _currentTiming.requestInterval;
        final delay = lastEnd == null ? Duration.zero : _remaining(lastEnd, interval);
        if (delay > Duration.zero) {
          await _waitForPacing(lastEnd!, interval, delay, cancelToken, checkAllowed, onWaitChanged);
        } else {
          onWaitChanged?.call(false, null);
          checkAllowed();
          // Keep the old gate closed through parsing. Re-read other processes'
          // deadlines after pacing, then check for timing edits during the read.
          if (recheck && store != null) {
            before = await store.snapshot();
            _applySnapshot(before);
            checkAllowed();
          }
          if (lastEnd == null || _remaining(lastEnd, _currentTiming.requestInterval) <= Duration.zero) {
            break;
          }
        }
      }
      if (!recheck && cooldownAtStart != null) {
        acknowledged = cooldownUntil;
        _clearCooldown();
      }

      Response<T> response;
      try {
        try {
          response = await send();
        } finally {
          // Pace from transport completion or cancellation, before inspecting the response.
          _lastEnd = _elapsed();
          if (recheck) {
            _nextRecheck = _lastEnd! + const Duration(seconds: 30);
          }
        }
      } on DioException catch (error) {
        final failedResponse = error.response;
        if (failedResponse != null && !cancelToken.isCancelled) {
          if (_observeCompletedResponse(failedResponse) case final write?) {
            await write;
          }
        }
        if (_cooldown case final cooldown? when !cancelToken.isCancelled && (!recheck || _limitsSeen != limitsAtStart)) {
          throw cooldown.error;
        }
        rethrow;
      }
      if (cancelToken.isCancelled) {
        throw cancelToken.cancelError!;
      }
      if (_observeCompletedResponse(response) case final write?) {
        await write;
      }
      if (validateNetworkRecheck != null) {
        checkAllowed();
        if (response.statusCode != HttpStatus.ok) {
          throw cooldownAtStart!.error;
        }
        await validateNetworkRecheck(response);
        checkAllowed();
        if (before != null) {
          try {
            await store!.acknowledgeRecheck(before, checkAllowed);
          } catch (_) {
            await restoreCooldown();
            rethrow;
          }
          checkAllowed();
        }
        _clearCooldown();
      }
      if (_cooldown case final cooldown?) {
        throw cooldown.error;
      }
      return response;
    } finally {
      final resumedDeadline = acknowledged;
      if (store != null && resumedDeadline != null && _cooldown == null) {
        await _persistCooldown(() => store.acknowledge(resumedDeadline));
      }
      if (_pendingCooldownWrite != null) {
        await finishCooldownWrites();
      }
      _active = null;
      active.complete();
    }
  }

  Duration _remaining(Duration lastEnd, Duration interval) => interval - (_elapsed() - lastEnd);

  Future<void> _waitForPacing(
    Duration lastEnd,
    Duration interval,
    Duration delay,
    CancelToken token,
    void Function() checkAllowed,
    void Function(bool, DateTime?)? onWaitChanged,
  ) async {
    Completer<void>? pending;
    void wake() {
      final current = pending;
      if (current != null && !current.isCompleted) {
        current.complete();
      }
    }

    void timingChanged() {
      if (_currentTiming.requestInterval != interval) {
        wake();
      }
    }

    unawaited(token.whenCancel.then((_) => wake()));
    _timing?.addListener(timingChanged);
    try {
      while (delay > Duration.zero) {
        final ready = pending = Completer<void>();
        final timeout =
            delay > _maxTimerDelay ? _maxTimerDelay : Duration(milliseconds: 1 + (delay.inMicroseconds - 1) ~/ Duration.microsecondsPerMillisecond);
        final timer = Timer(timeout, wake);
        try {
          onWaitChanged?.call(true, _deadlineAfter(_now(), delay));
          await ready.future;
        } finally {
          pending = null;
          timer.cancel();
        }
        checkAllowed();
        interval = _currentTiming.requestInterval;
        delay = _remaining(lastEnd, interval);
      }
    } finally {
      _timing?.removeListener(timingChanged);
    }
  }

  /// Runs at header delivery even when Dio's caller has just cancelled.
  RanklistHeaderObservation? observeResponseHeaders(int status, List<String>? retryAfter) {
    if (status != 429 && retryAfter == null) {
      return null;
    }
    final now = _now().toUtc();
    final until = retryAfterDeadline(retryAfter, now);
    if (until != null) {
      return (provisionalId: null, pendingWrite: _recordLimit(now, until));
    }
    if (status == 429 || status == 503) {
      final id = const Uuid().v4();
      return (provisionalId: id, pendingWrite: _recordLimit(now, null, provisionalId: id));
    }
    return null;
  }

  Future<void>? _observeCompletedResponse(Response<dynamic> response) {
    final sawHeaders = response.extra.containsKey(RanklistHttpAdapter.headerObservationKey);
    final headerObservation = response.extra[RanklistHttpAdapter.headerObservationKey] as RanklistHeaderObservation?;
    final retryAfter = sawHeaders ? null : response.headers[HttpHeaders.retryAfterHeader];
    final warning = _siteWarning(response.data);
    final status = response.statusCode ?? 0;
    if (warning == null && (sawHeaders || (status != 429 && retryAfter == null))) {
      return null;
    }

    final now = _now().toUtc();
    final ban = warning == null ? null : _parseBanExpiry(warning, now);
    final header = retryAfterDeadline(retryAfter, now);
    final until = ban != null && ban.isAfter(now) && (header == null || ban.isAfter(header)) ? ban : header;
    final network = this is RanklistRequestGate &&
        status != 429 &&
        headerObservation == null &&
        response.headers[HttpHeaders.retryAfterHeader] == null &&
        warning != null &&
        _ipWarning.hasMatch(warning);
    if (until != null) {
      return _recordLimit(now, until, network: network, replaceProvisionalId: headerObservation?.provisionalId);
    }
    if (headerObservation == null && (warning != null || status == 429 || status == 503)) {
      return _recordLimit(now, null, network: network);
    }
    return null;
  }

  Future<void>? _recordLimit(DateTime now, DateTime? until, {bool network = false, String? provisionalId, String? replaceProvisionalId}) {
    _limitsSeen++;
    final duration = until?.difference(now) ?? _currentTiming.fallbackCooldown;
    final deadline = until ?? _deadlineAfter(now, duration);
    final cooldown = (error: SiteRequestCooldown(deadline), expiresAt: _elapsed() + duration);
    final previous = network ? _networkCooldown : _independentCooldown;
    if (network) {
      _networkCooldown = _laterCooldown(previous, cooldown);
    } else if (provisionalId != null) {
      _provisionalCooldowns[provisionalId] = cooldown;
    } else {
      _independentCooldown = _laterCooldown(previous, cooldown);
      if (replaceProvisionalId != null) {
        _provisionalCooldowns.remove(replaceProvisionalId);
      }
    }
    _updateCooldown();

    final store = _cooldownStore;
    if (store == null) {
      return null;
    }
    if (replaceProvisionalId != null) {
      return _persistCooldown(() async => _applySnapshot(await store.resolveProvisionalSnapshot(replaceProvisionalId, deadline)));
    }
    if (network || provisionalId != null || previous == null || deadline.isAfter(previous.error.until)) {
      return _persistCooldown(() => store.extend(deadline, provisionalId: provisionalId, siteLimit: !network));
    }
    return null;
  }

  void _applySnapshot(CooldownSnapshot saved) {
    _networkCooldown = _restore(_networkCooldown, saved.network);
    _independentCooldown = _restore(_independentCooldown, saved.site);
    _updateCooldown();
  }

  _Cooldown? _restore(_Cooldown? previous, DateTime? until) {
    if (until == null || (previous != null && !until.isAfter(previous.error.until))) {
      return previous;
    }
    final remaining = until.difference(_now());
    // An expired record still requires a user action to resume.
    final expiresAt = _elapsed() + (remaining > Duration.zero ? remaining : Duration.zero);
    return _laterCooldown(previous, (error: SiteRequestCooldown(until), expiresAt: expiresAt));
  }

  void _clearCooldown() {
    _independentCooldown = null;
    _networkCooldown = null;
    _provisionalCooldowns.clear();
    _updateCooldown();
  }

  void _updateCooldown() {
    var cooldown = _independentCooldown;
    for (final provisional in _provisionalCooldowns.values) {
      cooldown = _laterCooldown(cooldown, provisional);
    }
    _siteCooldown = cooldown;
    _cooldown = _networkCooldown == null ? cooldown : _laterCooldown(cooldown, _networkCooldown!);
  }

  Future<void> _persistCooldown(Future<void> Function() write) async {
    final previous = _pendingCooldownWrite;
    final done = _pendingCooldownWrite = Completer<void>();
    try {
      if (previous != null) {
        await previous.future;
      }
      await write();
    } catch (error, stack) {
      log.error('Could not persist the $_endpointName cooldown', error, stack);
    } finally {
      if (identical(_pendingCooldownWrite, done)) {
        _pendingCooldownWrite = null;
      }
      done.complete();
    }
  }
}

_Cooldown _laterCooldown(_Cooldown? previous, _Cooldown next) => previous == null
    ? next
    : (
        error: next.error.until.isAfter(previous.error.until) ? next.error : previous.error,
        expiresAt: next.expiresAt > previous.expiresAt ? next.expiresAt : previous.expiresAt,
      );

DateTime? retryAfterDeadline(List<String>? retryAfter, DateTime now) {
  DateTime? latest;
  for (final value in retryAfter ?? const <String>[]) {
    final date = _parseRetryAfter(value.trim(), now);
    if (date != null && !date.isBefore(now) && (latest == null || date.isAfter(latest))) {
      latest = date;
    }
  }
  return latest;
}

final _latestDate = DateTime.fromMillisecondsSinceEpoch(RanklistSetting.maxMilliseconds, isUtc: true);

DateTime _deadlineAfter(DateTime now, Duration delay) =>
    now.microsecondsSinceEpoch > _latestDate.microsecondsSinceEpoch - delay.inMicroseconds ? _latestDate : now.add(delay);

final _ipWarning = RegExp(r'^(your|this) ip address ', caseSensitive: false);
final _warningPattern = RegExp(
  r'you are opening pages too fast\b|(?:your|this) ip address (?:has been|is) temporarily banned\b|'
  r'(?:your|this) ip address (?:has been|is) banned for excessive page\s*loads?\b',
  caseSensitive: false,
);

String? siteRateLimitWarning(Object? data, {String? extraExcludedElements}) {
  if (data is! String || !_warningKeywords.hasMatch(data)) {
    return null;
  }
  final body = parse(data).body!;
  // Gallery titles and tags can quote the site. Exclude the entire results table.
  for (final table in body.querySelectorAll('table.itg, script, style, template${extraExcludedElements == null ? '' : ', $extraExcludedElements'}')) {
    table.remove();
  }
  for (final lineBreak in body.querySelectorAll('br')) {
    lineBreak.replaceWith(Text(' '));
  }
  final text = body.text.replaceAll(RegExp(r'\s+'), ' ').trim();
  final warning = _warningPattern.firstMatch(text);
  return warning == null ? null : text.substring(warning.start);
}

final _warningKeywords = RegExp(r'\b(?:banned|opening(?:\s|</?[\w-]+[^>]*>)+pages)\b', caseSensitive: false);

DateTime? _parseRetryAfter(String value, DateTime now) {
  if (RegExp(r'^\d+$').hasMatch(value)) {
    final seconds = BigInt.parse(value);
    final supported = BigInt.from(_latestDate.difference(now).inSeconds);
    return seconds > supported ? _latestDate : now.add(Duration(seconds: seconds.toInt()));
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
    final match =
        RegExp(r'^(\d{4})-(\d{2})-(\d{2})[T ]([01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:[Zz]|[+-](?:[01]\d|2[0-3]):?[0-5]\d)$').firstMatch(iso);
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
