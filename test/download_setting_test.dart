import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get_rx/get_rx.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:path/path.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('recent gallery groups can be disabled', () {
    DownloadSetting setting = DownloadSetting();
    setting.recentGalleryGroups = ['recent', 'older'];

    expect(setting.preferredGalleryGroups, ['recent', 'older']);

    setting.prioritizeRecentGalleryGroups.value = false;
    expect(setting.preferredGalleryGroups, isEmpty);
  });

  test('extra scan paths serialize in order as a plain JSON list', () {
    final setting = DownloadSetting()
      ..downloadPath = 'download'.obs
      ..extraGalleryScanPath = ['fixture/b', 'fixture/图 1'].obs
      ..singleImageSavePath = 'save'.obs;

    final stored = setting.toConfigString();
    setting.extraGalleryScanPath.add('fixture/new');
    expect(jsonDecode(stored)['extraGalleryScanPath'], ['fixture/b', 'fixture/图 1']);
    expect(jsonDecode(setting.toConfigString())['extraGalleryScanPath'], ['fixture/b', 'fixture/图 1', 'fixture/new']);
  });

  test('the gallery limit accepts positive integers and old configs use the existing policy', () {
    final setting = DownloadSetting()
      ..downloadPath = 'download'.obs
      ..extraGalleryScanPath = <String>[].obs
      ..singleImageSavePath = 'save'.obs;
    final stored = jsonDecode(setting.toConfigString()) as Map<String, dynamic>;
    expect(stored.remove('activeGalleryLimit'), isNull);
    setting.activeGalleryLimit.value = 2;
    setting.applyBeanConfig(jsonEncode(stored));
    expect(setting.activeGalleryLimit.value, isNull);

    for (final limit in [1, 2, 19, 0, -1, '1', 1.5, true, null]) {
      setting.applyBeanConfig(jsonEncode({...stored, 'activeGalleryLimit': limit}));
      final expected = limit is int && limit > 0 ? limit : null;
      expect(setting.activeGalleryLimit.value, expected);
      expect(jsonDecode(setting.toConfigString())['activeGalleryLimit'], expected);
    }
    expect(setting.downloadTaskConcurrency.value, 6);
  });

  group('macOS single image save directory', () {
    const channel = MethodChannel('jhentai/single_image_save_directory');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Directory root;
    late _DownloadConfigStorage config;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('jhentai-single-image-test-');
      final originalPathService = pathService;
      final originalConfigService = localConfigService;
      final originalLog = log;
      pathService = PathService()
        ..appDocDir = root
        ..tempDir = await Directory(join(root.path, 'tmp')).create();
      config = _DownloadConfigStorage(join(root.path, 'legacy'));
      localConfigService = config;
      log = _SilentLog();
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        pathService = originalPathService;
        localConfigService = originalConfigService;
        log = originalLog;
        await root.delete(recursive: true);
      });
    });

    test('restores the native path before applying config and keeps it on config refresh', () async {
      final restored = join(root.path, 'restored');
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'restore');
        return restored;
      });
      final setting = DownloadSetting();

      await setting.initBean();
      expect(setting.singleImageSavePath.value, restored);
      expect(setting.downloadTaskConcurrency.value, 3);

      config.savedImagePath = join(root.path, 'imported');
      await setting.refreshBean();
      expect(setting.singleImageSavePath.value, restored);
      expect(jsonDecode(setting.toConfigString()), isNot(contains('singleImageSavePath')));
    });

    for (final hasInvalidBookmark in [false, true]) {
      test('uses the existing default when the bookmark is ${hasInvalidBookmark ? 'invalid' : 'absent'}', () async {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'restore');
          if (hasInvalidBookmark) {
            throw PlatformException(code: 'single_image_save_directory');
          }
          return null;
        });
        final setting = DownloadSetting();

        await setting.initBean();

        expect(setting.singleImageSavePath.value, join(root.path, 'save'));
        expect(await Directory(setting.singleImageSavePath.value).exists(), isTrue);
        expect(setting.downloadTaskConcurrency.value, 3);
      });
    }

    test('replaces the path only after a successful native selection', () async {
      final original = join(root.path, 'original');
      final replacement = join(root.path, 'replacement');
      String? selection;
      bool failSelection = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'restore') {
          return original;
        }
        expect(call.method, 'choose');
        if (failSelection) {
          throw PlatformException(code: 'single_image_save_directory');
        }
        return selection;
      });
      final setting = DownloadSetting();
      await setting.initBean();

      await setting.chooseMacSingleImageSaveDirectory();
      expect(setting.singleImageSavePath.value, original);

      failSelection = true;
      await expectLater(setting.chooseMacSingleImageSaveDirectory(), throwsA(isA<PlatformException>()));
      expect(setting.singleImageSavePath.value, original);

      failSelection = false;
      selection = replacement;
      await setting.chooseMacSingleImageSaveDirectory();
      expect(setting.singleImageSavePath.value, replacement);
    });
  }, skip: !Platform.isMacOS);
}

class _DownloadConfigStorage extends LocalConfigService {
  _DownloadConfigStorage(this.savedImagePath);

  String savedImagePath;

  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = LocalConfigService.defaultSubConfigKey}) async {
    return jsonEncode({'singleImageSavePath': savedImagePath, 'downloadTaskConcurrency': 3, 'maximum': 2, 'period': 1000});
  }
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
