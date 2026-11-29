import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page_logic.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_logic.dart';
import 'package:jhentai/src/pages/layout/tablet_v2/tablet_layout_page_v2.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/pages/setting/setting_page.dart';
import 'package:jhentai/src/routes/eh_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';

import 'fixtures/ranklist_pages.dart';
import 'fixtures/ranklist_screen.dart';

void main() {
  for (final mode in [LayoutMode.mobileV2, LayoutMode.desktop, LayoutMode.tabletV2]) {
    testWidgets('${mode.name} leaves a paced page one millisecond before it is due', (tester) async {
      final now = tester.binding.clock.now;
      final origin = now();
      final wide = mode != LayoutMode.mobileV2;
      final ranking = await pumpRanklistFixture(tester,
          width: wide ? 950 : 420,
          height: 800,
          desktop: wide,
          fixture: FixtureRanklistLogic(
            now: now,
            gate: RanklistRequestGate(now: now, elapsed: () => now().difference(origin)),
            rowsOnPage: (type, page) => page == 0 ? exampleRankRows(type, page) : [(page * 50 + 1, 'Coastal Sketch 49 continued', 'english')],
          ),
          home: () => _layout(mode));
      await submitRankFilter(tester, 'Coastal Sketch 49');
      final pages = ranking.requests.map((r) => r.$2);
      expect(pages, [0]);

      if (wide) {
        final deadline = ranking.state.ranklistRequestReadyAt!;
        // Let the filtered card's entrance animation finish before clicking its title.
        await tester.pump(const Duration(milliseconds: 150));
        await _click(tester, rankLabel(49));
        await pumpRankFrames(tester);
        expect(rightRouting.current, Routes.details);
        expect((rightRouting.args as DetailsPageArgument).galleryUrl.gid, 49);
        expect(find.text('Fixture details'), findsOneWidget);
        await tester.pump(deadline.difference(now()) - const Duration(milliseconds: 1));
        expect(pages, [0]);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump();
        expect(pages, [0, 1]);
        expect(rankLabel(51).hitTestable(), findsOneWidget);
        await _click(tester, find.widgetWithText(TextButton, 'rankCheckAll'.tr));
        await pumpRankFrames(tester);
        expect(ranking.state.filterStatus, RanklistFilterStatus.scanning);
      }

      late Finder settings;
      if (mode == LayoutMode.desktop) {
        settings = _sideTab(Icons.settings_outlined);
      } else if (mode == LayoutMode.tabletV2) {
        // Settings in the drawer pushes a left route. The bottom destination changes tabs.
        await _click(tester, find.byIcon(Icons.menu));
        await pumpRankFrames(tester);
        settings = find.widgetWithText(ListTile, 'setting'.tr);
        await tester.ensureVisible(settings);
        await tester.pump();
      } else {
        settings = _bottomTab(Icons.settings);
      }
      final due = ranking.state.ranklistRequestReadyAt!;
      await tester.pump(due.difference(now()) - const Duration(milliseconds: 1));
      expect(ranking.state.waitingForRanklistRequest, isTrue);
      await _click(tester, settings);
      if (mode == LayoutMode.mobileV2) {
        expect(Get.find<MobileLayoutPageV2Logic>().state.selectedNavigationIndex, 2);
      } else if (mode == LayoutMode.desktop) {
        final state = Get.find<DesktopLayoutPageLogic>().state;
        expect(state.icons[state.selectedTabIndex].routeName, Routes.setting);
      } else {
        expect(leftRouting.current, Routes.setting);
      }
      expect(ranking.state.waitingForRanklistRequest, isFalse);
      expect(ranking.state.filterStatus, RanklistFilterStatus.paused);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(seconds: 12));
      expect(find.byType(SettingPage), findsOneWidget);
      final delivered = wide ? [0, 1] : [0];
      expect(pages, delivered);

      await _click(
          tester,
          switch (mode) {
            LayoutMode.desktop => _sideTab(Icons.bar_chart_outlined),
            LayoutMode.tabletV2 => find.descendant(of: find.byType(SettingPage), matching: find.byType(BackButton)),
            _ => _bottomTab(Icons.home),
          });
      await pumpRankFrames(tester);
      await tester.pump(const Duration(seconds: 12));
      expect(ranking.state.visibleGalleries.map(ranking.state.rankOf), wide ? [49, 51] : [49]);
      expect(rankLabel(49).hitTestable(), findsOneWidget);
      expect(find.textContaining('rankStopped'.tr), findsOneWidget);
      expect(pages, delivered);
      await _click(tester, find.widgetWithText(TextButton, 'rankCheckAll'.tr));
      await tester.pump();
      expect(pages, [...delivered, delivered.length]);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 250));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  testWidgets('returning to an unfiltered last card waits for a new scroll', (tester) async {
    final now = tester.binding.clock.now;
    final origin = now();
    final ranking = await pumpRanklistFixture(tester,
        fixture: FixtureRanklistLogic(
          pageCount: 2,
          now: now,
          gate: RanklistRequestGate(now: now, elapsed: () => now().difference(origin)),
          rowsOnPage: (_, page) => [(page * 50 + 1, 'Open atlas', 'english')],
        ),
        home: () => _layout(LayoutMode.mobileV2));
    final pages = ranking.requests.map((r) => r.$2);
    expect(ranking.state.waitingForRanklistRequest, isTrue);
    await _click(tester, _bottomTab(Icons.settings));
    expect(ranking.state.waitingForRanklistRequest, isFalse);
    await pumpRankFrames(tester);
    await _click(tester, _bottomTab(Icons.home));
    await pumpRankFrames(tester);
    await tester.pump(const Duration(seconds: 10));
    expect(pages, [0]);
    final title = rankLabel(1).hitTestable();
    expect(title, findsOneWidget);
    await tester.sendEventToBinding(PointerScrollEvent(kind: PointerDeviceKind.mouse, position: tester.getCenter(title), scrollDelta: const Offset(0, 800)));
    await pumpRankFrames(tester);
    expect(pages, [0, 1]);
    expect(rankLabel(51), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 250));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}

Future<void> _click(WidgetTester tester, Finder target) async {
  final hit = target.hitTestable();
  expect(hit, findsOneWidget);
  await tester.tap(hit, kind: PointerDeviceKind.mouse);
}

Finder _bottomTab(IconData icon) => find.descendant(of: find.byType(NavigationBar), matching: find.byIcon(icon));

Finder _sideTab(IconData icon) => find.descendant(
      of: find.byWidgetPredicate((w) => w is GetBuilder<DesktopLayoutPageLogic> && w.id == Get.find<DesktopLayoutPageLogic>().tabBarId),
      matching: find.widgetWithIcon(IconButton, icon),
    );

Widget _layout(LayoutMode mode) {
  final oldTab = preferenceSetting.defaultTab.value;
  final oldLayout = styleSetting.layout.value;
  final oldRoutes = Routes.pages;
  final oldConfig = localConfigService;
  addTearDown(() {
    preferenceSetting.defaultTab.value = oldTab;
    styleSetting.layout.value = oldLayout;
    Routes.pages = oldRoutes;
    localConfigService = oldConfig;
  });
  preferenceSetting.defaultTab.value = TabBarIconNameEnum.ranklist;
  styleSetting.actualLayout = styleSetting.layout.value = mode;
  localConfigService = _OfflineLayoutConfig();
  Routes.pages = [
    for (final route in oldRoutes)
      if (route.name == Routes.details)
        EHPage(name: route.name, side: route.side, offAllBefore: route.offAllBefore, page: () => const Scaffold(body: Text('Fixture details')))
      else
        route,
  ];
  if (mode == LayoutMode.desktop) {
    final layout = DesktopLayoutPage();
    layout.state.icons.singleWhere((icon) => icon.name == TabBarIconNameEnum.search).shouldRender = false;
    return layout;
  }
  return mode == LayoutMode.tabletV2 ? const TabletLayoutPageV2() : MobileLayoutPageV2();
}

// Leave the offstage Downloads page waiting for its own startup preference.
class _OfflineLayoutConfig extends LocalConfigService {
  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) {
    expect(configKey, ConfigEnum.downloadPageBodyType);
    return Completer<String?>().future;
  }
}
