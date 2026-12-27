import 'dart:convert';
import 'dart:io';

import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/gallery_download/download_directory_migration.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/storage_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/file_publication.dart';
import 'package:path/path.dart';

import '../database/database.dart';
import '../model/gallery.dart';
import '../setting/advanced_setting.dart';
import '../setting/download_setting.dart';
import '../setting/favorite_setting.dart';
import '../setting/mouse_setting.dart';
import '../setting/network_setting.dart';
import '../setting/performance_setting.dart';
import '../setting/preference_setting.dart';
import '../setting/security_setting.dart';
import '../setting/site_setting.dart';
import '../setting/style_setting.dart';
import '../setting/user_setting.dart';
import '../utils/locale_util.dart';
import 'jh_service.dart';
import 'log.dart';
import '../utils/uuid_util.dart';

AppUpdateService appUpdateService = AppUpdateService();

class AppUpdateService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  late File file;
  int? fromVersion;
  static const int toVersion = 13;

  List<UpdateHandler> updateHandlers = [
    FirstOpenHandler(),
    StyleSettingMigrateHandler(),
    RenameMetadataHandler(),
    UpdateLocalGalleryPathHandler(),
    UpdateReadDirectionHandler(),
    MigrateSearchConfigHandler(),
    ClearSuperResolutionSettingHandler(),
    MigrateCookieHandler(),
    MigrateLocalFilterTagsHandler(),
    MigrateGalleryHistoryHandler(),
    MigrateStorageConfigHandler(),
    RenameGallerysPageLogicKeyHandler(),
  ];

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll(updateHandlers.map((h) => h.initDependencies).expand((e) => e));

  String? _originalVersion;
  bool _recognized = false;

  @override
  Future<void> doInitBean() async {
    _recognized = false;
    _originalVersion = null;
    fromVersion = null;
    final handlers = updateHandlers;
    updateHandlers = [];
    file = File(join(pathService.getVisibleDir().resolveSymbolicLinksSync(), 'jhentai.version'));
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type == FileSystemEntityType.file) {
      _originalVersion = await file.readAsString();
      fromVersion = int.tryParse(_originalVersion!);
      if (fromVersion == null || fromVersion! < 0 || fromVersion! > toVersion) {
        log.error('Unrecognized version file, skipping legacy upgrades');
        return;
      }
    } else if (type != FileSystemEntityType.notFound) {
      log.error('Invalid version file, skipping legacy upgrades');
      return;
    }

    for (final handler in handlers) {
      try {
        if (await handler.match(fromVersion, toVersion)) {
          await handler.onInit();
          updateHandlers.add(handler);
        }
      } catch (error, stack) {
        // Do not let a failed init write its completion marker in onReady.
        log.error('UpdateHandler $handler onInit failed', error.runtimeType, stack);
      }
    }
    _recognized = true;
  }

  @override
  Future<void> doAfterBeanReady() async {
    if (!_recognized) {
      return;
    }
    await Future.wait(updateHandlers.map((handler) async {
      try {
        await handler.onReady();
      } catch (error, stack) {
        log.error('UpdateHandler $handler onReady failed', error.runtimeType, stack);
      }
    }));

    // Each resumable upgrade uses its own marker. The format version gates
    // one-time conversions (e.g. reading direction) that must not run twice.
    if (fromVersion == toVersion) {
      return;
    }
    final staged = File('${file.path}.${newUUID()}')..createSync(exclusive: true);
    try {
      await staged.writeAsString(toVersion.toString(), flush: true);
      final type = FileSystemEntity.typeSync(file.path, followLinks: false);
      if (_originalVersion == null) {
        if (type == FileSystemEntityType.notFound) {
          publishFileExclusively(staged.path, file.path);
        }
      } else if (type == FileSystemEntityType.file && file.readAsStringSync() == _originalVersion) {
        staged.renameSync(file.path);
      }
    } finally {
      if (staged.existsSync()) {
        staged.deleteSync();
      }
    }
  }
}

abstract interface class UpdateHandler {
  List<JHLifeCircleBean> get initDependencies;

  Future<bool> match(int? fromVersion, int toVersion);

  Future<void> onInit();

  Future<void> onReady();
}

class FirstOpenHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    return fromVersion == null || (await localConfigService.read(configKey: ConfigEnum.firstOpenInited) == null);
  }

  @override
  Future<void> onInit() async {}

  @override
  Future<void> onReady() async {
    if (preferenceSetting.locale.value.languageCode == 'zh') {
      await preferenceSetting.saveEnableTagZHTranslation(true);
      tagTranslationService.fetchDataFromGithub();
    }

    await localConfigService.write(configKey: ConfigEnum.firstOpenInited, value: 'true');
  }
}

class StyleSettingMigrateHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [storageService];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    return fromVersion != null && fromVersion <= 2;
  }

  @override
  Future<void> onInit() async {
    log.info('StyleSettingMigrateHandler onInit');

    Map<String, dynamic>? styleSettingMap = storageService.read<Map<String, dynamic>>(ConfigEnum.styleSetting.key);

    if (styleSettingMap?['locale'] != null) {
      await preferenceSetting.saveLanguage(localeCode2Locale(styleSettingMap!['locale']));
    }
    if (styleSettingMap?['enableTagZHTranslation'] != null) {
      await preferenceSetting.saveEnableTagZHTranslation(styleSettingMap!['enableTagZHTranslation']);
    }
    if (styleSettingMap?['showR18GImageDirectly'] != null) {
      await preferenceSetting.saveShowR18GImageDirectly(styleSettingMap!['showR18GImageDirectly']);
    }
    if (styleSettingMap?['enableQuickSearchDrawerGesture'] != null) {
      await preferenceSetting.saveEnableQuickSearchDrawerGesture(styleSettingMap!['enableQuickSearchDrawerGesture']);
    }
    if (styleSettingMap?['hideBottomBar'] != null) {
      await preferenceSetting.saveHideBottomBar(styleSettingMap!['hideBottomBar']);
    }
  }

  @override
  Future<void> onReady() async {}
}

class RenameMetadataHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [downloadSetting];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    if (fromVersion == null) {
      await localConfigService.write(configKey: ConfigEnum.renameDownloadMetadata, value: 'true');
      return false;
    } else {
      return fromVersion <= 3 || (await localConfigService.read(configKey: ConfigEnum.renameDownloadMetadata) == null);
    }
  }

  @override
  Future<void> onInit() async {}

  @override
  Future<void> onReady() async {
    log.info('RenameMetadataHandler onReady');

    await DownloadDirectoryMigration.upgradeLegacyMetadata();
    await localConfigService.write(configKey: ConfigEnum.renameDownloadMetadata, value: 'true');
  }
}

class UpdateLocalGalleryPathHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [downloadSetting];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    return fromVersion != null && fromVersion <= 4;
  }

  @override
  Future<void> onInit() async {
    log.info('UpdateLocalGalleryPathHandler onInit');
    await downloadSetting.removeExtraGalleryScanPath(downloadSetting.defaultDownloadPath);
  }

  @override
  Future<void> onReady() async {}
}

class UpdateReadDirectionHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    return fromVersion != null && fromVersion <= 5;
  }

  @override
  Future<void> onInit() async {}

  @override
  Future<void> onReady() async {
    log.info('UpdateReadDirectionHandler onReady');

    if (readSetting.readDirection.value == ReadDirection.left2rightSinglePageFitWidth) {
      await readSetting.saveReadDirection(ReadDirection.left2rightDoubleColumn);
    } else if (readSetting.readDirection.value == ReadDirection.left2rightDoubleColumn) {
      await readSetting.saveReadDirection(ReadDirection.left2rightList);
    } else if (readSetting.readDirection.value == ReadDirection.left2rightList) {
      await readSetting.saveReadDirection(ReadDirection.right2leftSinglePage);
    } else if (readSetting.readDirection.value == ReadDirection.right2leftSinglePage) {
      await readSetting.saveReadDirection(ReadDirection.right2leftDoubleColumn);
    } else if (readSetting.readDirection.value == ReadDirection.right2leftSinglePageFitWidth) {
      await readSetting.saveReadDirection(ReadDirection.right2leftList);
    }
  }
}

final _legacySearchPageKey = '${ConfigEnum.searchConfig.key}: ${ConfigEnum.searchPageSubKey}';

Map<String, dynamic>? _olderSearchConfig() =>
    storageService.read<Map<String, dynamic>>('${ConfigEnum.searchConfig.key}: DesktopSearchPageTabLogic') ??
    storageService.read<Map<String, dynamic>>('${ConfigEnum.searchConfig.key}: SearchPageMobileV2Logic');

class MigrateSearchConfigHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    return fromVersion != null && fromVersion <= 6;
  }

  @override
  Future<void> onInit() => onReady();

  bool _done = false;

  @override
  Future<void> onReady() async {
    if (_done) {
      return;
    }

    final map = _olderSearchConfig();
    if (map != null) {
      await storageService.write(_legacySearchPageKey, map);
    }
    _done = true;
  }
}

class ClearSuperResolutionSettingHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [superResolutionSetting];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    return fromVersion != null && fromVersion <= 7;
  }

  @override
  Future<void> onInit() async {
    log.info('ClearSuperResolutionSettingHandler onInit');
    await superResolutionSetting.saveModelDirectoryPath(null);
  }

  @override
  Future<void> onReady() async {}
}

class MigrateCookieHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [pathService, ehRequest];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    return fromVersion != null && fromVersion <= 8;
  }

  @override
  Future<void> onInit() async {
    log.info('MigrateCookieHandler onInit');

    File cookieFile = File(join(pathService.getVisibleDir().path, 'cookies', 'ie0_ps1', 'exhentai.org'));
    if (!await cookieFile.exists()) {
      return;
    }

    String str = await cookieFile.readAsString();
    Map<String, Map<String, dynamic>> cookieStrs = json.decode(str).cast<String, Map<String, dynamic>>();

    List<Cookie> cookies = [];
    for (Map<String, dynamic> cookieObject in cookieStrs.values) {
      for (MapEntry<String, dynamic> entry in cookieObject.entries) {
        String key = entry.key;
        String exp = '$key=([^;]+);';
        String? value = RegExp(exp).firstMatch(str)?.group(1);
        if (value != null) {
          cookies.add(Cookie(key, value));
        }
      }
    }

    await ehRequest.storeEHCookies(cookies);
  }

  @override
  Future<void> onReady() async {}
}

class MigrateLocalFilterTagsHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [storageService, localBlockRuleService];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    return fromVersion != null && fromVersion <= 9;
  }

  @override
  Future<void> onInit() async {
    log.info('MigrateLocalFilterTagsHandler onInit');

    Map<String, dynamic>? map = storageService.read<Map<String, dynamic>>(ConfigEnum.myTagsSetting.key);
    if (map != null) {
      List<TagData> localTagSets = (map['localTagSets'] as List).map((e) => TagData.fromJson(e)).toList();

      List<Future> futures = [];
      for (TagData tagData in localTagSets) {
        futures.add(localBlockRuleService.upsertBlockRule(
          LocalBlockRule(
            groupId: newUUID(),
            target: LocalBlockTargetEnum.gallery,
            attribute: LocalBlockAttributeEnum.tag,
            pattern: LocalBlockPatternEnum.equal,
            expression: '${tagData.namespace}:${tagData.key}',
          ),
        ));

        if (tagData.translatedNamespace != null && tagData.tagName != null) {
          futures.add(localBlockRuleService.upsertBlockRule(
            LocalBlockRule(
              groupId: newUUID(),
              target: LocalBlockTargetEnum.gallery,
              attribute: LocalBlockAttributeEnum.tag,
              pattern: LocalBlockPatternEnum.equal,
              expression: '${tagData.translatedNamespace}:${tagData.tagName}',
            ),
          ));
        }
      }
      await Future.wait(futures);
    }
  }

  @override
  Future<void> onReady() async {}
}

class MigrateGalleryHistoryHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [storageService];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    if (fromVersion == null) {
      await localConfigService.write(configKey: ConfigEnum.migrateGalleryHistory, value: 'true');
      return false;
    } else {
      return fromVersion <= 10 || (await localConfigService.read(configKey: ConfigEnum.migrateGalleryHistory) == null);
    }
  }

  @override
  Future<void> onInit() async {}

  @override
  Future<void> onReady() async {
    const pageSize = 60;
    final count = await GalleryHistoryDao.selectTotalCountOld();
    final existing = count == 0 ? const <int>{} : await GalleryHistoryDao.selectOldGidsAlreadyMigrated();
    int? after;
    // Bound this pass by the starting size. A retained row never blocks later pages.
    for (var i = 0; i < count; i += pageSize) {
      final page = await GalleryHistoryDao.selectOldPage(after, pageSize);
      if (page.isEmpty) {
        break;
      }
      after = page.last.gid;
      final converted = await isolateService.run(_convert, page);
      if (converted.isEmpty) {
        continue;
      }
      final current = await GalleryHistoryDao.selectMigrationTargets(converted.keys);
      final check = [...converted.values, ...current.values];
      try {
        await historyService.validateBackup(check);
      } on FormatException {
        // Only a damaged page needs individual checks. Leave both copies of a bad pair intact.
        for (final row in check) {
          try {
            await historyService.validateBackup([row]);
          } on FormatException {
            converted.remove(row.gid);
          }
        }
      }
      if (converted.isNotEmpty) {
        await GalleryHistoryDao.migrateOldPage(page, converted, current, existing);
      }
    }

    await appDb.transaction(() async {
      final remaining = await GalleryHistoryDao.selectTotalCountOld();
      if (remaining != 0) {
        throw StateError('Gallery history migration left $remaining legacy records');
      }
      const key = ConfigEnum.migrateGalleryHistory;
      await localConfigService.write(configKey: key, value: 'true');
      if (await localConfigService.read(configKey: key) != 'true' || await GalleryHistoryDao.selectTotalCountOld() != 0) {
        throw StateError('Could not confirm gallery history migration');
      }
    });
    log.info('Migrate gallery history success!');
  }

  static Map<int, GalleryHistoryV2Data> _convert(List<GalleryHistoryData> page) {
    final converted = <int, GalleryHistoryV2Data>{};
    for (final row in page) {
      try {
        final data = jsonDecode(row.jsonBody) as Map<String, dynamic>;
        final url = GalleryUrl.tryParseAddress(data['galleryUrl']);
        if (url == null ||
            url.gid != row.gid ||
            (data.containsKey('gid') && data['gid'] != row.gid) ||
            (data.containsKey('token') && data['token'] != url.token)) {
          continue;
        }
        data['galleryUrl'] = url.url;
        data['rating'] = (data['rating'] as num).toDouble();
        final cover = data['cover'] as Map<String, dynamic>;
        for (final key in ['height', 'width', 'originalImageHeight', 'originalImageWidth']) {
          if (cover[key] case final int size) {
            cover[key] = size.toDouble();
          }
        }
        final gallery = Gallery.fromJson(data);
        converted[row.gid] = GalleryHistoryV2Data(
          gid: row.gid,
          jsonBody: jsonEncode(gallery2GalleryHistoryModel(gallery)),
          lastReadTime: row.lastReadTime,
        );
      } catch (error) {
        // Invalid legacy fields stay in the source. Unexpected failures abort the page.
        if (error is! FormatException && error is! TypeError && error is! RangeError && error is! JsonUnsupportedObjectError) {
          rethrow;
        }
      }
    }
    return converted;
  }
}

class MigrateStorageConfigHandler implements UpdateHandler {
  bool _retry = false;

