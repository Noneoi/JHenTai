import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../../enum/config_enum.dart';
import '../../setting/preference_setting.dart';
import '../jh_service.dart';
import '../local_config_service.dart';
import 'gallery_download_service.dart';

MacDownloadNotificationService macDownloadNotificationService = MacDownloadNotificationService();

enum MacDownloadNotificationAuthorization { unavailable, notDetermined, denied, authorized, provisional, unknown }

enum MacDownloadNotificationDelivery { disabled, notAuthorized, systemDisabled, scheduled, failed }

class MacDownloadNotificationStatus {
  const MacDownloadNotificationStatus({
    this.authorization = MacDownloadNotificationAuthorization.unavailable,
    this.alertsEnabled = false,
    this.notificationCenterEnabled = false,
    this.requestFailed = false,
  });

  factory MacDownloadNotificationStatus._fromNative(Map<Object?, Object?>? reply) {
    return MacDownloadNotificationStatus(
      authorization: MacDownloadNotificationAuthorization.values.firstWhere(
        (value) => value.name == reply?['authorization'],
        orElse: () => MacDownloadNotificationAuthorization.unavailable,
      ),
      alertsEnabled: reply?['alertsEnabled'] == true,
      notificationCenterEnabled: reply?['notificationCenterEnabled'] == true,
      requestFailed: reply?['requestFailed'] == true,
    );
  }

  final MacDownloadNotificationAuthorization authorization;
  final bool alertsEnabled;
  final bool notificationCenterEnabled;
  final bool requestFailed;

  bool get isAuthorized =>
      authorization == MacDownloadNotificationAuthorization.authorized || authorization == MacDownloadNotificationAuthorization.provisional;

  bool get canDisplay => isAuthorized && (alertsEnabled || notificationCenterEnabled);
}

class MacDownloadNotificationService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  MacDownloadNotificationService({GalleryDownloadService? downloads}) : _downloads = downloads;

  static bool get isSupported => Platform.isMacOS;
  static const channel = MethodChannel('jhentai/gallery_download_notifications');
  static const _preference = ConfigEnum.macDownloadNotificationsEnabled;

  final GalleryDownloadService? _downloads;
  final enabled = false.obs;
  final status = const MacDownloadNotificationStatus().obs;
  final lastDelivery = Rxn<MacDownloadNotificationDelivery>();

  final _openRequests = ValueNotifier<int>(0);
  Listenable get openRequests => _openRequests;
  bool _pendingOpen = false;
  bool _receivedOpenSignal = false;
  Future<bool>? _takingOpenRequest;
  int _openRequestRevision = 0;
  int get openRequestRevision => _openRequestRevision;
  bool get hasBufferedOpenRequest => _pendingOpen;

  StreamSubscription<GalleryDownloadNotificationSummary>? _summaries;
  bool get isListening => _summaries != null;
  AppLifecycleListener? _lifecycle;
  Future<void> _preferenceWrite = Future.value();

  @override
  List<JHLifeCircleBean> get initDependencies => [...super.initDependencies, localConfigService];

  @override
  Future<void> doInitBean() async {
    if (!isSupported) {
      return;
    }
    channel.setMethodCallHandler((call) async {
      if (call.method == 'openDownloads') {
        _receivedOpenSignal = true;
        _openRequests.value++;
      }
    });
    enabled.value = await localConfigService.read(configKey: _preference) == 'true';
    await _syncNativePreference();
    _summaries = (_downloads ?? galleryDownloadService).notificationSummaries.listen((summary) => unawaited(_deliver(summary)));
    unawaited(refreshAuthorization());
  }

  @override
  Future<void> doAfterBeanReady() async {
    if (isSupported) {
      _lifecycle = AppLifecycleListener(onResume: () => unawaited(refreshAuthorization()));
    }
  }

  /// Use on an explicit user toggle. Refreshing the status never asks permission.
  Future<MacDownloadNotificationStatus> setEnabled(bool value) async {
    if (!isSupported) {
      return status.value;
    }
    final write = _preferenceWrite.then((_) async {
      if (enabled.value == value) {
        return;
      }
      await localConfigService.write(configKey: _preference, value: value.toString());
      enabled.value = value;
      await _syncNativePreference();
    });
    _preferenceWrite = write.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    await write;
    return _readStatus(value && enabled.value ? 'requestAuthorization' : 'status');
  }

  Future<MacDownloadNotificationStatus> refreshAuthorization() => _readStatus('status');

  Future<MacDownloadNotificationStatus> _readStatus(String method) async {
    if (!isSupported) {
      return status.value;
    }
    try {
      status.value = MacDownloadNotificationStatus._fromNative(await channel.invokeMapMethod<Object?, Object?>(method));
    } on Exception {
      status.value = const MacDownloadNotificationStatus();
    }
    return status.value;
  }

  Future<void> _syncNativePreference() async {
    try {
      await channel.invokeMethod<void>('setEnabled', enabled.value);
    } on Exception {
      status.value = const MacDownloadNotificationStatus();
    }
  }

  Future<void> _deliver(GalleryDownloadNotificationSummary summary) async {
    if (!enabled.value) {
      return;
    }
    try {
      final reply = await channel.invokeMapMethod<Object?, Object?>('showSummary', {
        'id': summary.id,
        'completed': summary.completed,
        'failed': summary.failed,
        'language': preferenceSetting.locale.value.toLanguageTag(),
      });
      final nativeStatus = reply?['status'];
      if (nativeStatus is Map<Object?, Object?>) {
        status.value = MacDownloadNotificationStatus._fromNative(nativeStatus);
      }
      lastDelivery.value = MacDownloadNotificationDelivery.values.firstWhere(
        (value) => value.name == reply?['delivery'],
        orElse: () => MacDownloadNotificationDelivery.failed,
      );
    } on Exception {
      lastDelivery.value = MacDownloadNotificationDelivery.failed;
    }
  }

  /// The Runner retains the click until Flutter has mounted its navigation.
  /// Keep a pulled request if the lock screen appears during the channel call.
  Future<bool> hasPendingOpenRequest() {
    // A replacement home must share an in-flight take even when it follows an older buffered click.
    final taking = _takingOpenRequest;
    if (taking != null) {
      return taking;
    }
    if (!isSupported || (_pendingOpen && !_receivedOpenSignal)) {
      return Future.value(_pendingOpen);
    }
    return _takingOpenRequest = _takeOpenRequest().whenComplete(() => _takingOpenRequest = null);
  }

  Future<bool> _takeOpenRequest() async {
    _receivedOpenSignal = false;
    try {
      // An empty wake leaves the current click intact. A newly claimed click supersedes it.
      if (await channel.invokeMethod<bool>('takeOpenRequest') == true) {
        _pendingOpen = true;
        _openRequestRevision++;
      }
    } on Exception {
      // Notification routing is independent of normal app navigation.
    }
    return _pendingOpen;
  }

  void consumeOpenRequest() => _pendingOpen = false;

  void cancelOpenRequest() => _pendingOpen = false;

  @visibleForTesting
  Future<void> dispose() async {
    if (!isSupported) {
      return;
    }
    _lifecycle?.dispose();
    channel.setMethodCallHandler(null);
    await _summaries?.cancel();
    _summaries = null;
    _openRequests.dispose();
  }
}
