import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:path/path.dart';

import '../database/database.dart';
import '../service/jh_service.dart';
import '../service/local_config_service.dart';
import '../utils/toast_util.dart';
import 'setting_values.dart';

DownloadSetting downloadSetting = DownloadSetting();

enum GalleryDownloadGroupMode { automatic, fixed, lastUsed }

/// A confirmed group may name a new group or refer to a group that must still exist.
class GalleryDownloadGroupChoice {
  final String name;
  final bool requiresExistingGroup;

  const GalleryDownloadGroupChoice(this.name, {this.requiresExistingGroup = false});
}

/// Group options captured when opening a regular download creation dialog.
class GalleryDownloadGroupChoices {
  final List<String> groups;
  final GalleryDownloadGroupChoice _initial;

  GalleryDownloadGroupChoices._(this.groups, this._initial);

  String get initialGroup => _initial.name;

  GalleryDownloadGroupChoice confirm(String name) =>
      name == _initial.name ? _initial : GalleryDownloadGroupChoice(name, requiresExistingGroup: groups.contains(name));
}

class DownloadSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  static const MethodChannel _macSingleImageSaveDirectory = MethodChannel('jhentai/single_image_save_directory');

  late String defaultDownloadPath;
  late RxString downloadPath;
  RxBool downloadOriginalImageByDefault = false.obs;
  RxnString defaultGalleryGroup = RxnString();
  final _useLastGalleryDownloadGroup = false.obs;
  final _lastGalleryDownloadGroup = RxnString();
  RxnString defaultArchiveGroup = RxnString();
  RxBool prioritizeRecentGalleryGroups = true.obs;
  List<String> recentGalleryGroups = [];
  late String defaultExtraGalleryScanPath;
  late RxList<String> extraGalleryScanPath;
  late RxString singleImageSavePath;
  late RxString tempDownloadPath;
  RxInt downloadTaskConcurrency = 6.obs;

  /// Null uses the existing image executor without a separate gallery limit.
  final RxnInt activeGalleryLimit = RxnInt();

  RxInt maximum = 2.obs;
  Rx<Duration> period = const Duration(seconds: 1).obs;
  RxBool downloadAllGalleriesOfSamePriority = false.obs;
  RxBool useJH2UpdateGallery = false.obs;
  static const maxArchiveIsolates = 10;
  RxInt archiveDownloadIsolateCount = 1.obs;
  RxBool manageArchiveDownloadConcurrency = true.obs;
  RxBool deleteArchiveFileAfterDownload = true.obs;
  RxBool restoreTasksAutomatically = false.obs;

  @override
  ConfigEnum get configEnum => ConfigEnum.downloadSetting;

  @override
  void applyBeanConfig(String configString) {
    final Map<String, dynamic>? map = decodeSettings(configString);
    if (map == null) {
      return;
    }

    if (!GetPlatform.isIOS) {
      downloadPath.value = map['downloadPath'] ?? downloadPath.value;
      // On macOS the app-local bookmark is the source of the writable path.
      if (!Platform.isMacOS) {
        singleImageSavePath.value = map['singleImageSavePath'] ?? singleImageSavePath.value;
      }
    }
    if (map['extraGalleryScanPath'] != null) {
      extraGalleryScanPath.addAll(map['extraGalleryScanPath'].cast<String>());
      extraGalleryScanPath.value = extraGalleryScanPath.toSet().toList();
    }
    downloadOriginalImageByDefault.restore(map['downloadOriginalImageByDefault']);
    defaultGalleryGroup.restore(map['defaultGalleryGroup']);
    _useLastGalleryDownloadGroup.value = map['useLastGalleryDownloadGroup'] == true;
    defaultArchiveGroup.restore(map['defaultArchiveGroup']);
    prioritizeRecentGalleryGroups.restore(map['prioritizeRecentGalleryGroups']);
    final groups = map['recentGalleryGroups'];
    if (groups is List) {
      recentGalleryGroups = groups.whereType<String>().toList();
    }
    downloadTaskConcurrency.restore(_positive(map['downloadTaskConcurrency']));
    activeGalleryLimit.value = _positive(map['activeGalleryLimit']);
    maximum.restore(_positive(map['maximum']));
    period.restore(_period(map['period']));
    final samePriority = map['downloadAllGalleriesOfSamePriority'];
    downloadAllGalleriesOfSamePriority.restore(samePriority is bool ? samePriority : map['downloadAllGallerysOfSamePriority']);
    useJH2UpdateGallery.restore(map['useJH2UpdateGallery']);
    archiveDownloadIsolateCount.restore(boundedSetting(map['archiveDownloadIsolateCount'], 1, maxArchiveIsolates));
    manageArchiveDownloadConcurrency.restore(map['manageArchiveDownloadConcurrency']);
    deleteArchiveFileAfterDownload.restore(map['deleteArchiveFileAfterDownload']);
    restoreTasksAutomatically.restore(map['restoreTasksAutomatically']);
  }

  static int? _positive(Object? value) => value is int && value > 0 ? value : null;

  // EHExecutor subtracts the period from DateTime.now(). Validate before
  // Duration multiplies a stored millisecond count by 1000.
  static Duration? _period(Object? millis) => millis is int && millis > 0 && millis <= const Duration(days: 100000000).inMilliseconds
      ? Duration(milliseconds: millis)
      : null;

  @override
  String toConfigString() {
    return jsonEncode({
      'downloadPath': downloadPath.value,
      'extraGalleryScanPath': extraGalleryScanPath,
      if (!Platform.isMacOS) 'singleImageSavePath': singleImageSavePath.value,
      'downloadOriginalImageByDefault': downloadOriginalImageByDefault.value,
      'defaultGalleryGroup': defaultGalleryGroup.value,
      'useLastGalleryDownloadGroup': _useLastGalleryDownloadGroup.value,
      'defaultArchiveGroup': defaultArchiveGroup.value,
      'prioritizeRecentGalleryGroups': prioritizeRecentGalleryGroups.value,
      'recentGalleryGroups': recentGalleryGroups,
      'downloadTaskConcurrency': downloadTaskConcurrency.value,
      'activeGalleryLimit': activeGalleryLimit.value,
      'maximum': maximum.value,
      'period': period.value.inMilliseconds,
      'downloadAllGalleriesOfSamePriority': downloadAllGalleriesOfSamePriority.value,
      'useJH2UpdateGallery': useJH2UpdateGallery.value,
      'archiveDownloadIsolateCount': archiveDownloadIsolateCount.value,
      'manageArchiveDownloadConcurrency': manageArchiveDownloadConcurrency.value,
      'deleteArchiveFileAfterDownload': deleteArchiveFileAfterDownload.value,
      'restoreTasksAutomatically': restoreTasksAutomatically.value,
    });
  }

  @override
  Future<void> doInitBean() async {
    defaultDownloadPath = join(pathService.getVisibleDir().path, 'download');
    downloadPath = defaultDownloadPath.obs;
    defaultExtraGalleryScanPath = join(pathService.getVisibleDir().path, 'local_gallery');
    extraGalleryScanPath = <String>[defaultExtraGalleryScanPath].obs;
    singleImageSavePath = join(pathService.getVisibleDir().path, 'save').obs;
    tempDownloadPath = join(pathService.tempDir.path, EHConsts.appName).obs;

    await _ensureDownloadDirExists();
    await _clearTempDownloadPath();
    if (Platform.isMacOS) {
      try {
        String? restoredPath = await _macSingleImageSaveDirectory.invokeMethod<String>('restore');
        if (restoredPath != null) {
          singleImageSavePath.value = restoredPath;
        }
      } on Exception catch (e) {
        log.warning('Restore single image save directory failed', e);
      }
    }
    final stored = await localConfigService.read(configKey: ConfigEnum.lastGalleryDownloadGroup);
    if (stored != null) {
      try {
        final group = jsonDecode(stored);
        _lastGalleryDownloadGroup.value = group is String && group.trim().isNotEmpty ? group : null;
      } on FormatException {
        _lastGalleryDownloadGroup.value = null;
      }
    }
  }

  @override
  void doAfterBeanReady() {}

  Completer<void>? _savingPath;

  @override
  Future<int> saveBeanConfig() async {
    // A setting edited while the path transaction is open must serialize
    // whichever root actually committed, even if the transaction failed.
    if (_savingPath != null) {
      await _savingPath!.future;
    }
    return super.saveBeanConfig();
  }

  /// The optional preparation and final verification run in the same SQLite
  /// transaction as the path. Never publish a candidate to download workers.
  Future<void> saveDownloadPath(String next, {Future<void> Function()? prepare, Future<void> Function()? validate}) async {
    if (_savingPath != null) {
      throw StateError('A download directory change is already in progress');
    }
    final previous = downloadPath.value;
    final store = localConfigService;
    final db = appDb;
    final pending = _savingPath = Completer<void>();
    try {
      final snapshot = await store.readSnapshot(configKey: configEnum);
      final config = jsonDecode(snapshot?.value ?? toConfigString()) as Map<String, dynamic>;
      final stored = config['downloadPath'];
      if (stored != null && (stored is! String || !equals(stored, previous))) {
        throw StateError('The stored download directory changed');
      }
      final updated = jsonEncode(config..['downloadPath'] = next);
      await db.transaction(() async {
        // Pending archive retries must validate against the old root before it changes.
        await prepare?.call();
        if (await store.replaceSnapshot(configEnum, snapshot, updated) == null) {
          throw StateError('Download settings changed');
        }
        if (await store.read(configKey: configEnum) != updated) {
          throw StateError('Download directory change did not persist');
        }
        await validate?.call();
        if (downloadPath.value != previous || !identical(store, localConfigService) || !identical(db, appDb)) {
          throw StateError('Download settings changed during commit');
        }
      });
      // Archive workers and cover lookups subscribe to this value.
      downloadPath.value = next;
    } finally {
      _savingPath = null;
      pending.complete();
    }
  }

  Future<void> addExtraGalleryScanPath(String newPath) async {
    log.debug('addExtraGalleryScanPath:$newPath');
    extraGalleryScanPath.add(newPath);
    await saveBeanConfig();
  }

  Future<void> removeExtraGalleryScanPath(String path) async {
    log.debug('removeExtraGalleryScanPath:$path');
    extraGalleryScanPath.remove(path);
    await saveBeanConfig();
  }

  Future<void> saveSingleImageSavePath(String singleImageSavePath) async {
    log.debug('saveSingleImageSavePath:$singleImageSavePath');
    this.singleImageSavePath.value = singleImageSavePath;
    await saveBeanConfig();
  }

  Future<void> chooseMacSingleImageSaveDirectory() async {
    String? selectedPath = await _macSingleImageSaveDirectory.invokeMethod<String>('choose');
    if (selectedPath != null) {
      singleImageSavePath.value = selectedPath;
    }
  }

  Future<void> saveDownloadOriginalImageByDefault(bool value) =>
      downloadOriginalImageByDefault.saveFor(this, value, message: 'saveDownloadOriginalImageByDefault:$value');

  Future<void> saveDefaultGalleryGroup(String? group) async {
    log.debug('saveDefaultGalleryGroup:$group');
    await saveGalleryDownloadGroupMode(group == null ? GalleryDownloadGroupMode.automatic : GalleryDownloadGroupMode.fixed, fixedGroup: group);
  }

  GalleryDownloadGroupMode get galleryDownloadGroupMode => _useLastGalleryDownloadGroup.isTrue
      ? GalleryDownloadGroupMode.lastUsed
      : defaultGalleryGroup.value == null
          ? GalleryDownloadGroupMode.automatic
          : GalleryDownloadGroupMode.fixed;

  String? get lastGalleryDownloadGroup => _lastGalleryDownloadGroup.value;

  Future<void> saveGalleryDownloadGroupMode(GalleryDownloadGroupMode mode, {String? fixedGroup}) async {
    if (mode == GalleryDownloadGroupMode.fixed && (fixedGroup == null || fixedGroup.trim().isEmpty)) {
      throw ArgumentError('A fixed gallery group requires a name');
    }
    if (mode != GalleryDownloadGroupMode.lastUsed) {
      defaultGalleryGroup.value = mode == GalleryDownloadGroupMode.fixed ? fixedGroup : null;
    }
    _useLastGalleryDownloadGroup.value = mode == GalleryDownloadGroupMode.lastUsed;
    await saveBeanConfig();
  }

  GalleryDownloadGroupChoice defaultGalleryDownloadGroup(Iterable<String> groups) {
    switch (galleryDownloadGroupMode) {
      case GalleryDownloadGroupMode.fixed:
        return GalleryDownloadGroupChoice(defaultGalleryGroup.value!);
      case GalleryDownloadGroupMode.lastUsed:
        final group = lastGalleryDownloadGroup;
        if (group != null && groups.contains(group)) {
          return GalleryDownloadGroupChoice(group, requiresExistingGroup: true);
        }
      case GalleryDownloadGroupMode.automatic:
        break;
    }
    return GalleryDownloadGroupChoice('default'.tr);
  }

  GalleryDownloadGroupChoices captureGalleryDownloadGroups(Iterable<String> groups) {
    final snapshot = List<String>.unmodifiable(groups);
    return GalleryDownloadGroupChoices._(snapshot, defaultGalleryDownloadGroup(snapshot));
  }

  /// Called after a confirmed ordinary download has committed its actual group.
  Future<void> rememberGalleryDownloadGroup(String group) async {
    if (group.trim().isEmpty) {
      return;
    }
    final write = localConfigService.write(configKey: ConfigEnum.lastGalleryDownloadGroup, value: jsonEncode(group)).then<void>((_) {
      _lastGalleryDownloadGroup.value = group;
    });
    await Future.wait([write, saveRecentGalleryGroup(group)]);
  }

  Future<void> saveDefaultArchiveGroup(String? group) => defaultArchiveGroup.saveFor(this, group, message: 'saveDefaultArchiveGroup:$group');

  Future<void> savePrioritizeRecentGalleryGroups(bool value) =>
      prioritizeRecentGalleryGroups.saveFor(this, value, message: 'savePrioritizeRecentGalleryGroups:$value');

  List<String> get preferredGalleryGroups => prioritizeRecentGalleryGroups.isTrue ? recentGalleryGroups : const [];

  Future<void> saveRecentGalleryGroup(String group) async {
    log.debug('saveRecentGalleryGroup:$group');
    if (prioritizeRecentGalleryGroups.isFalse || recentGalleryGroups.firstOrNull == group) {
      return;
    }
    recentGalleryGroups.removeWhere((candidate) => candidate == group);
    recentGalleryGroups.insert(0, group);
    await saveBeanConfig();
  }

  Future<void> saveDownloadTaskConcurrency(int value) async {
    if (value > 0) {
      await downloadTaskConcurrency.saveFor(this, value, message: 'saveDownloadTaskConcurrency:$value');
    }
  }

  Future<void> saveActiveGalleryLimit(int? limit) => activeGalleryLimit.saveFor(this, _positive(limit));

  Future<void> saveMaximum(int value) async {
    if (value > 0) {
      await maximum.saveFor(this, value, message: 'saveMaximum:$value');
    }
  }

  Future<void> savePeriod(Duration value) async {
    final interval = _period(value.inMilliseconds);
    if (interval != null) {
      await period.saveFor(this, interval, message: 'savePeriod:$value');
    }
  }

  Future<void> saveDownloadAllGalleriesOfSamePriority(bool value) =>
      downloadAllGalleriesOfSamePriority.saveFor(this, value, message: 'saveDownloadAllGalleriesOfSamePriority:$value');

  Future<void> saveUseJH2UpdateGallery(bool value) => useJH2UpdateGallery.saveFor(this, value, message: 'saveUseJH2UpdateGallery:$value');

  Future<void> saveArchiveDownloadIsolateCount(int count) =>
      archiveDownloadIsolateCount.saveFor(this, count.clamp(1, maxArchiveIsolates), message: 'saveArchiveDownloadIsolateCount:$count');

  Future<void> saveManageArchiveDownloadConcurrency(bool value) =>
      manageArchiveDownloadConcurrency.saveFor(this, value, message: 'saveManageArchiveDownloadConcurrency:$value');

  Future<void> saveDeleteArchiveFileAfterDownload(bool value) =>
      deleteArchiveFileAfterDownload.saveFor(this, value, message: 'saveDeleteArchiveFileAfterDownload:$value');

  Future<void> saveRestoreTasksAutomatically(bool value) =>
      restoreTasksAutomatically.saveFor(this, value, message: 'saveRestoreTasksAutomatically:$value');

  Future<void> _ensureDownloadDirExists() async {
    try {
      await Directory(downloadPath.value).create(recursive: true);
      await Directory(defaultExtraGalleryScanPath).create(recursive: true);
      await Directory(singleImageSavePath.value).create(recursive: true);
    } on Exception catch (e) {
      toast('brokenDownloadPathHint'.tr);
      log.error(e);
      log.uploadError(
        e,
        extraInfos: {
          'defaultDownloadPath': this.defaultDownloadPath,
          'downloadPath': this.downloadPath.value,
          'exists': pathService.getVisibleDir().existsSync(),
        },
      );
    }
  }

  Future<void> _clearTempDownloadPath() async {
    try {
      Directory directory = Directory(tempDownloadPath.value);
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
      await Directory(tempDownloadPath.value).create();
    } on Exception catch (e) {
      log.error(e);
    }
  }
}
