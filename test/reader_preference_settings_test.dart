import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/eh_namespace.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/detail_action.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/setting/preference/setting_preference_page.dart';
import 'package:jhentai/src/pages/setting/read/setting_read_page.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/macos_reader_super_resolution.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _MemoryConfig store;
  late _Translation translation;
  late _SearchOrder order;

  setUp(() {
    final oldLocale = Get.locale;
    final oldStore = localConfigService, oldLog = log;
    final oldRead = readSetting, oldPrefs = preferenceSetting, oldStyle = styleSetting;
    final oldTranslation = tagTranslationService, oldOrder = tagSearchOrderOptimizationService;
    addTearDown(() {
      Get.reset();
      Get.locale = oldLocale;
      localConfigService = oldStore;
      log = oldLog;
      readSetting = oldRead;
      preferenceSetting = oldPrefs;
      styleSetting = oldStyle;
      tagTranslationService = oldTranslation;
      tagSearchOrderOptimizationService = oldOrder;
    });
    localConfigService = store = _MemoryConfig();
    log = _SilentLog();
    readSetting = ReadSetting();
    preferenceSetting = PreferenceSetting()..locale.value = const Locale('ru', 'RU');
    styleSetting = StyleSetting()..actualLayout = LayoutMode.mobileV2;
    tagTranslationService = translation = _Translation();
    tagSearchOrderOptimizationService = order = _SearchOrder();
  });

  test('old shared reader settings migrate independently and malformed fields do not abort later settings', () {
    final reader = readSetting;
    reader.applyBeanConfig(jsonEncode({
      'readDirection': ReadDirection.right2leftDoubleColumn.index,
      'displayFirstPageAlone': false,
      'imageRegionWidthRatio': 76,
      'imageSpace': 7,
      'autoModeInterval': 3,
      'enableImmersiveMode': 'no',
      'turnPageMode': -1,
      'deviceDirection': 100,
      'portraitReadDirection': 'invalid',
      'showThumbnails': false,
      'autoDetectWebtoon': true,
    }));
    expect(reader.enableImmersiveMode.value, isTrue);
    expect(reader.showThumbnails.value, isFalse);
    expect(reader.turnPageMode.value, TurnPageMode.adaptive);
    expect(reader.autoModeStyle.value, AutoModeStyle.scroll);
    expect(reader.autoModeInterval.value, 3.0);
    expect(reader.deviceDirection.value, DeviceDirection.followSystem);
    expect(reader.imageSpace.value, 7);
    expect(reader.portraitReadDirection.value, ReadDirection.right2leftDoubleColumn);
    expect(reader.landscapeReadDirection.value, ReadDirection.right2leftDoubleColumn);
    expect(reader.portraitDisplayFirstPageAlone.value, isFalse);
    expect(reader.landscapeDisplayFirstPageAlone.value, isFalse);
    expect(reader.portraitImageRegionWidthRatio.value, 76);
    expect(reader.landscapeImageRegionWidthRatio.value, 76);
    expect(reader.autoDetectWebtoon.value, isTrue);
    final before = reader.toConfigString();
    for (final broken in ['[1]', '{', 'null', '"string"']) {
      reader.applyBeanConfig(broken);
      expect(reader.toConfigString(), before);
    }
    expect(store.writes, 0);
  });

  test('reader limits protect sliders, dropdown choices, image widths and byte conversions', () async {
    final reader = readSetting;
    final localDistance = reader.preloadDistanceLocal.value;
    reader.applyBeanConfig(jsonEncode({
      'customBrightness': 130,
      'readerImageBrightness': -50,
      'autoModeInterval': 0,
      'imageSpace': 9,
      'imageRegionWidthRatio': 0,
      'portraitImageRegionWidthRatio': 999,
      'landscapeImageRegionWidthRatio': 'bad',
      'maxImageKilobyte': 0x7fffffffffffffff,
      'preloadDistance': -1,
      'preloadDistanceLocal': 4,
      'preloadPageCount': 100000,
      'preloadPageCountLocal': 2.5,
      'readerUpscaleWidthLimit': 1234,
      'doubleTapZoomFactor': 100,
    }));
    expect(reader.customBrightness.value, 100);
    expect(reader.readerImageBrightness.value, 0);
    expect(reader.autoModeInterval.value, 0.5);
    expect(reader.imageSpace.value, 6);
    expect(reader.imageRegionWidthRatio.value, 1);
    expect(reader.portraitImageRegionWidthRatio.value, 100);
    expect(reader.landscapeImageRegionWidthRatio.value, 1);
    expect(reader.maxImageKilobyte.value * 1024, isPositive);
    expect(reader.preloadDistance.value, 1);
    expect(reader.preloadDistanceLocal.value, localDistance);
    expect(reader.preloadPageCount.value, 1);
    expect(reader.preloadPageCountLocal.value, 3);
    expect(reader.readerUpscaleWidthLimit.value, MacosReaderSuperResolution.defaultWidthLimit);
    expect(reader.doubleTapZoomFactor.value, ReadSetting.defaultDoubleTapZoomFactor);
    await reader.saveImageSpace(12);
    await reader.savePreloadPageCountLocal(-1);
    await reader.saveDoubleTapZoomFactor(double.nan);
    await reader.saveReaderUpscaleWidthLimit(200);
    await reader.saveAutoModeInterval(double.infinity);
    expect(store.writes, 0);
    await reader.saveMaxImageKilobyte(-5);
    await reader.savePortraitImageRegionWidthRatio(0);
    await reader.saveLandscapeImageRegionWidthRatio(101);
    final restored = ReadSetting()..applyBeanConfig(store.rows[ConfigEnum.readSetting]!);
    expect(restored.maxImageKilobyte.value, 1);
    expect(restored.portraitImageRegionWidthRatio.value, 1);
    expect(restored.landscapeImageRegionWidthRatio.value, 100);
  });

  test('invalid preferences keep a supported locale and recover each field separately', () {
    final prefs = preferenceSetting;
    for (final broken in ['_', 'en___US', 12, null]) {
      prefs.applyBeanConfig(jsonEncode({'locale': broken}));
      expect(prefs.locale.value, const Locale('ru', 'RU'));
    }
    prefs.applyBeanConfig(jsonEncode({
      'locale': 'zh_Hant_TW',
      'defaultTab': -1,
      'pinnedBottomTab': 'home',
      'defaultDownloadTab': 99,
      'hideScroll2TopButton': 1.5,
      'drawerGestureEdgeWidth': 10000,
      'tagSearchConfig': 'none',
      'showAllComments': 'yes',
      'showUtcTime': true,
      'tagSuggestionNamespacePriorities': ['artist', 'rows', 'a', 99, 'language'],
      'hiddenPopularCategories': ['x', null, '', 'x'],
      'confirmDestructiveActions': true,
    }));
    expect(prefs.locale.value, const Locale('zh', 'TW'));
    expect(prefs.defaultTab.value, TabBarIconNameEnum.home);
    expect(prefs.pinnedBottomTab.value, isNull);
    expect(prefs.defaultDownloadTab.value, DownloadPageGalleryType.download);
    expect(prefs.hideScroll2TopButton.value, Scroll2TopButtonModeEnum.scrollDown);
    expect(prefs.drawerGestureEdgeWidth.value, 300);
    expect(prefs.searchBehaviour.value, SearchBehaviour.inheritAll);
    expect(prefs.showAllComments.value, isFalse);
    expect(prefs.showUtcTime.value, isTrue);
    expect(prefs.tagSuggestionNamespacePriorities.value, [EHNamespace.artist, EHNamespace.language]);
    expect(prefs.hiddenPopularCategories, {'x'});
    expect(prefs.confirmDestructiveActions.value, isTrue);
    expect(store.writes, 0);
  });

  Future<void> checkWrites(
    JHLifeCircleBeanWithConfigStorage settings,
    JHLifeCircleBeanWithConfigStorage Function() reopen,
    List<(String, Object?, Future<void> Function())> changes,
  ) async {
    for (final (key, next, save) in changes) {
      final before = jsonDecode(settings.toConfigString()) as Map<String, dynamic>;
      final writes = store.writes;
      expect(before[key], isNot(next), reason: key);
      await save();
      final expected = {...before, key: next};
      expect(store.writes, writes + 1, reason: key);
      expect(jsonDecode(store.rows[settings.configEnum]!), expected, reason: key);
      expect(jsonDecode(settings.toConfigString()), expected, reason: key);
      final restored = reopen();
      await restored.refreshBean();
      expect(jsonDecode(restored.toConfigString()), expected, reason: key);
    }
  }

  test('each reader save changes only the matching field and survives a clean reload', () async {
    final reader = readSetting..applyBeanConfig('{"imageSpace":7}');
    await checkWrites(reader, ReadSetting.new, [
      ('imageRegionWidthRatio', 82, () => reader.saveImageRegionWidthRatio(82)),
      ('portraitImageRegionWidthRatio', 90, () => reader.savePortraitImageRegionWidthRatio(90)),
      ('landscapeImageRegionWidthRatio', 63, () => reader.saveLandscapeImageRegionWidthRatio(63)),
      ('imageSpace', 8, () => reader.saveImageSpace(8)),
      ('customBrightness', 15, () => reader.saveCustomBrightness(15)),
      ('readerImageBrightness', 75, () => reader.saveReaderImageBrightness(75)),
      ('maxImageKilobyte', 2048, () => reader.saveMaxImageKilobyte(2048)),
      ('preloadDistance', 2, () => reader.savePreloadDistance(2)),
      ('preloadDistanceLocal', 5, () => reader.savePreloadDistanceLocal(5)),
      ('preloadPageCount', 8, () => reader.savePreloadPageCount(8)),
      ('preloadPageCountLocal', 10, () => reader.savePreloadPageCountLocal(10)),
      ('readDirection', ReadDirection.right2leftSinglePage.index, () => reader.saveReadDirection(ReadDirection.right2leftSinglePage)),
      ('portraitReadDirection', ReadDirection.right2leftList.index, () => reader.savePortraitReadDirection(ReadDirection.right2leftList)),
      ('landscapeReadDirection', ReadDirection.left2rightDoubleColumn.index, () => reader.saveLandscapeReadDirection(ReadDirection.left2rightDoubleColumn)),
      ('portraitDisplayFirstPageAlone', false, () => reader.savePortraitDisplayFirstPageAlone(false)),
      ('landscapeDisplayFirstPageAlone', false, () => reader.saveLandscapeDisplayFirstPageAlone(false)),
      ('singlePageStartCorner', 'bottomLeft', () => reader.saveSinglePageStartCorner(ReaderStartCorner.bottomLeft)),
      ('wheelZoomModifier', 'alt', () => reader.saveWheelZoomModifier(ReaderWheelZoomModifier.alt)),
      ('doubleTapZoomFactor', 2.0, () => reader.saveDoubleTapZoomFactor(2)),
      ('tapZoneConfig', TapZoneConfig.vertical().toJsonString(), () => reader.saveTapZoneConfig(TapZoneConfig.vertical())),
      ('thirdPartyViewerPath', '/synthetic/viewer', () => reader.saveThirdPartyViewerPath('/synthetic/viewer')),
      ('thirdPartyViewerPath', null, () => reader.saveThirdPartyViewerPath(null)),
    ]);
    expect(reader.tapZoneConfig, TapZoneConfig.vertical());
    expect(store.rows.keys, [ConfigEnum.readSetting]);
  });

  test('preference saves retain legacy keys, nullable pins and rollback on failed custom edits', () async {
    final prefs = preferenceSetting;
    await checkWrites(prefs, PreferenceSetting.new, [
      ('defaultTab', TabBarIconNameEnum.watched.index, () => prefs.saveDefaultTab(TabBarIconNameEnum.watched)),
      ('defaultDownloadTab', DownloadPageGalleryType.local.index, () => prefs.saveDefaultDownloadTab(DownloadPageGalleryType.local)),
      ('pinnedBottomTab', 'favorite', () => prefs.savePinnedBottomTab(TabBarIconNameEnum.favorite)),
      ('drawerGestureEdgeWidth', 20, () => prefs.saveDrawerGestureEdgeWidth(-5)),
      ('showComments', false, () => prefs.saveShowComments(false)),
      ('showAllComments', true, () => prefs.saveShowAllComments(true)),
      ('showHVInfo', true, () => prefs.saveShowHVInfo(true)),
      ('tagSearchConfig', SearchBehaviour.inheritPartially.index, () => prefs.saveTagSearchConfig(SearchBehaviour.inheritPartially)),
      ('enableDefaultFavorite', true, () => prefs.saveEnableDefaultFavorite(true)),
      ('enableDefaultTagSet', false, () => prefs.saveEnableDefaultTagSet(false)),
      ('readFromCover', true, () => prefs.saveReadFromCover(true)),
      ('confirmDestructiveActions', true, () => prefs.saveConfirmDestructiveActions(true)),
    ]);
    await prefs.savePinnedBottomTab(null);
    final saved = store.rows[ConfigEnum.preferenceSetting]!;
    expect(jsonDecode(saved), isNot(contains('pinnedBottomTab')));
    store.reject = true;
    await expectLater(prefs.saveHiddenPopularCategories({'fixture'}), throwsStateError);
    await expectLater(prefs.saveMacDetailActions(DetailActionSettings([], [DetailAction.favorite])), throwsStateError);
    expect(prefs.toConfigString(), saved);
    expect(store.rows, {ConfigEnum.preferenceSetting: saved});
  });

  Future<void> mount(WidgetTester tester, Widget page, {double width = 320, double height = 5000}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(GetMaterialApp(
      translations: LocaleText(),
      locale: preferenceSetting.locale.value,
      home: page,
    ));
    await tester.pumpAndSettle();
  }

  Finder inRow(String title, Finder child) => find.descendant(of: find.widgetWithText(ListTile, title.tr), matching: child);
  Finder field(String title) => inRow(title, find.byType(TextField));
  Finder confirm(String title) => inRow(title, find.widgetWithIcon(IconButton, Icons.check));

  testWidgets('reader edits survive parent rebuilds and conditional rows, save separately and dispose with the page', (tester) async {
    readSetting
      ..readDirection.value = ReadDirection.top2bottomList
      ..enableMaxImageKilobyte.value = true;
    final pageKey = UniqueKey();
    late StateSetter rebuild;
    await mount(tester, StatefulBuilder(builder: (context, setState) {
      rebuild = setState;
      return SettingReadPage(key: pageKey);
    }));
    const ratio = 'imageRegionWidthRatio', limit = 'imageMaxKilobytes';
    final widthInput = tester.widget<TextField>(field(ratio)).controller!;
    final kbInput = tester.widget<TextField>(field(limit)).controller!;
    await tester.enterText(field(ratio), '62');
    await tester.enterText(field(limit), '3456');
    readSetting.enableMaxImageKilobyte.value = false;
    rebuild(() {});
    await tester.pumpAndSettle();
    expect(field(limit), findsNothing);
    readSetting.enableMaxImageKilobyte.value = true;
    tester.view.physicalSize = const Size(620, 5000);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field(ratio)).controller, same(widthInput));
    expect(tester.widget<TextField>(field(limit)).controller, same(kbInput));
    expect(widthInput.text, '62');
    expect(kbInput.text, '3456');
    expect(store.writes, 0);

    await tester.tap(confirm(limit));
    await tester.pumpAndSettle();
    final saved = ReadSetting()..applyBeanConfig(store.rows[ConfigEnum.readSetting]!);
    expect(saved.maxImageKilobyte.value, 3456);
    expect(saved.imageRegionWidthRatio.value, 100);
    await tester.enterText(field(ratio), '');
    await tester.tap(confirm(ratio));
    await tester.pumpAndSettle();
    expect(store.writes, 1);
    await tester.enterText(field(ratio), '62');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    saved.applyBeanConfig(store.rows[ConfigEnum.readSetting]!);
    expect(saved.maxImageKilobyte.value, 3456);
    expect(saved.imageRegionWidthRatio.value, 62);
    expect(store.writes, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(() => widthInput.addListener(() {}), throwsFlutterError);
    expect(() => kbInput.addListener(() {}), throwsFlutterError);
  });

  testWidgets('both settings pages adapt to narrow panes and enlarged Russian labels inside a wide Mac window', (tester) async {
    readSetting
      ..readDirection.value = ReadDirection.top2bottomList
      ..enableMaxImageKilobyte.value = true
      ..enableDoubleTapToScaleUp.value = true
      ..autoUpscaleReaderPages.value = true;
    preferenceSetting.enableTagZHTranslation.value = true;
    styleSetting.actualLayout = LayoutMode.desktop;
    late StateSetter resize;
    double pane = 640, scale = 1;
    await mount(tester, StatefulBuilder(builder: (context, setState) {
      resize = setState;
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: Row(
          children: [
            SizedBox(width: pane, child: const SettingReadPage()),
            SizedBox(width: pane, child: const SettingPreferencePage()),
          ],
        ),
      );
    }), width: 1320, height: 900);
    final readerList = find.descendant(of: find.byType(SettingReadPage), matching: find.byType(Scrollable)).first;
    final preferenceList = find.descendant(of: find.byType(SettingPreferencePage), matching: find.byType(Scrollable)).first;
    final direction = find.byType(DropdownButton<ReadDirection>);
    final language = find.byType(DropdownButton<Locale>);
    for (final (width, factor) in [(640.0, 1.0), (320.0, 1.5), (280.0, 1.75), (640.0, 1.0)]) {
      resize(() {
        pane = width;
        scale = factor;
      });
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(SettingReadPage)).width, width);
      expect(tester.getSize(find.byType(SettingPreferencePage)).width, width);
      expect(tester.widget<DropdownButton<Locale>>(language).isExpanded, width < 560);
      expect(tester.getRect(language).right, lessThanOrEqualTo(2 * width));
      final limit = confirm('imageMaxKilobytes');
      await tester.scrollUntilVisible(limit, 440, scrollable: readerList);
      expect(tester.getRect(limit).right, lessThanOrEqualTo(width));
      await tester.scrollUntilVisible(direction, 440, scrollable: readerList);
      expect(tester.widget<DropdownButton<ReadDirection>>(direction).isExpanded, width < 560);
      await tester.scrollUntilVisible(find.text('spaceBetweenImages'.tr), 440, scrollable: readerList);
      await tester.scrollUntilVisible(find.text('blockingRules'.tr), 440, scrollable: preferenceList);
      for (final list in [readerList, preferenceList]) {
        tester.state<ScrollableState>(list).position.jumpTo(0);
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    expect(store.writes, 0);
  });

  testWidgets('old spacing 7 is retained until choosing the displayed 8, including in a narrow Russian menu', (tester) async {
    readSetting.applyBeanConfig('{"imageSpace":7}');
    await mount(tester, const SettingReadPage(), width: 280);
    final spacing = inRow('spaceBetweenImages', find.byType(DropdownButton<int>));
    final dropdown = tester.widget<DropdownButton<int>>(spacing);
    expect(dropdown.value, 7);
    expect(dropdown.items!.map((item) => item.value), [0, 2, 4, 6, 7, 8, 10]);
    await tester.tap(spacing);
    await tester.pumpAndSettle();
    await tester.tap(find.text('8').hitTestable().last);
    await tester.pumpAndSettle();
    expect(readSetting.imageSpace.value, 8);
    expect(jsonDecode(store.rows[ConfigEnum.readSetting]!)['imageSpace'], 8);
    expect(tester.widget<DropdownButton<int>>(spacing).items!.map((item) => item.value), [0, 2, 4, 6, 8, 10]);
    final direction = find.byType(DropdownButton<ReadDirection>);
    expect(tester.widget<DropdownButton<ReadDirection>>(direction).isExpanded, isTrue);
    await tester.tap(direction);
    await tester.pumpAndSettle();
    await tester.tap(find.text(ReadDirection.right2leftDoubleColumn.name.tr).hitTestable().last);
    await tester.pumpAndSettle();
    expect(readSetting.readDirection.value, ReadDirection.right2leftDoubleColumn);
    expect(find.byKey(const Key('displayFirstPageAloneGlobally')), findsOneWidget);
    expect(find.byKey(const Key('preloadPageCount')), findsOneWidget);
    expect(find.byKey(const Key('preloadDistanceInOnlineMode')), findsNothing);
  });

  testWidgets('orientation-specific widths, first pages and mixed preload modes follow their own direction', (tester) async {
    readSetting = _SeparateDirections()
      ..enableOrientationSpecificReadDirection.value = true
      ..portraitReadDirection.value = ReadDirection.top2bottomList
      ..landscapeReadDirection.value = ReadDirection.top2bottomList;
    await mount(tester, const SettingReadPage());
    const portrait = 'portraitImageRegionWidthRatio', landscape = 'landscapeImageRegionWidthRatio';
    expect(field('imageRegionWidthRatio'), findsNothing);
    await tester.enterText(field(portrait), '55');
    await tester.enterText(field(landscape), '83');
    await tester.tap(confirm(landscape));
    await tester.pumpAndSettle();
    expect(readSetting.portraitImageRegionWidthRatio.value, 100);
    expect(readSetting.landscapeImageRegionWidthRatio.value, 83);
    await tester.tap(confirm(portrait));
    await tester.pumpAndSettle();
    final direction = inRow('landscapeReadDirection', find.byType(DropdownButton<ReadDirection>));
    tester.widget<DropdownButton<ReadDirection>>(direction).onChanged!(ReadDirection.left2rightDoubleColumn);
    await tester.pumpAndSettle();
    expect(field(landscape), findsNothing);
    expect(field(portrait), findsOneWidget);
    expect(find.byKey(const Key('portraitDisplayFirstPageAlone')), findsNothing);
    await tester.tap(find.byKey(const Key('landscapeDisplayFirstPageAlone')));
    for (final (title, value) in [
      ('preloadDistanceInOnlineMode', 5),
      ('preloadDistanceInLocalMode', 10),
      ('preloadPageCount', 2),
      ('preloadPageCountInLocalMode', 8),
    ]) {
      await tester.pumpAndSettle();
      final menu = inRow(title, find.byType(DropdownButton<int>));
      tester.widget<DropdownButton<int>>(menu).onChanged!(value);
    }
    await tester.pumpAndSettle();
    final restored = ReadSetting()..applyBeanConfig(store.rows[ConfigEnum.readSetting]!);
    expect(restored.imageRegionWidthRatio.value, 100);
    expect(restored.portraitImageRegionWidthRatio.value, 55);
    expect(restored.landscapeImageRegionWidthRatio.value, 83);
    expect(restored.landscapeDisplayFirstPageAlone.value, isFalse);
    expect(restored.portraitDisplayFirstPageAlone.value, isTrue);
    expect(restored.preloadDistance.value, 5);
    expect(restored.preloadDistanceLocal.value, 10);
    expect(restored.preloadPageCount.value, 2);
    expect(restored.preloadPageCountLocal.value, 8);
  });

  testWidgets('tag progress and late versions remain independent, enabling fetches only when needed', (tester) async {
    translation.loadingState.value = LoadingState.success;
    await mount(tester, const SettingPreferencePage(), width: 280);
    const translate = 'enableTagZHTranslation', optimize = 'zhTagSearchOrderOptimization';
    expect(find.byKey(const Key('showR18GImageDirectly')), findsNothing);
    translation.timeStamp.value = 'fixture-1';
    await tester.pump();
    expect(inRow(translate, find.textContaining('fixture-1')), findsOneWidget);
    await tester.tap(inRow(translate, find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(translation.requests, 0);
    expect(find.byKey(const Key('showR18GImageDirectly')), findsOneWidget);
    await tester.tap(inRow(optimize, find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(order.requests, 1);
    order.loadingState.value = LoadingState.loading;
    order.downloadProgress.value = '37 KB';
    await tester.pump();
    expect(inRow(optimize, find.textContaining('37 KB')), findsOneWidget);
    expect(inRow(translate, find.textContaining('fixture-1')), findsOneWidget);
    order.loadingState.value = LoadingState.error;
    await tester.pumpAndSettle();
    await tester.tap(inRow(optimize, find.byIcon(Icons.refresh)));
    expect(order.requests, 2);
    await tester.tap(inRow(translate, find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('showR18GImageDirectly')), findsNothing);
    final restored = PreferenceSetting()..applyBeanConfig(store.rows[ConfigEnum.preferenceSetting]!);
    expect(restored.enableTagZHTranslation.value, isFalse);
    expect(restored.enableTagZHSearchOrderOptimization.value, isTrue);
  });

  testWidgets('preference controls preserve callbacks and use their pane width across a resize', (tester) async {
    preferenceSetting.defaultTab.value = TabBarIconNameEnum.history;
    await mount(tester, const SettingPreferencePage());
    final languages = find.byType(DropdownButton<Locale>);
    final language = tester.widget<DropdownButton<Locale>>(languages);
    expect(language.items!.map((item) => item.value.toString()), LocaleText().keys.keys);
    expect(language.isExpanded, isTrue);
    final slider = tester.widget<Slider>(inRow('drawerGestureEdgeWidth', find.byType(Slider)));
    slider.onChanged!(137.0);
    await tester.pump();
    expect(preferenceSetting.drawerGestureEdgeWidth.value, 137);
    expect(store.writes, 0);
    slider.onChangeEnd!(137.0);
    await tester.pumpAndSettle();
    expect(store.writes, 1);
    final pause = store.pending = Completer<void>();
    language.onChanged!(const Locale('en', 'US'));
    await tester.pump();
    expect(Get.locale, const Locale('ru', 'RU'));
    pause.complete();
    await tester.pumpAndSettle();
    expect(Get.locale, const Locale('en', 'US'));
    expect(find.text('language'.tr), findsOneWidget);
    tester.view.physicalSize = const Size(680, 5000);
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<Locale>>(languages).isExpanded, isFalse);
    await tester.tap(find.widgetWithText(SwitchListTile, 'enableDefaultFavorite'.tr));
    await tester.pumpAndSettle();
    expect(find.text('enableDefaultFavoriteHint'.tr), findsOneWidget);
    final search = tester.widget<DropdownButton<SearchBehaviour>>(find.byType(DropdownButton<SearchBehaviour>));
    search.onChanged!(SearchBehaviour.none);
    await tester.pumpAndSettle();
    expect(find.text('noneHint'.tr), findsOneWidget);
    final restored = PreferenceSetting()..applyBeanConfig(store.rows[ConfigEnum.preferenceSetting]!);
    expect(restored.defaultTab.value, TabBarIconNameEnum.history);
    expect(restored.drawerGestureEdgeWidth.value, 137);
    expect(restored.locale.value, const Locale('en', 'US'));
    expect(restored.enableDefaultFavorite.value, isTrue);
    expect(restored.searchBehaviour.value, SearchBehaviour.none);
  });
}

// Exercise the mobile branch on a desktop test host without changing the platform.
class _SeparateDirections extends ReadSetting {
  @override
  bool get usesOrientationSpecificDirection => enableOrientationSpecificReadDirection.value;
}

class _MemoryConfig extends LocalConfigService {
  final rows = <ConfigEnum, String>{};
  int writes = 0;
  bool reject = false;
  Completer<void>? pending;

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async {
    if (reject) {
      throw StateError('test write failure');
    }
    if (pending != null) {
      await pending!.future;
    }
    rows[configKey] = value;
    return ++writes;
  }

  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async => rows[configKey];
}

class _Translation extends TagTranslationService {
  int requests = 0;

  @override
  Future<void> fetchDataFromGithub() async {
    requests++;
  }
}

class _SearchOrder extends TagSearchOrderOptimizationService {
  int requests = 0;

  @override
  Future<void> fetchDataFromGithub() async {
    requests++;
  }
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
