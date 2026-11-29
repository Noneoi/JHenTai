import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart' show right;
import 'package:jhentai/src/pages/ranklist/ranklist_page.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_gallery_waterflow_card.dart';
import 'package:jhentai/src/widget/jump_page_dialog.dart';

import 'fixtures/ranklist_pages.dart';

void main() {
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

  testWidgets('an empty ranking page can reach a match on the next site page and return from its card', (tester) async {
    final logic = await _pumpRanklist(tester);
    expect(logic.requests, [(RanklistType.day, 0)]);
    expect(_card('Coastal Sketch 1'), findsOneWidget);

    await _submit(tester, 'language:chinese');
    expect(find.text('rankNoMatches'.tr), findsOneWidget);
    expect(find.text('rankFilterScope'.tr), findsOneWidget);
    expect(logic.requests, [(RanklistType.day, 0)]);

    await _tap(tester, find.text('rankNextPage'.tr));
    expect(logic.requests, [(RanklistType.day, 0), (RanklistType.day, 1)]);
    expect(_card('River Atlas'), findsOneWidget);
    expect(_card('River Atlas Draft'), findsOneWidget);
    expect(_rank(51), findsOneWidget);
    expect(_rank(52), findsOneWidget);
    expect(_card('Mountain Atlas'), findsNothing);

    await _submit(tester, 'River Atlas');
    await _tap(tester, find.byType(PopupMenuButton<bool>));
    await _tap(tester, find.widgetWithText(PopupMenuItem<bool>, 'rankExclude'.tr));
    await tester.enterText(find.byType(TextField), 'Draft');
    await _tap(tester, find.byTooltip('rankAddFilter'.tr));
    expect(logic.state.visibleGalleries.map((g) => g.title), ['River Atlas']);
    expect(_card('River Atlas Draft').hitTestable(), findsNothing);
    expect(_card('River Atlas'), findsOneWidget);
    expect(find.byType(InputChip), findsNWidgets(3));
    expect(logic.requests, hasLength(2));

    await _tap(tester, _card('River Atlas'));
    expect(Get.currentRoute, Routes.details);
    expect(find.text('Fixture details #51'), findsOneWidget);
    await _tap(tester, find.byType(BackButton));
    expect(find.byType(InputChip), findsNWidgets(3));
    expect(_rank(51), findsOneWidget);

    final exclusion = '${'rankExclude'.tr} · Draft';
    await _tap(tester, find.byTooltip('removeSearchFilter'.trParams({'filter': exclusion})));
    expect(_card('River Atlas Draft'), findsOneWidget);
    await _tap(tester, find.text('rankClearFilters'.tr));
    expect(find.byType(InputChip), findsNothing);
    expect(_card('Coastal Sketch 1'), findsOneWidget);
    expect(_rank(1), findsOneWidget);
    expect(logic.state.visibleGalleries.map((g) => g.title), containsAllInOrder(['Coastal Sketch 50', 'River Atlas', 'River Atlas Draft', 'Mountain Atlas']));
    expect(logic.requests, hasLength(2));
  }, variant: macOS);

  testWidgets('jump, previous page, refresh and all four periods keep the ranking filter', (tester) async {
    final logic =
        await _pumpRanklist(tester, width: 320, brightness: Brightness.dark, locale: const Locale('zh', 'CN'), scale: 1.7, mode: ListMode.waterfallFlowBig);
    await _submit(tester, 'language:chinese');
    for (final (key, period) in [
      ('rankMonthly', RanklistType.month),
      ('rankYearly', RanklistType.year),
      ('rankAllTime', RanklistType.allTime),
      ('rankDaily', RanklistType.day),
    ]) {
      await _tap(tester, find.byTooltip('rankPeriod'.tr));
      await _tap(tester, find.widgetWithText(PopupMenuItem<RanklistType>, key.tr));
      expect(logic.requests.last, (period, 0));
      expect(find.text('rankNoMatches'.tr), findsOneWidget);
      expect(find.byType(InputChip), findsOneWidget);
    }

    await _tap(tester, find.byTooltip('jumpPageTo'.tr));
    final dialog = find.byType(JumpPageDialog);
    await tester.enterText(find.descendant(of: dialog, matching: find.byType(TextField)), '3');
    await _tap(tester, find.widgetWithText(TextButton, 'OK'.tr));
    expect(logic.requests.last, (RanklistType.day, 2));
    expect(find.text('rankNoMatches'.tr), findsOneWidget);
    expect(find.text('rankNextPage'.tr), findsNothing);
    await _tap(tester, find.text('rankPreviousPage'.tr));
    expect(logic.requests.last, (RanklistType.day, 1));
    expect(find.byType(EHGalleryWaterFlowCard, skipOffstage: false), findsNWidgets(2));
    expect(_rank(51), findsOneWidget);

    await _tap(tester, find.byTooltip('refresh'.tr));
    expect(logic.requests.last, (RanklistType.day, 0));
    expect(logic.requests, hasLength(8));
    expect(find.byType(InputChip), findsOneWidget);
    expect(find.text('rankNoMatches'.tr), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final (locale, width, scale, brightness) in [
    (const Locale('ru', 'RU'), 320.0, 2.0, Brightness.dark),
    (const Locale('pt', 'BR'), 530.0, 1.6, Brightness.light),
    (const Locale('zh', 'TW'), 320.0, 1.3, Brightness.light),
    (const Locale('ko', 'KR'), 530.0, 1.0, Brightness.dark),
  ]) {
    testWidgets('ranking filter validation and long removable chips at ${width.toInt()} in $locale', (tester) async {
      final logic = await _pumpRanklist(tester, width: width, scale: scale, locale: locale, brightness: brightness);
      await _submit(tester, 'language:');
      expect(find.text('rankInvalidFilter'.tr), findsOneWidget);
      expect(find.byType(InputChip), findsNothing);
      await _submit(tester, 'Coastal Sketch');
      await _submit(tester, 'coastal sketch');
      expect(find.text('rankDuplicateFilter'.tr), findsOneWidget);
      expect(find.byType(InputChip), findsOneWidget);
      final phrase = List.filled(8, 'Synthetic map studies').join(' ');
      await _submit(tester, phrase);
      expect(find.byType(InputChip), findsNWidgets(2));
      await _tap(tester, find.text('rankNextPage'.tr, skipOffstage: false));
      expect(find.text('rankNoMatches'.tr), findsOneWidget);
      await _tap(tester, find.text('rankClearFilters'.tr));
      expect(_card('Coastal Sketch 1'), findsOneWidget);
      expect(logic.requests, [(RanklistType.day, 0), (RanklistType.day, 1)]);
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  for (final mode in [ListMode.waterfallFlowSmall, ListMode.waterfallFlowMedium]) {
    testWidgets('a desktop ${mode.name} rank opens its original gallery in the other pane', (tester) async {
      final logic = await _pumpRanklist(tester, mode: mode, desktop: true);
      await _submit(tester, 'language:chinese');
      await _tap(tester, find.text('rankNextPage'.tr));
      expect(_rank(51), findsOneWidget);
      final card = find.byWidgetPredicate((w) => w is EHGalleryWaterFlowCard && w.gallery.gid == 51);
      await _tap(tester, card);
      expect(find.text('Fixture details #51'), findsOneWidget);
      expect(find.byType(InputChip), findsOneWidget);
      await _tap(tester, find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Fixture details #51'), findsNothing);
      expect(_rank(51), findsOneWidget);
      expect(logic.requests, [(RanklistType.day, 0), (RanklistType.day, 1)]);
    }, variant: macOS);
  }

  testWidgets('other platforms keep the original ranklist controls', (tester) async {
    final logic = await _pumpRanklist(tester);
    expect(find.byType(TextField), findsNothing);
    expect(_card('Coastal Sketch 1'), findsOneWidget);
    expect(_rank(1), findsNothing);
    expect(logic.requests, [(RanklistType.day, 0)]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Finder _card(String title) => find.byWidgetPredicate((w) => w is EHGalleryListCard && w.gallery.title == title, skipOffstage: false);

Finder _rank(int rank) => find.textContaining('#$rank · ', skipOffstage: false);

Future<void> _submit(WidgetTester tester, String text) async {
  final field = find.byType(TextField);
  await tester.ensureVisible(field);
  await tester.pump();
  await tester.enterText(field, text);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await _frames(tester);
  expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
}

Future<void> _tap(WidgetTester tester, Finder control) async {
  if (control.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(control);
    await _frames(tester);
  }
  await tester.tap(control);
  await _frames(tester);
}

// The unfiltered page keeps its load-more indicator animated between site pages.
Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<FixtureRanklistLogic> _pumpRanklist(
  WidgetTester tester, {
  double width = 530,
  double scale = 1,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en', 'US'),
  ListMode mode = ListMode.listWithTags,
  bool desktop = false,
}) async {
  final oldLog = log;
  final oldLayout = styleSetting.actualLayout;
  final oldMode = styleSetting.listMode.value;
  final oldImageMode = advancedSetting.inNoImageMode.value;
  log = _FixtureLog();
  styleSetting.actualLayout = desktop ? LayoutMode.desktop : LayoutMode.mobileV2;
  styleSetting.listMode.value = mode;
  advancedSetting.inNoImageMode.value = true;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(desktop ? width + 360 : width, 720);
  addTearDown(() {
    tester.view.reset();
    Get.reset();
    log = oldLog;
    styleSetting.actualLayout = oldLayout;
    styleSetting.listMode.value = oldMode;
    advancedSetting.inNoImageMode.value = oldImageMode;
  });
  final logic = FixtureRanklistLogic();
  Get.put<RanklistPageLogic>(logic, permanent: true);
  await tester.pumpWidget(GetMaterialApp(
    locale: locale,
    supportedLocales: [locale],
    translations: LocaleText(),
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeConfig.theme(brightness == Brightness.dark ? UIConfig.defaultDarkThemeColor : UIConfig.defaultLightThemeColor, brightness),
    builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
    home: desktop
        ? Row(children: [
            SizedBox(width: width, child: const RanklistPage()),
            Expanded(
              child: Navigator(
                key: Get.nestedKey(right),
                initialRoute: Routes.blank,
                onGenerateRoute: (settings) => MaterialPageRoute<void>(
                  settings: settings,
                  builder: (_) => settings.name == Routes.details ? _details(settings.arguments) : const SizedBox(),
                ),
              ),
            ),
          ])
        : const RanklistPage(),
    getPages: [GetPage(name: Routes.details, page: () => _details(Get.arguments))],
  ));
  await _frames(tester);
  return logic;
}

Widget _details(Object? argument) => Scaffold(appBar: AppBar(), body: Text('Fixture details #${(argument as DetailsPageArgument).galleryUrl.gid}'));

class _FixtureLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
