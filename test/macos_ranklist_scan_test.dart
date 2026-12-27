import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';
import 'package:jhentai/src/pages/home_page.dart' show left, right, leftRouting;
import 'package:jhentai/src/pages/layout/desktop/desktop_home_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page_logic.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/setting/ranklist_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';

import 'fixtures/ranklist_pages.dart';
import 'fixtures/ranklist_screen.dart';

void main() {
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

  for (final locale in const [Locale('en', 'US'), Locale('zh', 'CN'), Locale('zh', 'TW'), Locale('ko', 'KR'), Locale('pt', 'BR'), Locale('ru', 'RU')]) {
    testWidgets('saved IP wait offers one paced page on a narrow $locale screen', (tester) async {
      final now = tester.binding.clock.now;
      final start = now();
      final gate = RanklistRequestGate(now: now, elapsed: () => now().difference(start));
      await expectLater(
        gate.request<String>(
          cancelToken: CancelToken(),
          send: () async => Response(
            requestOptions: RequestOptions(path: '/toplist.php'),
            statusCode: 200,
            data: 'Your IP address is temporarily banned. Try again in 62660 seconds.',
          ),
        ),
        throwsA(isA<RanklistCooldown>()),
      );
      final logic = await pumpRanklistFixture(tester,
          locale: locale, width: 320, scale: 1.2, fixture: FixtureRanklistLogic(gate: gate, now: now, rowsOnPage: (_, page) => [(1, 'Atlas', '')]));
      final button = find.widgetWithText(TextButton, 'rankRecheck'.tr);
      expect('rankRecheck'.tr, isNot('rankRecheck'));
      expect(find.textContaining('62660'), findsOneWidget);
      await tapRankControl(tester, button);
      expect(tester.widget<TextButton>(button).onPressed, isNull);
      expect(logic.requests, isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await pumpRankFrames(tester);
      await tester.pump(const Duration(seconds: 60));
      expect(button, findsNothing);
      expect(logic.requests, [(RanklistType.day, 0)]);
      expect(logic.automaticLoadPaused, isTrue);
    }, variant: macOS);
  }

  testWidgets('draft text, IME revisions, duplicate and invalid conditions never fetch a page', (tester) async {
    final logic = await pumpRanklistFixture(tester);
    final field = find.byType(TextField);
    await tester.enterText(field, 'unsubmitted');
    await tester.pump(const Duration(seconds: 10));
    tester.testTextInput.updateEditingValue(const TextEditingValue(text: '尚', composing: TextRange(start: 0, end: 1)));
    await tester.pump();
    await tapRankControl(tester, find.byTooltip('rankAddFilter'.tr));
    tester.testTextInput.updateEditingValue(const TextEditingValue(text: '尚未', composing: TextRange(start: 0, end: 2)));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await pumpRankFrames(tester);
    expect(logic.state.filters, isEmpty);
    await submitRankFilter(tester, 'language:');
    await submitRankFilter(tester, 'Coastal Sketch');
    await submitRankFilter(tester, 'coastal sketch');
    expect(logic.state.filters, hasLength(1));
    expect(logic.requests, [(RanklistType.day, 0)]);
  }, variant: macOS);

  for (final (mode, width, expected) in [
    (ListMode.listWithTags, 320.0, 1),
    (ListMode.waterfallFlowSmall, 900.0, 4),
  ]) {
    testWidgets('actual viewport uses the ${mode.name} layout at ${width.toInt()} px', (tester) async {
      final logic = await pumpRanklistFixture(tester,
          width: width,
          height: 670,
          mode: mode,
          fixture: FixtureRanklistLogic(pageCount: 10, rowsOnPage: (type, page) => _rows(page, matches: page == 0 ? 3 : 1)));
      await submitRankFilter(tester, 'Atlas');
      expect(logic.requests, hasLength(expected));
      expect(logic.state.visibleGalleries.length, 3 + expected - 1);
      tester.view.physicalSize = Size(width, 1200);
      await pumpRankFrames(tester);
      await tester.pump(const Duration(seconds: 12));
      expect(logic.requests, hasLength(expected));
    }, variant: macOS);
  }

  for (final wheel in [false, true]) {
    testWidgets('${wheel ? "wheel burst" : "drag"} at the real result edge requests just one more screen', (tester) async {
      final logic = await pumpRanklistFixture(tester,
          fixture: FixtureRanklistLogic(
            pageCount: 12,
            rowsOnPage: (type, page) => _rows(page, matches: page == 0 ? 5 : 0),
          ));
      await submitRankFilter(tester, 'Atlas');
      final controller = logic.state.scrollController;
      expect(controller.position.maxScrollExtent, greaterThan(0));
      // Reaching the bottom through layout or a programmatic jump is not a gesture.
      controller.jumpTo(controller.position.maxScrollExtent);
      await pumpRankFrames(tester);
      controller.jumpTo(0);
      await pumpRankFrames(tester);
      expect(logic.requests, [(RanklistType.day, 0)]);

      final cardTitle = rankLabel(1).hitTestable();
      expect(cardTitle, findsOneWidget);
      final point = tester.getCenter(cardTitle);
      Future<void> scrollWheel() async {
        await tester.sendEventToBinding(PointerScrollEvent(position: point, scrollDelta: const Offset(0, 1600), kind: PointerDeviceKind.mouse));
        await tester.pump(const Duration(milliseconds: 40));
      }

      if (wheel) {
        for (var i = 0; i < 16; i++) {
          await scrollWheel();
        }
      } else {
        await tester.dragFrom(point, const Offset(0, -1800));
      }
      await pumpRankFrames(tester);
      expect(logic.requests.map((r) => r.$2), [0, 1, 2, 3]);
      expect(logic.state.filterStatus, RanklistFilterStatus.awaitingScroll);
      await tester.pump(const Duration(seconds: 5));
      expect(logic.requests, hasLength(4));

      // A separate wheel action now consents to the next bounded round.
      await scrollWheel();
      await pumpRankFrames(tester);
      expect(logic.requests.map((r) => r.$2), [0, 1, 2, 3, 4, 5, 6]);
    }, variant: macOS);
  }

  testWidgets('Page Down in the result list can start one round per key press', (tester) async {
    final logic =
        await pumpRanklistFixture(tester, fixture: FixtureRanklistLogic(pageCount: 12, rowsOnPage: (_, page) => _rows(page, matches: page == 0 ? 5 : 0)));
    await submitRankFilter(tester, 'Atlas');
    expect(logic.requests.map((r) => r.$2), [0]);
    final position = logic.state.scrollController.position;
    position.jumpTo(position.maxScrollExtent);
    await pumpRankFrames(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await pumpRankFrames(tester);
    expect(logic.requests.map((r) => r.$2), [0], reason: 'The filter editor still has keyboard focus');
    position.jumpTo(0);
    await pumpRankFrames(tester);
    final gear = tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.settings_outlined));
    bool gearFocused() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<IconButton>() == gear;
    for (var i = 0; i < 20 && !gearFocused(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(gearFocused(), isTrue);
    expect(position.extentAfter, greaterThan(1));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.pageDown);
    await pumpRankFrames(tester);
    expect(position.extentAfter, greaterThan(1));
    expect(logic.requests.map((r) => r.$2), [0]);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.pageDown);
    await pumpRankFrames(tester);
    expect(logic.requests.map((r) => r.$2), [0, 1, 2, 3]);
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.pageDown);
      await pumpRankFrames(tester);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.pageDown);
    expect(position.extentBefore, greaterThan(0));
    expect(position.extentAfter, lessThanOrEqualTo(1));
    expect(logic.requests.map((r) => r.$2), [0, 1, 2, 3]);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await pumpRankFrames(tester);
    expect(logic.requests.map((r) => r.$2), [0, 1, 2, 3, 4, 5, 6]);
    await tester.pumpAndSettle();
  }, variant: macOS);

  testWidgets('a second screen stops as soon as its additional local matches fill it', (tester) async {
    final logic = await pumpRanklistFixture(tester,
        fixture: FixtureRanklistLogic(
          pageCount: 9,
          rowsOnPage: (type, page) => _rows(page, matches: 6),
        ));
    await submitRankFilter(tester, 'Atlas');
    await tester.dragFrom(tester.getCenter(find.byType(CustomScrollView).first), const Offset(0, -2400));
    await pumpRankFrames(tester);
    expect(logic.requests.map((r) => r.$2), [0, 1]);
    expect(logic.state.visibleGalleries, hasLength(12));
    expect(logic.state.filterStatus, RanklistFilterStatus.idle);
    await tester.pumpAndSettle();
  }, variant: macOS);

  testWidgets('an empty partial result can check the whole ranking, stop by keyboard, and finish from cache', (tester) async {
    final held = Completer<void>();
    CancelToken? pending;
    final logic = await pumpRanklistFixture(tester,
        fixture: FixtureRanklistLogic(
          pageCount: 8,
          rowsOnPage: (type, page) => _rows(page, matches: page == 5 ? 1 : 0),
          beforePage: (type, page, token) async {
            if (page == 6 && pending == null) {
              pending = token;
              await held.future;
            }
          },
        ));
    await submitRankFilter(tester, 'Atlas');
    expect(logic.requests.map((r) => r.$2), [0, 1, 2, 3]);
    expect(find.text('rankNoMatches'.tr), findsOneWidget);
    expect(find.text('rankNoMatchesComplete'.tr), findsNothing);
    expect(logic.state.scrollController.position.maxScrollExtent, 0);
    expect(find.textContaining('rankPartial'.tr), findsOneWidget);
    expect(find.textContaining('rankProgress'.trParams({'pages': '4/8', 'matches': '0'})), findsOneWidget);

    await tapRankControl(tester, find.text('rankCheckAll'.tr));
    expect(logic.requests.map((r) => r.$2), [0, 1, 2, 3, 4, 5, 6]);
    expect(rankLabel(251), findsOneWidget);
    expect(find.textContaining('rankScanning'.tr), findsOneWidget);
    await _activateByTab(tester, find.widgetWithText(TextButton, 'rankStopScan'.tr));
    expect(pending!.isCancelled, isTrue);
    held.complete();
    await pumpRankFrames(tester);
    expect(logic.state.scannedPageCount, 6);
    expect(find.textContaining('rankStopped'.tr), findsOneWidget);
    expect(rankLabel(251), findsOneWidget);

    await tapRankControl(tester, find.text('rankCheckAll'.tr));
    expect(logic.requests.map((r) => r.$2), [0, 1, 2, 3, 4, 5, 6, 6, 7]);
    expect(find.textContaining('rankComplete'.tr), findsOneWidget);
    expect(find.textContaining('rankProgress'.trParams({'pages': '8/8', 'matches': '1'})), findsOneWidget);
    expect(find.text('rankCheckAll'.tr), findsNothing);
    expect(find.text('rankStopScan'.tr), findsNothing);
  }, variant: macOS);

  testWidgets('local countdown keeps the displayed card and requires a click after a site cooldown', (tester) async {
    final now = tester.binding.clock.now;
    final start = now();
    var throttled = false;
    final logic = await pumpRanklistFixture(tester,
        fixture: FixtureRanklistLogic(
          pageCount: 3,
          gate: RanklistRequestGate(now: now, elapsed: () => now().difference(start)),
          now: now,
          rowsOnPage: (type, page) => _rows(page, matches: 1),
          beforePage: (type, page, token) async {
            if (page == 1 && !throttled) {
              throttled = true;
              final options = RequestOptions(path: '/toplist.php');
              throw DioException.badResponse(
                  statusCode: 429,
                  requestOptions: options,
                  response: Response(
                      requestOptions: options,
                      statusCode: 429,
                      headers: Headers.fromMap({
                        'retry-after': ['8']
                      })));
            }
          },
        ));
    await submitRankFilter(tester, 'Atlas');
    expect(logic.requests.map((r) => r.$2), [0]);
    expect(logic.state.waitingForRanklistRequest, isTrue);
    final retained = tester.widget(rankCard('Atlas 1'));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget(rankCard('Atlas 1')), same(retained));
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(logic.requests.map((r) => r.$2), [0, 1]);
    expect(logic.state.filterStatus, RanklistFilterStatus.cooldown);
    expect(find.textContaining('rankCooldown'.trParams({'seconds': '8'})), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'rankRecheck'.tr), findsNothing);
    final button = find.widgetWithText(TextButton, 'rankCheckAll'.tr);
    expect(tester.widget<TextButton>(button).onPressed, isNull);
    await tester.pump(const Duration(seconds: 9));
    expect(logic.requests, hasLength(2));
    expect(tester.widget<TextButton>(button).onPressed, isNotNull);
    await tapRankControl(tester, button);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(logic.requests.map((r) => r.$2), [0, 1, 1, 2]);
    expect(find.textContaining('rankComplete'.tr), findsOneWidget);
    await tester.pumpAndSettle();
  }, variant: macOS);

  testWidgets('a smaller visible result area releases a waiting page without sending it', (tester) async {
    final now = tester.binding.clock.now;
    final start = now();
    final logic = await pumpRanklistFixture(tester,
        height: 900,
        fixture: FixtureRanklistLogic(
          pageCount: 8,
          rowsOnPage: (_, page) => _rows(page, matches: 1),
          gate: RanklistRequestGate(now: now, elapsed: () => now().difference(start)),
          now: now,
        ));
    await submitRankFilter(tester, 'Atlas');
    expect(logic.state.waitingForRanklistRequest, isTrue);
    tester.view.physicalSize = const Size(530, 320);
    await pumpRankFrames(tester);
    await tester.pump(const Duration(seconds: 6));
    expect(logic.state.filterStatus, RanklistFilterStatus.idle);
    expect(logic.requests.map((r) => r.$2), [0]);
    expect(rankLabel(1), findsOneWidget);
    await tester.pumpAndSettle();
  }, variant: macOS);

  for (final departure in ['desktop tab', 'narrow drawer', 'narrow bottom bar', 'left route', 'root route']) {
    testWidgets('leaving via $departure cancels the visible owner and returning keeps only delivered pages', (tester) async {
      final desktop = !departure.startsWith('narrow');
      final held = Completer<void>();
      CancelToken? pending;
      late int rankIndex;
      late DesktopLayoutPageLogic desktopLogic;
      late MobileLayoutPageV2Logic mobileLogic;
      final logic = await pumpRanklistFixture(
        tester,
        desktop: desktop,
        fixture: FixtureRanklistLogic(
          pageCount: 8,
          rowsOnPage: (type, page) => _rows(page, matches: 1),
          beforePage: (type, page, token) async {
            if (page == 1) {
              pending = token;
              await held.future;
            }
          },
        ),
        home: () {
          if (desktop) {
            desktopLogic = Get.put(DesktopLayoutPageLogic(), permanent: true);
            rankIndex = _isolateRankingTab(desktopLogic.state.icons);
            desktopLogic.state.selectedTabIndex = rankIndex;
            return Row(children: [
              Expanded(
                  child: Navigator(
                key: Get.nestedKey(left),
                observers: [GetObserver(null, leftRouting), RouteDepartureObserver()],
                onGenerateInitialRoutes: (_, __) =>
                    [MaterialPageRoute<void>(settings: const RouteSettings(name: Routes.desktopHome), builder: (_) => DesktopHomePage())],
              )),
              Expanded(
                  child: Navigator(
                key: Get.nestedKey(right),
                onGenerateRoute: (settings) =>
                    MaterialPageRoute<void>(settings: settings, builder: (_) => Scaffold(appBar: AppBar(), body: Text(settings.name!))),
              )),
            ]);
          }
          final home = MobileLayoutPageV2();
          mobileLogic = home.logic;
          rankIndex = _isolateRankingTab(mobileLogic.state.icons);
          mobileLogic.state.selectedDrawerTabIndex = rankIndex;
          // Build the real home tabs and bottom bar with unrelated services kept offline.
          return Builder(
              builder: (context) => Scaffold(
                    body: GetBuilder<MobileLayoutPageV2Logic>(
                      id: mobileLogic.bodyId,
                      builder: (_) => Offstage(offstage: mobileLogic.state.selectedNavigationIndex != 0, child: home.buildHomeBody()),
                    ),
                    bottomNavigationBar: home.buildBottomNavigationBar(context),
                  ));
        },
      );
      await submitRankFilter(tester, 'Atlas');
      expect(pending, isNotNull);
      expect(logic.requests.map((r) => r.$2), [0, 1]);
      if (desktop) {
        await tapRankControl(tester, rankCard('Atlas 1'));
        expect(find.text(Routes.details), findsOneWidget);
        expect(pending!.isCancelled, isFalse);
      }
      if (departure == 'desktop tab') {
        desktopLogic.handleTapTabBarButton(0);
      } else if (departure == 'narrow drawer') {
        mobileLogic.handleTapTabBarButtonByRouteName(Routes.dashboard);
      } else if (departure == 'narrow bottom bar') {
        await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byIcon(Icons.settings)).hitTestable());
      } else {
        final nav = departure == 'left route' ? Get.nestedKey(left)!.currentState! : Get.key.currentState!;
        nav.push<void>(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('Covering page'))));
      }
      expect(pending!.isCancelled, isTrue);
      await pumpRankFrames(tester);
      expect(logic.state.filterStatus, RanklistFilterStatus.paused);
      held.complete();
      if (departure == 'desktop tab') {
        desktopLogic.handleTapTabBarButton(rankIndex);
      } else if (departure == 'narrow drawer') {
        mobileLogic.handleTapTabBarButtonByRouteName(Routes.ranklist);
      } else if (departure == 'narrow bottom bar') {
        await tapRankControl(tester, find.byIcon(Icons.home));
      } else {
        (departure == 'left route' ? Get.nestedKey(left)!.currentState! : Get.key.currentState!).pop();
      }
      await pumpRankFrames(tester);
      await tester.pump(const Duration(seconds: 10));
      expect(logic.requests, hasLength(2));
      expect(logic.state.visibleGalleries.map(logic.state.rankOf), [1]);
      expect(find.textContaining('rankStopped'.tr), findsOneWidget);
      expect(Get.find<RanklistPageLogic>(), same(logic));
      await tester.pumpAndSettle();
    }, variant: macOS);
  }

  testWidgets('popping the ranking route leaves its permanent controller paused when reopened', (tester) async {
    final held = Completer<void>();
    CancelToken? pending;
    final logic = await pumpRanklistFixture(
      tester,
      fixture: FixtureRanklistLogic(
          pageCount: 7,
          rowsOnPage: (type, page) => _rows(page, matches: 1),
          beforePage: (_, page, token) async {
            if (page == 1) {
              pending = token;
              await held.future;
            }
          }),
      home: () => Scaffold(body: TextButton(onPressed: () => Get.toNamed(Routes.ranklist), child: const Text('Open ranking'))),
    );
    await tapRankControl(tester, find.text('Open ranking'));
    await submitRankFilter(tester, 'Atlas');
    expect(pending, isNotNull);
    await tapRankControl(tester, find.byType(BackButton));
    expect(pending!.isCancelled, isTrue);
    held.complete();
    await tapRankControl(tester, find.text('Open ranking'));
    await tester.pump(const Duration(seconds: 10));
    expect(Get.find<RanklistPageLogic>(), same(logic));
    expect(logic.requests.map((r) => r.$2), [0, 1]);
    expect(rankLabel(1), findsOneWidget);
    expect(find.textContaining('rankStopped'.tr), findsOneWidget);
    await tester.pumpAndSettle();
  }, variant: macOS);

  testWidgets('an unfiltered empty site page keeps manual next and jump available', (tester) async {
    final logic = await pumpRanklistFixture(tester,
        fixture: FixtureRanklistLogic(
          pageCount: 2,
          rowsOnPage: (_, page) => page == 0 ? [] : [(51, 'Atlas 51', 'english')],
        ));
    expect(find.text('rankCheckAll'.tr), findsNothing);
    expect(find.textContaining('rankPartial'.tr), findsNothing);
    expect(find.byTooltip('jumpPageTo'.tr), findsOneWidget);
    await tapRankControl(tester, find.text('rankNextPage'.tr));
    expect(rankLabel(51), findsOneWidget);
    expect(logic.requests.map((r) => r.$2), [0, 1]);
    await tester.pumpAndSettle();
  }, variant: macOS);

  testWidgets('loss of focus keeps the visible Mac window active, while hidden and paused cancel a scan', (tester) async {
    final held = Completer<void>();
    CancelToken? pending;
    final logic = await pumpRanklistFixture(tester,
        fixture: FixtureRanklistLogic(
          pageCount: 8,
          rowsOnPage: (type, page) => _rows(page, matches: 1),
          beforePage: (type, page, token) async {
            if (page == 1) {
              pending = token;
              await held.future;
            }
          },
        ));
    await submitRankFilter(tester, 'Atlas');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(pending!.isCancelled, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(pending!.isCancelled, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    held.complete();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpRankFrames(tester);
    await tester.pump(const Duration(seconds: 10));
    expect(logic.requests.map((r) => r.$2), [0, 1]);
    expect(find.textContaining('rankStopped'.tr), findsOneWidget);
    await tester.pumpAndSettle();
  }, variant: macOS);

  testWidgets('retiming a pending page updates its deadline, and backgrounding discards it before a shorter edit', (tester) async {
    final settings = RanklistSetting();
    final now = tester.binding.clock.now;
    final start = now();
    final gate = RanklistRequestGate(timing: settings.timing, now: now, elapsed: () => now().difference(start));
    final logic = await pumpRanklistFixture(tester,
        fixture: FixtureRanklistLogic(
          pageCount: 2,
          rowsOnPage: (type, page) => _rows(page, matches: 1),
          gate: gate,
          now: now,
        ));
    await submitRankFilter(tester, 'Atlas');
    expect(logic.requests.map((request) => request.$2), [0]);
    final initialDeadline = logic.state.ranklistRequestReadyAt!;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    settings.applyBeanConfig('{"requestIntervalMs":20000}');
    await tester.pump();
    expect(logic.state.ranklistRequestReadyAt, initialDeadline.add(const Duration(seconds: 15)));
    await tester.pump(const Duration(seconds: 1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    settings.applyBeanConfig('{"requestIntervalMs":500}');
    await tester.pump(const Duration(seconds: 30));
    expect(logic.state.waitingForRanklistRequest, isFalse);
    expect(logic.requests.map((request) => request.$2), [0]);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpRankFrames(tester);
    expect(logic.requests.map((request) => request.$2), [0]);
    await tapRankControl(tester, find.widgetWithText(TextButton, 'rankCheckAll'.tr));
    expect(logic.requests.map((request) => request.$2), [0, 1]);
    expect(logic.state.filterStatus, RanklistFilterStatus.complete);
    await tester.pumpAndSettle();
  }, variant: macOS);
}

List<FixtureRankRow> _rows(int page, {required int matches}) => List.generate(page == 0 ? 50 : matches.clamp(1, 50), (i) {
      final rank = page * 50 + i + 1;
      return (rank, i < matches ? 'Atlas $rank' : 'Sketch $rank', 'english');
    });

Future<void> _activateByTab(WidgetTester tester, Finder button) async {
  final target = tester.widget<TextButton>(button);
  for (int i = 0; i < 30; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    if (FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextButton>() == target) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpRankFrames(tester);
      return;
    }
  }
  fail('Could not reach the scan control with Tab');
}

// Keep the production rank tab and its visibility closure, replacing the other
// tabs with local placeholders to avoid initializing unrelated network services.
int _isolateRankingTab(List<TabBarIcon> icons) {
  final rank = icons.indexWhere((icon) => icon.name == TabBarIconNameEnum.ranklist);
  for (var i = 0; i < icons.length; i++) {
    final icon = icons[i];
    if (i == rank) {
      icon.shouldRender = true;
    } else {
      icons[i] = TabBarIcon(
          name: icon.name,
          routeName: icon.routeName,
          selectedIcon: icon.selectedIcon,
          unselectedIcon: icon.unselectedIcon,
          page: () => const SizedBox(),
          shouldRender: i == 0);
    }
  }
  return rank;
}
