import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../enum/config_enum.dart';
import '../service/jh_service.dart';
import '../service/local_config_service.dart';

final ranklistSetting = RanklistSetting();

typedef RanklistTiming = ({Duration requestInterval, Duration fallbackCooldown});

class RanklistSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  static const RanklistTiming defaults = (requestInterval: Duration(seconds: 5), fallbackCooldown: Duration(minutes: 5));

  static const minMilliseconds = 1;
  // Dart's calendar range from the epoch, exactly representable in milliseconds and in native Duration microseconds.
  static const maxMilliseconds = 8640000000000000;

  static bool get isSupported => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  static final _secondsPattern = RegExp(r'^(\d*)(?:([.,])(\d{1,3})0*)?$');
  static final _singleThousandsGroup = RegExp(r'^[1-9]\d{0,2}[.,]\d{3}$');
  static final _trailingZeros = RegExp(r'0+$');
  final _timing = ValueNotifier<RanklistTiming>(defaults);
  Completer<void>? _pendingSave;

  ValueListenable<RanklistTiming> get timing => _timing;

  /// Decimal seconds, represented exactly to whole milliseconds.
  static Duration? parseSeconds(String input, {String decimalSeparator = '.'}) {
    final text = input.trim();
    final match = _secondsPattern.firstMatch(text);
    if (match == null) {
      return null;
    }
    // Accept either decimal keyboard. A foreign separator in e.g. "1,234"
    // could group thousands. Require an ungrouped, localized value in that case.
    if (match[2] != decimalSeparator && _singleThousandsGroup.hasMatch(text)) {
      return null;
    }
    final seconds = match[1]!;
    final wholeSeconds = seconds.isEmpty ? 0 : int.tryParse(seconds, radix: 10);
    if (wholeSeconds == null || wholeSeconds > maxMilliseconds ~/ Duration.millisecondsPerSecond) {
      return null;
    }
    final fraction = int.parse((match[3] ?? '').padRight(3, '0'));
    return _fromMilliseconds(wholeSeconds * Duration.millisecondsPerSecond + fraction);
  }

  static String formatSeconds(Duration duration, {String decimalSeparator = '.'}) {
    final milliseconds = duration.inMilliseconds;
    final wholeSeconds = milliseconds ~/ Duration.millisecondsPerSecond;
    final fraction = milliseconds % Duration.millisecondsPerSecond;
    return fraction == 0 ? '$wholeSeconds' : '$wholeSeconds$decimalSeparator${fraction.toString().padLeft(3, '0').replaceFirst(_trailingZeros, '')}';
  }

  static Duration? _fromMilliseconds(Object? value) =>
      value is int && value >= minMilliseconds && value <= maxMilliseconds ? Duration(milliseconds: value) : null;

  static bool _isValid(Duration duration) =>
      duration.inMicroseconds % Duration.microsecondsPerMillisecond == 0 && _fromMilliseconds(duration.inMilliseconds) != null;

  /// Commits both durations in a single row before notifying readers of the new timing.
  Future<void> saveTiming(RanklistTiming value) async {
    if (!_isValid(value.requestInterval) || !_isValid(value.fallbackCooldown)) {
      throw ArgumentError.value(value, 'value', 'Both times must be supported whole milliseconds');
    }
    final previous = _pendingSave;
    final done = _pendingSave = Completer<void>();
    try {
      if (previous != null) {
        await previous.future;
      }
      if (value == _timing.value) {
        return;
      }
      await localConfigService.write(configKey: configEnum, value: _encode(value));
      _timing.value = value;
    } finally {
      if (identical(_pendingSave, done)) {
        _pendingSave = null;
      }
      done.complete();
    }
  }

  @override
  ConfigEnum get configEnum => ConfigEnum.ranklistSetting;

  @override
  void applyBeanConfig(String configString) {
    Object? config;
    try {
      config = jsonDecode(configString);
    } on FormatException {
      _timing.value = defaults;
      return;
    }
    _timing.value = config is Map<String, dynamic>
        ? (
            requestInterval: _fromMilliseconds(config['requestIntervalMs']) ?? defaults.requestInterval,
            fallbackCooldown: _fromMilliseconds(config['fallbackCooldownMs']) ?? defaults.fallbackCooldown,
          )
        : defaults;
  }

  @override
  String toConfigString() => _encode(_timing.value);

  static String _encode(RanklistTiming value) => jsonEncode({
        'requestIntervalMs': value.requestInterval.inMilliseconds,
        'fallbackCooldownMs': value.fallbackCooldown.inMilliseconds,
      });

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {}
}
