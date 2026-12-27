import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/app_update_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/storage_service.dart';
import 'package:jhentai/src/setting/mouse_setting.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late File version;
  late _Legacy old;
  late AppDb db;
  Future<String?> read(ConfigEnum key, [String subkey = '']) => localConfigService.read(configKey: key, subConfigKey: subkey);
  Future<void> start(List<UpdateHandler> steps) async {
    final upgrade = AppUpdateService()..updateHandlers = steps;
    await upgrade.doInitBean();
    await upgrade.doAfterBeanReady();
  }

  setUp(() async {
    final paths = pathService, original = storageService, store = localConfigService, originalLog = log, mouse = mouseSetting;
    final warn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDb.forTesting(NativeDatabase.memory());
    final root = await Directory.systemTemp.createTemp('jhentai-legacy-settings-');
    version = File(p.join(root.path, 'jhentai.version'));
    pathService = PathService()
      ..tempDir = root
      ..appDocDir = root
      ..appSupportDir = root;
    storageService = old = _Legacy();
    localConfigService = LocalConfigService(db);
    mouseSetting = MouseSetting();
    log = _Quiet();
    addTearDown(() async {
      await db.close();
      mouseSetting = mouse;
      pathService = paths;
      log = originalLog;
      storageService = original;
      localConfigService = store;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warn;
      await root.delete(recursive: true);
    });
  });

  for (final text in ['', 'damaged', '-1', '${AppUpdateService.toVersion + 1}']) {
    test('an unrecognized version record is preserved ($text)', () async {
      version.writeAsStringSync(text);
      await start([MigrateStorageConfigHandler(), MigrateGalleryHistoryHandler()]);
      expect(version.readAsStringSync(), text);
      expect(await db.select(db.localConfig).get(), isEmpty);
    });
  }

  test('an actual first run still initializes version and upgrade markers', () async {
    await start([MigrateStorageConfigHandler(), MigrateGalleryHistoryHandler()]);
    expect(version.readAsStringSync(), AppUpdateService.toVersion.toString());
    expect(await read(ConfigEnum.migrateStorageConfig), 'true');
    expect(await read(ConfigEnum.migrateGalleryHistory), 'true');
  });

  for (final desktop in [false, true]) {
    test('the real upgrade order carries the old search to SQLite (desktop=$desktop)', () async {
      version.writeAsStringSync('6');
      await old.write('searchConfig: SearchPageMobileV2Logic', SearchConfig(keyword: 'mobile').toJson());
      if (desktop) {
        await old.write('searchConfig: DesktopSearchPageTabLogic', SearchConfig(keyword: 'desktop').toJson());
      }
      await start([MigrateSearchConfigHandler(), MigrateStorageConfigHandler()]);
      final text = await read(ConfigEnum.searchConfig, ConfigEnum.searchPageSubKey);
      expect(text, isNotNull);
      expect(SearchConfig.fromJson(jsonDecode(text!)).keyword, desktop ? 'desktop' : 'mobile');
    });
  }

  for (final kind in ['mobile', 'desktop', 'current', 'edited']) {
    test('a search in the only backup survives a rejected import and a fresh startup ($kind)', () async {
      version.writeAsStringSync('6');
      final original = jsonEncode({
        'searchConfig: SearchPageMobileV2Logic': SearchConfig(keyword: 'mobile').toJson(),
        if (kind != 'mobile') 'searchConfig: DesktopSearchPageTabLogic': SearchConfig(keyword: 'desktop').toJson(),
        if (kind == 'current') 'searchConfig: ${ConfigEnum.searchPageSubKey}': SearchConfig(keyword: 'current').toJson(),
      });
      final backup = File(p.join(version.parent.path, 'jhentai.bak'))..writeAsStringSync(original);
      Future<void> restart() async {
        storageService = StorageService();
        await storageService.doInitBean();
        await start([MigrateSearchConfigHandler(), MigrateStorageConfigHandler()]);
      }

      await db.customStatement("""
        CREATE TRIGGER reject_search BEFORE INSERT ON local_config
        WHEN NEW.config_key = 'searchConfig' BEGIN SELECT RAISE(IGNORE); END
      """);
      await restart();
      expect(await read(ConfigEnum.migrateStorageConfig), isNull);
      expect(version.readAsStringSync(), AppUpdateService.toVersion.toString());
      expect(backup.readAsStringSync(), original);
      await db.customStatement('DROP TRIGGER reject_search');
      if (kind == 'edited') {
        await localConfigService.write(configKey: ConfigEnum.searchConfig, subConfigKey: ConfigEnum.searchPageSubKey, value: jsonEncode(SearchConfig(keyword: kind)));
      }
      await restart();
      final text = await read(ConfigEnum.searchConfig, ConfigEnum.searchPageSubKey);
      expect(text, isNotNull);
      expect(SearchConfig.fromJson(jsonDecode(text!)).keyword, kind);
      expect(await read(ConfigEnum.migrateStorageConfig), 'true');
      expect(backup.readAsStringSync(), original);
      expect(File(p.join(version.parent.path, 'jhentai.gs')).existsSync(), isFalse);
    });
  }

  test('settings, lists, scalar values, searches and reading positions retain their types', () async {
    version.writeAsStringSync('11');
    await old.write('mouseSetting', {'wheelScrollSpeed': 12.5});
    await old.write('windowWidth', 812.5);
    await old.write('windowMaximize', false);
    await old.write('downloadPageGalleryType', 1);
    await old.write('dismissVersion', '8.1.0');
    await old.write('displayGalleryGroups', ['A', 'B']);
    await old.write('searchConfig: GallerysPageLogic', SearchConfig(keyword: 'saved').toJson());
    for (int i = 1; i <= 201; ++i) {
      await old.write('readIndexRecord::$i', i * 3);
    }
    await start([MigrateStorageConfigHandler()]);
    expect(mouseSetting.wheelScrollSpeed.value, 12.5);
    expect(await read(ConfigEnum.windowWidth), '812.5');
    expect(await read(ConfigEnum.windowMaximize), 'false');
    expect(await read(ConfigEnum.downloadPageBodyType), '1');
    expect(await read(ConfigEnum.dismissVersion), '8.1.0');
    expect(jsonDecode((await read(ConfigEnum.displayGalleryGroups))!), ['A', 'B']);
    expect(jsonDecode((await read(ConfigEnum.searchConfig, 'GalleryPageLogic'))!)['keyword'], 'saved');
    expect(await read(ConfigEnum.readIndexRecord, '201'), '603');
    expect(await read(ConfigEnum.migrateStorageConfig), 'true');
  });

  test('a refused setting leaves the upgrade retryable without replacing newer data', () async {
    version.writeAsStringSync('11');
    await old.write('windowWidth', 900.0);
    await old.write('mouseSetting', {'wheelScrollSpeed': 4.5});
    await db.customStatement("""
      CREATE TRIGGER reject_mouse BEFORE INSERT ON local_config
      WHEN NEW.config_key = 'mouseSetting' BEGIN SELECT RAISE(IGNORE); END
    """);
    await start([MigrateStorageConfigHandler()]);
    expect(await read(ConfigEnum.migrateStorageConfig), isNull);
    expect(await read(ConfigEnum.windowWidth), isNull);
    expect(mouseSetting.wheelScrollSpeed.value, 5.0);
    await db.customStatement('DROP TRIGGER reject_mouse');
    await localConfigService.write(configKey: ConfigEnum.windowWidth, value: '1000.0');
    await start([MigrateStorageConfigHandler()]);
    expect(await read(ConfigEnum.windowWidth), '1000.0');
    expect(mouseSetting.wheelScrollSpeed.value, 4.5);
    expect(await read(ConfigEnum.migrateStorageConfig), 'true');
  });

  test('a failed second batch rolls back every position and a retry preserves newer progress', () async {
    version.writeAsStringSync('11');
    for (int i = 1; i <= 501; ++i) {
      await old.write('readIndexRecord::$i', i * 2);
    }
    final updates = <Map<String, String?>>[];
    final sub = localConfigService.readIndexChanges.listen(updates.add);
    addTearDown(sub.cancel);
    await db.customStatement("""
      CREATE TRIGGER skip_tail BEFORE INSERT ON local_config
      WHEN NEW.config_key = 'readIndexRecord' AND NEW.sub_config_key = '501' BEGIN SELECT RAISE(IGNORE); END
    """);
    await start([MigrateStorageConfigHandler()]);
    expect(await read(ConfigEnum.migrateStorageConfig), isNull);
    expect(await read(ConfigEnum.readIndexRecord, '1'), isNull);
    expect(updates, isEmpty);
    await db.customStatement('DROP TRIGGER skip_tail');
    await localConfigService.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: '1', value: '77');
    await start([MigrateStorageConfigHandler()]);
    expect(await read(ConfigEnum.readIndexRecord, '1'), '77');
    expect(await read(ConfigEnum.readIndexRecord, '501'), '1002');
    expect(updates.last, hasLength(500));
    expect(await read(ConfigEnum.migrateStorageConfig), 'true');
  });

  test('a failed search rename keeps the old spelling for the next launch', () async {
    version.writeAsStringSync('12');
    await localConfigService.write(configKey: ConfigEnum.searchConfig, subConfigKey: 'GallerysPageLogic', value: 'saved');
    await db.customStatement("""
      CREATE TRIGGER skip_rename BEFORE UPDATE ON local_config
      WHEN OLD.sub_config_key = 'GallerysPageLogic' BEGIN SELECT RAISE(IGNORE); END
    """);
    await start([RenameGallerysPageLogicKeyHandler()]);
    expect(await read(ConfigEnum.renameGallerysPageLogicKey), isNull);
    expect(await read(ConfigEnum.searchConfig, 'GallerysPageLogic'), 'saved');
    await db.customStatement('DROP TRIGGER skip_rename');
    await start([RenameGallerysPageLogicKeyHandler()]);
    expect(await read(ConfigEnum.searchConfig, 'GalleryPageLogic'), 'saved');
    expect(await read(ConfigEnum.searchConfig, 'GallerysPageLogic'), isNull);
    expect(await read(ConfigEnum.renameGallerysPageLogicKey), 'true');
  });

  test('a malformed legacy value cannot mark the settings complete', () async {
    version.writeAsStringSync('11');
    await old.write('mouseSetting', {'wheelScrollSpeed': 7.5});
    await old.write('windowWidth', 'bad');
    await start([MigrateStorageConfigHandler()]);
    expect(await read(ConfigEnum.mouseSetting), isNull);
    expect(await read(ConfigEnum.migrateStorageConfig), isNull);
    await old.write('windowWidth', 900);
    await start([MigrateStorageConfigHandler()]);
    expect(await read(ConfigEnum.windowWidth), '900');
    expect(await read(ConfigEnum.migrateStorageConfig), 'true');
  });

  test('a newer version written during startup is not downgraded', () async {
    version.writeAsStringSync('10');
    final upgrade = AppUpdateService()..updateHandlers = [];
    await upgrade.doInitBean();
    version.writeAsStringSync('123');
    await upgrade.doAfterBeanReady();
    expect(version.readAsStringSync(), '123');
    expect(version.parent.listSync(), hasLength(1));
  });

  test('the old spelling of a key cannot replace a modern search', () async {
    version.writeAsStringSync('12');
    for (final key in ['GallerysPageLogic', 'GalleryPageLogic']) {
      await localConfigService.write(configKey: ConfigEnum.searchConfig, subConfigKey: key, value: key);
    }
    await start([RenameGallerysPageLogicKeyHandler()]);
    expect(await read(ConfigEnum.searchConfig, 'GalleryPageLogic'), 'GalleryPageLogic');
    expect(await read(ConfigEnum.searchConfig, 'GallerysPageLogic'), 'GallerysPageLogic');
  });
}

class _Legacy extends StorageService {
  final _values = <String, dynamic>{};

  @override
  T? read<T>(String key) => _values[key] as T?;

  @override
  Future<void> write(String key, dynamic value) async {
    _values[key] = value;
  }

  @override
  T getKeys<T>() => _values.keys as T;
}

class _Quiet extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
