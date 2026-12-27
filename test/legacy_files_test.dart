import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/app_update_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/storage_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, downloads;
  late AppDb database;
  File file(String name, String text) => File(p.join(root.path, name))
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  Future<String?> marker() => localConfigService.read(configKey: ConfigEnum.renameDownloadMetadata);

  setUp(() async {
    final oldPaths = pathService, oldStore = localConfigService, oldLog = log, oldDownloads = downloadSetting;
    final warn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    root = await Directory.systemTemp.createTemp('jhentai-legacy-files-');
    downloads = Directory(p.join(root.path, 'books'))..createSync();
    pathService = PathService()
      ..appDocDir = root
      ..appSupportDir = root
      ..tempDir = root;
    downloadSetting = DownloadSetting()..downloadPath = downloads.path.obs;
    log = _Quiet();
    database = AppDb.forTesting(NativeDatabase.memory());
    localConfigService = LocalConfigService(database);
    addTearDown(() async {
      await database.close();
      pathService = oldPaths;
      localConfigService = oldStore;
      log = oldLog;
      downloadSetting = oldDownloads;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warn;
      await root.delete(recursive: true);
    });
  });

  test('legacy settings cannot overwrite the current storage file or backup', () {
    final old = file('.GetStorage.gs', 'old');
    final backup = file('.GetStorage.bak', 'old-backup');
    final current = file('jhentai.gs', 'new');
    final saved = file('jhentai.bak', 'new-backup');
    StorageService().migrateOldConfigFile();
    expect(current.readAsStringSync(), 'new');
    expect(saved.readAsStringSync(), 'new-backup');
    expect(old.readAsStringSync(), 'old');
    expect(backup.readAsStringSync(), 'old-backup');
  });

  test('a legacy storage pair transfers once without changing the bytes', () {
    file('.GetStorage.gs', 'settings');
    file('.GetStorage.bak', 'backup');
    StorageService().migrateOldConfigFile();
    StorageService().migrateOldConfigFile();
    expect(File(p.join(root.path, 'jhentai.gs')).readAsStringSync(), 'settings');
    expect(File(p.join(root.path, 'jhentai.bak')).readAsStringSync(), 'backup');
  });

  test('legacy migration keeps modern metadata and waits for both kinds of missing files', () async {
    final old = file('books/1 - Old/.metadata', 'old');
    final newer = file('books/1 - Old/metadata', 'new');
    final source = file('books/2 - Plain/.metadata', 'pages');
    final zip = file('books/Archive - 3 - Album/.archive.metadata', 'zip');
    final outside = file('outside/.metadata', 'private');
    if (!Platform.isWindows) {
      Link(p.join(downloads.path, '4 - Alias')).createSync(outside.parent.path);
    }
    await RenameMetadataHandler().onReady();
    expect(await marker(), 'true');
    expect(newer.readAsStringSync(), 'new');
    expect(old.readAsStringSync(), 'old');
    expect(File(p.join(source.parent.path, 'metadata')).readAsStringSync(), 'pages');
    expect(File(p.join(zip.parent.path, 'ametadata')).readAsStringSync(), 'zip');
    expect(File(p.join(outside.parent.path, 'metadata')).existsSync(), isFalse);
    expect(source.readAsStringSync(), 'pages');
    expect(zip.readAsStringSync(), 'zip');
  });

  test('the only valid settings backup survives full storage startup and can supply the upgrade', () async {
    final previousProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    addTearDown(() => PathProviderPlatform.instance = previousProvider);
    const contents = '{"windowWidth": 1024.0, "readIndexRecord::7": 15}';
    final backup = file('jhentai.bak', contents);
    final old = file('.GetStorage.gs', '{"windowWidth": 12.0}');
    final legacy = StorageService();
    await legacy.doInitBean();
    expect(legacy.read<double>('windowWidth'), 1024);
    expect(legacy.getKeys<Iterable<String>>(), contains('readIndexRecord::7'));
    final previousStorage = storageService;
    storageService = legacy;
    addTearDown(() => storageService = previousStorage);
    final migration = MigrateStorageConfigHandler();
    expect(await migration.match(11, 13), isTrue);
    await migration.onInit();
    await migration.onReady();
    expect(await localConfigService.read(configKey: ConfigEnum.windowWidth), '1024.0');
    expect(await localConfigService.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: '7'), '15');
    expect(await localConfigService.read(configKey: ConfigEnum.migrateStorageConfig), 'true');
    expect(File(p.join(root.path, 'jhentai.gs')).existsSync(), isFalse);
    expect(backup.readAsStringSync(), contents);
    expect(old.readAsStringSync(), '{"windowWidth": 12.0}');
  });

  for (final broken in ['', '{broken']) {
    test('invalid primary data does not cause a valid settings backup to be flushed ($broken)', () async {
      final primary = file('jhentai.gs', broken);
      final backup = file('jhentai.bak', '{"mouseSetting":{"wheelScrollSpeed":9.0},"history":[1]}');
      final before = backup.readAsBytesSync();
      final legacy = StorageService();
      await legacy.doInitBean();
      expect(legacy.read<Map>('mouseSetting')!['wheelScrollSpeed'], 9.0);
      await legacy.write('temporary', 11);
      await legacy.remove('history');
      expect(legacy.read<int>('temporary'), 11);
      expect(legacy.read<List>('history'), isNull);
      expect(primary.readAsStringSync(), broken);
      expect(backup.readAsBytesSync(), before);
      final next = StorageService();
      await next.doInitBean();
      expect(next.read<Map>('mouseSetting')!['wheelScrollSpeed'], 9.0);
    });
  }

  test('an old backup on its own is still readable and preserved byte for byte', () async {
    const original = '{ "windowWidth": 1440 }';
    file('.GetStorage.bak', original);
    final service = StorageService();
    await service.doInitBean();
    expect(service.read<int>('windowWidth'), 1440);
    expect(File(p.join(root.path, 'jhentai.bak')).readAsStringSync(), original);
    expect(File(p.join(root.path, 'jhentai.gs')).existsSync(), isFalse);
  });

  test('a valid current primary wins and startup need not modify either file', () async {
    final active = file('jhentai.gs', '{"width": 1044}');
    final backup = file('jhentai.bak', '{"width": 908}');
    final service = StorageService();
    await service.doInitBean();
    expect(service.read<int>('width'), 1044);
    expect(active.readAsStringSync(), '{"width": 1044}');
    expect(backup.readAsStringSync(), '{"width": 908}');
  });

  test('unusable settings do not silently initialize as an empty library', () async {
    final primary = file('jhentai.gs', '{');
    final backup = file('jhentai.bak', 'null');
    await expectLater(StorageService().doInitBean(), throwsFormatException);
    expect(primary.readAsStringSync(), '{');
    expect(backup.readAsStringSync(), 'null');
  });

  test('an existing linked backup cannot receive the initial settings flush', () async {
    final target = file('outside', 'mine');
    Link(p.join(root.path, 'jhentai.bak')).createSync(target.path);
    await expectLater(StorageService().doInitBean(), throwsA(isA<FileSystemException>()));
    expect(target.readAsStringSync(), 'mine');
    expect(File(p.join(root.path, 'jhentai.gs')).existsSync(), isFalse);
  }, skip: Platform.isWindows);

  test('existing storage backup prevents a partial migration', () {
    final old = file('.GetStorage.gs', 'old');
    final backup = file('jhentai.bak', 'recoverable');
    StorageService().migrateOldConfigFile();
    expect(old.readAsStringSync(), 'old');
    expect(backup.readAsStringSync(), 'recoverable');
    expect(File(p.join(root.path, 'jhentai.gs')).existsSync(), isFalse);
  });

  test('a linked target leaves the upgrade pending until a safe retry', () async {
    final source = file('books/3 - Third/.metadata', 'prepare');
    final outside = file('outside/sentinel', 'untouched');
    final redirect = Link(p.join(source.parent.path, 'metadata'))..createSync(outside.path);
    await expectLater(RenameMetadataHandler().onReady(), throwsA(isA<FileSystemException>()));
    expect(await marker(), isNull);
    expect(outside.readAsStringSync(), 'untouched');
    expect(source.readAsStringSync(), 'prepare');
    redirect.deleteSync();
    await RenameMetadataHandler().onReady();
    expect(File(redirect.path).readAsStringSync(), 'prepare');
    expect(await marker(), 'true');
  }, skip: Platform.isWindows);

  test('an old hard link cannot turn another file into writable application settings', () async {
    final external = file('external', 'keep');
    final old = p.join(root.path, '.GetStorage.gs');
    final link = await Process.run('/bin/ln', [external.path, old]);
    expect(link.exitCode, 0);
    expect(StorageService().migrateOldConfigFile, throwsA(isA<FileSystemException>()));
    expect(File(p.join(root.path, 'jhentai.gs')).existsSync(), isFalse);
    expect(File(old).readAsStringSync(), 'keep');
    expect(external.readAsStringSync(), 'keep');
  }, skip: !Platform.isMacOS);

  test('an offline root cannot be mistaken for an empty, migrated library', () async {
    downloads.renameSync(p.join(root.path, 'unavailable'));
    await expectLater(RenameMetadataHandler().onReady(), throwsA(isA<FileSystemException>()));
    expect(await marker(), isNull);
  });
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

class _Quiet extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}

  @override
  Future<void> uploadError(dynamic throwable, {dynamic stackTrace, Map<String, dynamic>? extraInfos}) async {}
}
