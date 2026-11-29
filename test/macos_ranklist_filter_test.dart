import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_gallery_waterflow_card.dart';
import 'package:jhentai/src/widget/jump_page_dialog.dart';

import 'fixtures/ranklist_screen.dart';

void main() {
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

  testWidgets('a submitted filter finds rank 51 on the next site page and keeps the card when returning', (tester) async {
    final logic = await pumpRanklistFixture(tester);
    expect(logic.requests, [(RanklistType.day, 0)]);
    expect(rankCard('Coastal Sketch 1'), findsOneWidget);

    await submitRankFilter(tester, 'language:chinese');
    expect(find.text('rankFilterScope'.tr), findsOneWidget);
    expect(logic.requests.take(2), [(RanklistType.day, 0), (RanklistType.day, 1)]);
    expect(rankCard('River Atlas'), findsOneWidget);
    expect(rankCard('River Atlas Draft'), findsOneWidget);
    expect(rankLabel(51), findsOneWidget);
    expect(rankLabel(52), findsOneWidget);
    expect(rankCard('Mountain Atlas'), findsNothing);

    await submitRankFilter(tester, 'River Atlas');
    await tapRankControl(tester, find.byType(PopupMenuButton<bool>));
    await tapRankControl(tester, find.widgetWithText(PopupMenuItem<bool>, 'rankExclude'.tr));
    await tester.enterText(find.byType(TextField), 'Draft');
    await tapRankControl(tester, find.byTooltip('rankAddFilter'.tr));
    expect(logic.state.visibleGalleries.map((g) => g.title), ['River Atlas']);
    expect(rankCard('River Atlas Draft').hitTestable(), findsNothing);
    expect(rankCard('River Atlas'), findsOneWidget);
    expect(find.byType(InputChip), findsNWidgets(3));
    expect(logic.requests, [(RanklistType.day, 0), (RanklistType.day, 1), (RanklistType.day, 2)]);

    await tapRankControl(tester, rankCard('River Atlas'));
    expect(Get.currentRoute, Routes.details);
    expect(find.text('Fixture details #51'), findsOneWidget);
    await tapRankControl(tester, find.byType(BackButton));
    expect(find.byType(InputChip), findsNWidgets(3));
    expect(rankLabel(51), findsOneWidget);

    final exclusion = '${'rankExclude'.tr} · Draft';
    await tapRankControl(tester, find.byTooltip('removeSearchFilter'.trParams({'filter': exclusion})));
    expect(rankCard('River Atlas Draft'), findsOneWidget);
    await tapRankControl(tester, find.text('rankClearFilters'.tr));
    expect(find.byType(InputChip), findsNothing);
    expect(rankCard('Coastal Sketch 1'), findsOneWidget);
    expect(rankLabel(1), findsOneWidget);
    expect(logic.state.visibleGalleries.map((g) => g.title), containsAllInOrder(['Coastal Sketch 50', 'River Atlas', 'River Atlas Draft', 'Mountain Atlas']));
    expect(logic.requests, [(RanklistType.day, 0), (RanklistType.day, 1), (RanklistType.day, 2)]);
  }, variant: macOS);

  testWidgets('jump, previous page, refresh and all four periods keep the ranking filter', (tester) async {
    final logic = await pumpRanklistFixture(tester,
        width: 320, brightness: Brightness.dark, locale: const Locale('zh', 'CN'), scale: 1.7, mode: ListMode.waterfallFlowBig);
    await submitRankFilter(tester, 'language:chinese');
    for (final (key, period) in [
      ('rankMonthly', RanklistType.month),
      ('rankYearly', RanklistType.year),
      ('rankAllTime', RanklistType.allTime),
      ('rankDaily', RanklistType.day),
    ]) {
      final before = logic.requests.length;
      await tapRankControl(tester, find.byTooltip('rankPeriod'.tr));
      await tapRankControl(tester, find.widgetWithText(PopupMenuItem<RanklistType>, key.tr));
      expect(logic.requests.skip(before).take(2), [(period, 0), (period, 1)]);
      expect(logic.state.visibleGalleries.map(logic.state.rankOf), [51, 52]);
      expect(find.byType(InputChip), findsOneWidget);
    }

    await tapRankControl(tester, find.byTooltip('jumpPageTo'.tr));
    final dialog = find.byType(JumpPageDialog);
    await tester.enterText(find.descendant(of: dialog, matching: find.byType(TextField)), '3');
    await tapRankControl(tester, find.widgetWithText(TextButton, 'OK'.tr));
    expect(logic.state.galleries.single.title, 'Summit Drawings');
    expect(find.text('rankNoMatches'.tr), findsOneWidget);
    expect(find.text('rankNextPage'.tr), findsNothing);
    await tapRankControl(tester, find.text('rankPreviousPage'.tr));
    expect(logic.state.visibleGalleries.map(logic.state.rankOf), [51, 52]);
    expect(find.byType(EHGalleryWaterFlowCard, skipOffstage: false), findsNWidgets(2));
    expect(rankLabel(51), findsOneWidget);

    final beforeRefresh = logic.requests.length;
    await tapRankControl(tester, find.byTooltip('refresh'.tr));
    expect(logic.requests.skip(beforeRefresh).take(2), [(RanklistType.day, 0), (RanklistType.day, 1)]);
    expect(find.byType(InputChip), findsOneWidget);
    expect(logic.state.visibleGalleries.map(logic.state.rankOf), [51, 52]);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final (locale, width, scale, brightness) in [
    (const Locale('ru', 'RU'), 320.0, 2.0, Brightness.dark),
    (const Locale('pt', 'BR'), 530.0, 1.6, Brightness.light),
    (const Locale('zh', 'TW'), 320.0, 1.3, Brightness.light),
    (const Locale('ko', 'KR'), 530.0, 1.0, Brightness.dark),
  ]) {
    testWidgets('ranking filter validation and long removable chips at ${width.toInt()} in $locale', (tester) async {
      final logic = await pumpRanklistFixture(tester, width: width, scale: scale, locale: locale, brightness: brightness);
      await submitRankFilter(tester, 'language:');
      expect(find.text('rankInvalidFilter'.tr), findsOneWidget);
      expect(find.byType(InputChip), findsNothing);
      await submitRankFilter(tester, 'Coastal Sketch');
      await submitRankFilter(tester, 'coastal sketch');
      expect(find.text('rankDuplicateFilter'.tr), findsOneWidget);
      expect(find.byType(InputChip), findsOneWidget);
      final phrase = List.filled(8, 'Synthetic map studies').join(' ');
      await submitRankFilter(tester, phrase);
      expect(find.byType(InputChip), findsNWidgets(2));
      expect(logic.state.filterStatus, RanklistFilterStatus.complete);
      expect(find.text('rankNoMatchesComplete'.tr, skipOffstage: false), findsOneWidget);
      await tapRankControl(tester, find.text('rankClearFilters'.tr));
      expect(rankCard('Coastal Sketch 1'), findsOneWidget);
      expect(logic.requests, [(RanklistType.day, 0), (RanklistType.day, 1), (RanklistType.day, 2)]);
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  for (final mode in [ListMode.waterfallFlowSmall, ListMode.waterfallFlowMedium]) {
    testWidgets('a desktop ${mode.name} rank opens its original gallery in the other pane', (tester) async {
      final logic = await pumpRanklistFixture(tester, mode: mode, desktop: true);
      await submitRankFilter(tester, 'language:chinese');
      expect(rankLabel(51), findsOneWidget);
      final card = find.byWidgetPredicate((w) => w is EHGalleryWaterFlowCard && w.gallery.gid == 51);
      await tapRankControl(tester, card);
      expect(find.text('Fixture details #51'), findsOneWidget);
      expect(find.byType(InputChip), findsOneWidget);
      await tapRankControl(tester, find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Fixture details #51'), findsNothing);
      expect(rankLabel(51), findsOneWidget);
      expect(logic.requests, [(RanklistType.day, 0), (RanklistType.day, 1), (RanklistType.day, 2)]);
    }, variant: macOS);
  }

  testWidgets('other platforms keep the original ranklist controls', (tester) async {
    final logic = await pumpRanklistFixture(tester);
    expect(find.byTooltip('rankTimingTitle'.tr), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(rankCard('Coastal Sketch 1'), findsOneWidget);
    expect(rankLabel(1), findsNothing);
    expect(logic.requests, [(RanklistType.day, 0)]);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.linux, TargetPlatform.windows}));
}
