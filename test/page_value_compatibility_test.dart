import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/loading_state.dart' as shared;
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart' show DownloadPageGalleryType;
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart' show RanklistType;
import 'package:jhentai/src/pages/search/mixin/search_page_logic_mixin.dart';
import 'package:jhentai/src/service/app_update_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/storage_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart' show LoadingState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ranklist periods keep their order and site parameters', () {
    expect(RanklistType.values.map((type) => (type.name, type.siteParameter)), [('allTime', 11), ('year', 12), ('month', 13), ('day', 15)]);
  });

  test('persisted tag service states use the same indices and values as the indicator', () {
    expect(shared.LoadingState.values, [
      LoadingState.idle,
      LoadingState.loading,
      LoadingState.error,
      LoadingState.noData,
      LoadingState.noMore,
      LoadingState.success,
    ]);
  });

  test('existing default download tab indices round-trip through preferences', () {
    final settings = PreferenceSetting();
    const tabs = [DownloadPageGalleryType.download, DownloadPageGalleryType.archive, DownloadPageGalleryType.local];
    for (final (index, tab) in tabs.indexed) {
      settings.applyBeanConfig('{"defaultDownloadTab":$index}');
      expect(settings.defaultDownloadTab.value, tab);
      expect(jsonDecode(settings.toConfigString())['defaultDownloadTab'], index);
    }
    settings.applyBeanConfig('{}');
    expect(settings.defaultDownloadTab.value, DownloadPageGalleryType.download);
  });

  test('legacy desktop and mobile searches migrate to the subkey read by the search page', () async {
    final oldStorage = storageService;
    final oldConfig = localConfigService;
    final oldLog = log;
    final db = AppDb.forTesting(NativeDatabase.memory());
    log = _QuietLog();
    localConfigService = LocalConfigService(db);
    storageService = _LegacyStorage();
    addTearDown(() async {
      storageService = oldStorage;
      localConfigService = oldConfig;
      log = oldLog;
      await db.close();
    });

    expect(SearchPageLogicMixin.searchPageConfigKey, 'search');
    for (final source in ['SearchPageMobileV2Logic', 'DesktopSearchPageTabLogic']) {
      // A desktop record takes precedence when both old layouts have saved a query.
      final query = SearchConfig(keyword: source, pageAtLeast: 17).toJson();
      await storageService.write('searchConfig: $source', query);
      await MigrateSearchConfigHandler().onReady();
      expect(storageService.read('searchConfig: search'), query);
      await MigrateStorageConfigHandler().onInit();
      final stored = await localConfigService.read(configKey: ConfigEnum.searchConfig, subConfigKey: SearchPageLogicMixin.searchPageConfigKey);
      expect(jsonDecode(stored!), query);
    }
  });
}

class _LegacyStorage extends StorageService {
  final _values = <String, dynamic>{};

  @override
  T? read<T>(String key) => _values[key] as T?;

  @override
  Future<void> write(String key, dynamic value) async {
    _values[key] = value;
  }
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