  @override
  List<JHLifeCircleBean> get initDependencies => [
        localConfigService,
        storageService,
        favoriteSetting,
        advancedSetting,
        downloadSetting,
        ehSetting,
        mouseSetting,
        networkSetting,
        preferenceSetting,
        performanceSetting,
        readSetting,
        securitySetting,
        siteSetting,
        styleSetting,
        superResolutionSetting,
        userSetting,
        ehRequest,
      ];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    if (fromVersion == null) {
      await localConfigService.write(configKey: ConfigEnum.migrateStorageConfig, value: 'true');
      return false;
    } else {
      _retry = fromVersion > 11;
      return !_retry || await localConfigService.read(configKey: ConfigEnum.migrateStorageConfig) == null;
    }
  }

  @override
  Future<void> onInit() async {
    final groups = <ConfigEnum, Map<String, String>>{};
    void put(ConfigEnum key, String value, [String subkey = LocalConfigService.defaultSubConfigKey]) {
      (groups[key] ??= {})[subkey] = value;
    }

    final settings = initDependencies.whereType<JHLifeCircleBeanWithConfigStorage>();
    for (final setting in settings) {
      final data = storageService.read<Map>(setting.configEnum.key);
      if (data != null) {
        put(setting.configEnum, jsonEncode(data));
      }
    }

    void scalar<T>(ConfigEnum key) {
      final value = storageService.read<T>(key.key);
      if (value != null) {
        put(key, value.toString());
      }
    }

    scalar<num>(ConfigEnum.windowWidth);
    scalar<num>(ConfigEnum.windowHeight);
    scalar<num>(ConfigEnum.leftColumnWidthRatio);
    scalar<bool>(ConfigEnum.windowMaximize);
    scalar<bool>(ConfigEnum.windowFullScreen);
    scalar<bool>(ConfigEnum.enableSearchHistoryTranslation);
    scalar<bool>(ConfigEnum.displayBlockingRulesGroup);
    scalar<int>(ConfigEnum.downloadPageBodyType);
    scalar<int>(ConfigEnum.tagTranslationServiceLoadingState);
    scalar<int>(ConfigEnum.tagSearchOrderOptimizationServiceLoadingState);
    scalar<String>(ConfigEnum.dismissVersion);
    scalar<String>(ConfigEnum.tagTranslationServiceTimestamp);
    scalar<String>(ConfigEnum.tagSearchOrderOptimizationServiceVersion);

    for (final key in [ConfigEnum.displayArchiveGroups, ConfigEnum.displayGalleryGroups]) {
      final value = storageService.read<List>(key.key);
      if (value != null) {
        put(key, jsonEncode(value));
      }
    }

    for (final source in ['DashboardPageLogic', ConfigEnum.searchPageSubKey, 'GallerysPageLogic', 'FavoritePageLogic']) {
      // A read-only backup loses its in-memory aliases on restart, even
      // when the app version advanced but the first SQLite import failed.
      final data = storageService.read<Map<String, dynamic>>('${ConfigEnum.searchConfig.key}: $source') ??
          (source == ConfigEnum.searchPageSubKey && _retry ? _olderSearchConfig() : null);
      if (data != null) {
        put(ConfigEnum.searchConfig, jsonEncode(SearchConfig.fromJson(data)), source == 'GallerysPageLogic' ? 'GalleryPageLogic' : source);
      }
    }

    await localConfigService.importLegacyValues(groups, onlyIfMissing: _retry);
    for (final setting in settings) {
      if (groups.containsKey(setting.configEnum)) {
        await setting.refreshBean();
      }
    }
    final cookies = storageService.read<List>(ConfigEnum.ehCookie.key);
    if (cookies != null && (!_retry || await localConfigService.read(configKey: ConfigEnum.ehCookie) == null)) {
      await ehRequest.storeEHCookies(cookies.cast<String>().map(Cookie.fromSetCookieValue).toList());
    }
  }

  @override
  Future<void> onReady() async {
    const key = ConfigEnum.readIndexRecord;
    final keys = storageService.getKeys<Iterable<String>?>();
    if (keys != null) {
      final positions = <String, String>{};
      for (final name in keys) {
        if (!name.startsWith('${key.key}::')) {
          continue;
        }
        final parts = name.split('::');
        if (parts.length == 2 && parts.last.isNotEmpty) {
          final index = storageService.read<int>(name);
          if (index != null) {
            positions[parts.last] = index.toString();
          }
        }
      }
      await localConfigService.importLegacyValues({key: positions}, onlyIfMissing: true);
    }

    Map? map = storageService.read(ConfigEnum.quickSearch.key);
    if (map != null) {
      await quickSearchService.applyQuickSearchSnapshot(jsonEncode(map), onlyIfMissing: true);
    }

    List? searchHistories = storageService.read(ConfigEnum.searchHistory.key);
    if (searchHistories != null) {
      await searchHistoryService.importHistories(jsonEncode(searchHistories), onlyIfMissing: true);
    }

    await localConfigService.write(configKey: ConfigEnum.migrateStorageConfig, value: 'true');
  }
}

class RenameGallerysPageLogicKeyHandler implements UpdateHandler {
  @override
  List<JHLifeCircleBean> get initDependencies => [localConfigService];

  @override
  Future<bool> match(int? fromVersion, int toVersion) async {
    if (fromVersion == null) {
      await localConfigService.write(configKey: ConfigEnum.renameGallerysPageLogicKey, value: 'true');
      return false;
    } else {
      return fromVersion <= 12 || (await localConfigService.read(configKey: ConfigEnum.renameGallerysPageLogicKey) == null);
    }
  }

  @override
  Future<void> onInit() async {
    log.info('RenameGallerysPageLogicKeyHandler onInit');

    await localConfigService.renameSearchKey('GallerysPageLogic', 'GalleryPageLogic');
    await localConfigService.write(configKey: ConfigEnum.renameGallerysPageLogicKey, value: 'true');
  }

  @override
  Future<void> onReady() async {}
}
