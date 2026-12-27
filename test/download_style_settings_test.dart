import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/pages/setting/download/setting_download_page.dart';
import 'package:jhentai/src/pages/setting/style/setting_style_page.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';

DownloadSetting _downloads() => DownloadSetting()
  ..downloadPath = 'test-download'.obs
  ..singleImageSavePath = 'test-save'.obs
  ..extraGalleryScanPath = <String>[].obs;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _MemoryConfig store;

  setUp(() {
    final oldStyle = styleSetting, oldDownloads = downloadSetting, oldStore = localConfigService, oldLog = log, oldLocale = Get.locale;
    addTearDown(() {
      Get.reset();
      Get.locale = oldLocale;
      styleSetting = oldStyle;
      downloadSetting = oldDownloads;
      localConfigService = oldStore;
      log = oldLog;
    });
    styleSetting = StyleSetting();
    downloadSetting = _downloads();
    localConfigService = store = _MemoryConfig();
    log = _SilentLog();
  });

  test('invalid style indices and per-page overrides do not discard later values or replace the layout observable', () async {
    final style = styleSetting;
    final layout = style.layout;
    style.applyBeanConfig(jsonEncode({
      'themeMode': -1,
      'lightThemeColor': 'invalid',
      'darkThemeColor': -1,
      'listMode': 99,
      'crossAxisCountInDetailPage': 0,
      'crossAxisCountInWaterFallFlow': 0x7fffffff,
      'crossAxisCountInGridDownloadPageForGallery': 8,
      'pageListMode': {'/bad': -1, '/wrong': '1', '/ok': ListMode.flat.index},
      'moveCover2RightSide': true,
      'layout': LayoutMode.tablet.index,
      'layoutFollowOrientation': true,
      'portraitLayout': LayoutMode.mobile.index,
      'landscapeLayout': 999,
    }));
    expect(style.themeMode.value, ThemeMode.system);
    expect(style.darkThemeColor.value.toARGB32(), 0xffffffff);
    expect(style.listMode.value, ListMode.listWithTags);
    expect(style.pageListMode, {'/ok': ListMode.flat});
    expect(style.crossAxisCountInDetailPage.value, isNull);
    expect(style.crossAxisCountInWaterFallFlow.value, isNull);
    expect(style.crossAxisCountInGridDownloadPageForGallery.value, 8);
    expect(style.moveCover2RightSide.value, isTrue);
    expect(style.layout, same(layout));
    expect(style.layout.value, LayoutMode.tabletV2);
    expect(style.portraitLayout.value, LayoutMode.mobileV2);
    expect(style.layoutForViewport(const Size(800, 900)), LayoutMode.mobileV2);
    expect(style.layoutForViewport(const Size(900, 800)), style.landscapeLayout.value);
    expect(store.rows, isEmpty);
    await style.saveThemeMode(ThemeMode.dark);
    final restored = StyleSetting()..applyBeanConfig(store.rows[ConfigEnum.styleSetting]!);
    expect(restored.themeMode.value, ThemeMode.dark);
    expect(restored.pageListMode, {'/ok': ListMode.flat});
    expect(restored.layout.value, LayoutMode.tabletV2);
    restored.applyBeanConfig('{"layout":999,"portraitLayout":1,"landscapeLayout":0,"layoutFollowOrientation":false}');
    expect(restored.layout.value, LayoutMode.tabletV2);
    expect(restored.portraitLayout.value, LayoutMode.tabletV2);
    expect(restored.landscapeLayout.value, LayoutMode.mobileV2);
    expect(restored.layoutFollowOrientation.value, isFalse);
  });

  test('invalid queue parameters never block later fields and the legacy priority key remains readable', () async {
    final settings = downloadSetting;
    settings.applyBeanConfig(jsonEncode({
      'recentGalleryGroups': ['photos', 1, 'books'],
      'downloadTaskConcurrency': 0,
      'maximum': -3,
      'period': 0x7fffffffffffffff,
      'downloadAllGallerysOfSamePriority': true,
      'archiveDownloadIsolateCount': -1,
      'manageArchiveDownloadConcurrency': 'bad',
      'restoreTasksAutomatically': true,
    }));
    expect(settings.recentGalleryGroups, ['photos', 'books']);
    expect(settings.downloadTaskConcurrency.value, 6);
    expect(settings.maximum.value, 2);
    expect(settings.period.value, const Duration(seconds: 1));
    expect(settings.downloadAllGalleriesOfSamePriority.value, isTrue);
    expect(settings.archiveDownloadIsolateCount.value, 1);
    expect(settings.restoreTasksAutomatically.value, isTrue);
    await settings.saveMaximum(0);
    await settings.savePeriod(Duration.zero);
    await settings.saveDownloadTaskConcurrency(-1);
    expect(store.rows, isEmpty);
    settings.applyBeanConfig('{"downloadTaskConcurrency":3,"maximum":100,"period":1,"archiveDownloadIsolateCount":42}');
    await settings.saveManageArchiveDownloadConcurrency(false);
    final restored = _downloads()..applyBeanConfig(store.rows[ConfigEnum.downloadSetting]!);
    expect(restored.downloadTaskConcurrency.value, 3);
    expect(restored.maximum.value, 100);
    expect(restored.period.value, const Duration(milliseconds: 1));
    expect(restored.archiveDownloadIsolateCount.value, 10);
    expect(restored.manageArchiveDownloadConcurrency.value, isFalse);
  });

  Future<void> open(WidgetTester tester, Widget page) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(280, 720);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(GetMaterialApp(locale: const Locale('ru', 'RU'), translations: LocaleText(), home: page));
    await tester.pumpAndSettle();
  }

  Future<DropdownButton<T>> menu<T>(WidgetTester tester, String title) async {
    final row = find.widgetWithText(ListTile, title.tr);
    await tester.scrollUntilVisible(row, 260, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    return tester.widget<DropdownButton<T>>(find.descendant(of: row, matching: find.byType(DropdownButton<T>)));
  }

  testWidgets('narrow style selectors preserve per-grid counts and can switch a custom count to automatic', (tester) async {
    styleSetting.applyBeanConfig(jsonEncode({
      'listMode': ListMode.waterfallFlowMedium.index,
      'crossAxisCountInWaterFallFlow': 3,
      'crossAxisCountInGridDownloadPageForGroup': 1,
      'crossAxisCountInGridDownloadPageForGallery': 8,
      'layout': LayoutMode.mobile.index,
    }));
    await open(tester, const SettingStylePage());
    expect((await menu<ListMode>(tester, 'listStyle')).value, ListMode.waterfallFlowMedium);
    final groups = await menu<int?>(tester, 'crossAxisCountInGridDownloadPageForGroup');
    expect(groups.value, 1);
    groups.onChanged!(null);
    final galleries = await menu<int?>(tester, 'crossAxisCountInGridDownloadPageForGallery');
    expect(galleries.value, 8);
    galleries.onChanged!(5);
    expect((await menu<LayoutMode>(tester, 'layoutMode')).value, LayoutMode.mobileV2);
    final saved = StyleSetting()..applyBeanConfig(store.rows[ConfigEnum.styleSetting]!);
    expect(saved.crossAxisCountInWaterFallFlow.value, 3);
    expect(saved.crossAxisCountInGridDownloadPageForGroup.value, isNull);
    expect(saved.crossAxisCountInGridDownloadPageForGallery.value, 5);
  });

  testWidgets('non-preset download rates display once in a narrow pane and each control writes its own field', (tester) async {
    downloadSetting.applyBeanConfig('{"downloadTaskConcurrency":3,"maximum":7,"period":1500,"archiveDownloadIsolateCount":4}');
    downloadSetting.defaultArchiveGroup.value = 'archive' * 40;
    await open(tester, const SettingDownloadPage());
    final concurrency = await menu<int>(tester, 'downloadTaskConcurrency');
    expect(concurrency.value, 3);
    expect(concurrency.items!.where((item) => item.value == 3), hasLength(1));
    concurrency.onChanged!(8);
    final maximum = await menu<int>(tester, 'speedLimit');
    expect(maximum.value, 7);
    maximum.onChanged!(5);
    final period = await menu<Duration>(tester, 'speedLimit');
    expect(period.value, const Duration(milliseconds: 1500));
    period.onChanged!(const Duration(seconds: 2));
    final isolates = await menu<int>(tester, 'archiveDownloadIsolateCount');
    expect(isolates.value, 4);
    isolates.onChanged!(3);
    await tester.pumpAndSettle();
    final saved = _downloads()..applyBeanConfig(store.rows[ConfigEnum.downloadSetting]!);
    expect(saved.downloadTaskConcurrency.value, 8);
    expect(saved.maximum.value, 5);
    expect(saved.period.value, const Duration(seconds: 2));
    expect(saved.archiveDownloadIsolateCount.value, 3);
  });
}

class _MemoryConfig extends LocalConfigService {
  final rows = <ConfigEnum, String>{};

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async {
    rows[configKey] = value;
    return 1;
  }
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}
}
