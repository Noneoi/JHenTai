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
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';

import 'ranklist_pages.dart';

Finder rankCard(String title) => find.byWidgetPredicate((w) => w is EHGalleryListCard && w.gallery.title == title, skipOffstage: false);

Finder rankLabel(int rank) => find.textContaining('#$rank · ', skipOffstage: false);

Future<void> submitRankFilter(WidgetTester tester, String text) async {
  final field = find.byType(TextField);
  await tester.ensureVisible(field);
  await tester.pump();
  await tester.enterText(field, text);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await pumpRankFrames(tester);
  expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
}

Future<void> tapRankControl(WidgetTester tester, Finder control) async {
  if (control.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(control);
    await pumpRankFrames(tester);
  }
  await tester.tap(control);
  await pumpRankFrames(tester);
}

// The unfiltered page keeps its load-more indicator animated between site pages.
Future<void> pumpRankFrames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<FixtureRanklistLogic> pumpRanklistFixture(
  WidgetTester tester, {
  double width = 530,
  double height = 720,
  FixtureRanklistLogic? fixture,
  Widget Function()? home,
  double scale = 1,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en', 'US'),
  List<Locale>? supportedLocales,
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
  tester.view.physicalSize = Size(desktop ? width + 360 : width, height);
  addTearDown(() {
    tester.view.reset();
    Get.reset();
    log = oldLog;
    styleSetting.actualLayout = oldLayout;
    styleSetting.listMode.value = oldMode;
    advancedSetting.inNoImageMode.value = oldImageMode;
  });
  final logic = fixture ?? FixtureRanklistLogic();
  Get.put<RanklistPageLogic>(logic, permanent: true);
  await tester.pumpWidget(GetMaterialApp(
    locale: locale,
    navigatorObservers: [RouteDepartureObserver()],
    supportedLocales: supportedLocales ?? [locale],
    translations: LocaleText(),
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeConfig.theme(brightness == Brightness.dark ? UIConfig.defaultDarkThemeColor : UIConfig.defaultLightThemeColor, brightness),
    builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
    home: home?.call() ??
        (desktop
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
            : const RanklistPage()),
    getPages: [GetPage(name: Routes.details, page: () => _details(Get.arguments)), GetPage(name: Routes.ranklist, page: () => const RanklistPage())],
  ));
  await pumpRankFrames(tester);
  return logic;
}

Widget _details(Object? argument) => Scaffold(appBar: AppBar(), body: Text('Fixture details #${(argument as DetailsPageArgument).galleryUrl.gid}'));

class _FixtureLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}
}
