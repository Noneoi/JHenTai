import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:path/path.dart';

import '../service/jh_service.dart';
import '../service/local_config_service.dart';
import '../utils/toast_util.dart';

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
  RxInt archiveDownloadIsolateCount = 1.obs;
  RxBool manageArchiveDownloadConcurrency = true.obs;
  RxBool deleteArchiveFileAfterDownload = true.obs;
  RxBool restoreTasksAutomatically = false.obs;

  @override
  ConfigEnum get configEnum => ConfigEnum.downloadSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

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
    downloadOriginalImageByDefault.value = map['downloadOriginalImageByDefault'] ?? downloadOriginalImageByDefault.value;
    defaultGalleryGroup.value = map['defaultGalleryGroup'];
    _useLastGalleryDownloadGroup.value = map['useLastGalleryDownloadGroup'] == true;
    defaultArchiveGroup.value = map['defaultArchiveGroup'];
    prioritizeRecentGalleryGroups.value = map['prioritizeRecentGalleryGroups'] ?? prioritizeRecentGalleryGroups.value;
    if (map['recentGalleryGroups'] != null) {
      recentGalleryGroups = map['recentGalleryGroups'].cast<String>();
    }
    downloadTaskConcurrency.value = map['downloadTaskConcurrency'] ?? downloadTaskConcurrency.value;
    activeGalleryLimit.value = _validActiveGalleryLimit(map['activeGalleryLimit']);
    maximum.value = map['maximum'] ?? maximum.value;
    period.value = Duration(milliseconds: map['period'] ?? period.value.inMilliseconds);
    downloadAllGalleriesOfSamePriority.value =
        map['downloadAllGalleriesOfSamePriority'] ?? map['downloadAllGallerysOfSamePriority'] ?? downloadAllGalleriesOfSamePriority.value;
    useJH2UpdateGallery.value = map['useJH2UpdateGallery'] ?? useJH2UpdateGallery.value;
    archiveDownloadIsolateCount.value = map['archiveDownloadIsolateCount'] ?? archiveDownloadIsolateCount.value;
    if (archiveDownloadIsolateCount.value > 10) {
      archiveDownloadIsolateCount.value = 10;
    }
    manageArchiveDownloadConcurrency.value = map['manageArchiveDownloadConcurrency'] ?? manageArchiveDownloadConcurrency.value;
    deleteArchiveFileAfterDownload.value = map['deleteArchiveFileAfterDownload'] ?? deleteArchiveFileAfterDownload.value;
    restoreTasksAutomatically.value = map['restoreTasksAutomatically'] ?? restoreTasksAutomatically.value;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'downloadPath': downloadPath.value,
      'extraGalleryScanPath': extraGalleryScanPath.value,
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

  Future<void> saveDownloadPath(String downloadPath) async {
    log.debug('saveDownloadPath:$downloadPath');
    this.downloadPath.value = downloadPath;
    await saveBeanConfig();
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

  Future<void> saveDownloadOriginalImageByDefault(bool value) async {
    log.debug('saveDownloadOriginalImageByDefault:$value');
    this.downloadOriginalImageByDefault.value = value;
    await saveBeanConfig();
  }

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

  Future<void> saveDefaultArchiveGroup(String? group) async {
    log.debug('saveDefaultArchiveGroup:$group');
    this.defaultArchiveGroup.value = group;
    await saveBeanConfig();
  }

  Future<void> savePrioritizeRecentGalleryGroups(bool value) async {
    log.debug('savePrioritizeRecentGalleryGroups:$value');
    prioritizeRecentGalleryGroups.value = value;
    await saveBeanConfig();
  }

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

  Future<void> saveDownloadTaskConcurrency(int downloadTaskConcurrency) async {
    log.debug('saveDownloadTaskConcurrency:$downloadTaskConcurrency');
    this.downloadTaskConcurrency.value = downloadTaskConcurrency;
    await saveBeanConfig();
  }

  Future<void> saveActiveGalleryLimit(int? limit) async {
    activeGalleryLimit.value = _validActiveGalleryLimit(limit);
    await saveBeanConfig();
  }

  static int? _validActiveGalleryLimit(Object? value) => value is int && value > 0 ? value : null;

  Future<void> saveMaximum(int maximum) async {
    log.debug('saveMaximum:$maximum');
    this.maximum.value = maximum;
    await saveBeanConfig();
  }

  Future<void> savePeriod(Duration period) async {
    log.debug('savePeriod:$period');
    this.period.value = period;
    await saveBeanConfig();
  }

  Future<void> saveDownloadAllGalleriesOfSamePriority(bool value) async {
    log.debug('saveDownloadAllGalleriesOfSamePriority:$value');
    downloadAllGalleriesOfSamePriority.value = value;
    await saveBeanConfig();
  }
  
  Future<void> saveUseJH2UpdateGallery(bool value) async {
    log.debug('saveUseJH2UpdateGallery:$value');
    useJH2UpdateGallery.value = value;
    await saveBeanConfig();
  }

  Future<void> saveArchiveDownloadIsolateCount(int count) async {
    log.debug('saveArchiveDownloadIsolateCount:$count');
    archiveDownloadIsolateCount.value = count;
    await saveBeanConfig();
  }

  Future<void> saveManageArchiveDownloadConcurrency(bool value) async {
    log.debug('saveManageArchiveDownloadConcurrency:$value');
    manageArchiveDownloadConcurrency.value = value;
    await saveBeanConfig();
  }

  Future<void> saveDeleteArchiveFileAfterDownload(bool value) async {
    log.debug('saveDeleteArchiveFileAfterDownload:$value');
    deleteArchiveFileAfterDownload.value = value;
    await saveBeanConfig();
  }

  Future<void> saveRestoreTasksAutomatically(bool value) async {
    log.debug('saveRestoreTasksAutomatically:$value');
    restoreTasksAutomatically.value = value;
    await saveBeanConfig();
  }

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
