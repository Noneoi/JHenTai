import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/ranklist_setting.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/ranklist_pages.dart';
import 'fixtures/ranklist_screen.dart';

void main() {
  for (final locale in const [Locale('en', 'US'), Locale('zh', 'CN'), Locale('zh', 'TW'), Locale('ko', 'KR'), Locale('ru', 'RU'), Locale('pt', 'BR')]) {
    _testTiming('both times can be edited at 320 px and double text size in $locale', (tester) async {
      final logic = await pumpRanklistFixture(tester,
          width: 320,
          height: 620,
          scale: 2,
          brightness: Brightness.dark,
          locale: locale,
          // The app provides Russian translations even when the enclosing Material route falls back to English.
          supportedLocales: locale.languageCode == 'ru' ? const [Locale('en', 'US')] : [locale]);
      await _open(tester);
      expect(Localizations.localeOf(tester.element(_dialog)), locale);
      expect(_text(tester, 0), '5');
      expect(_text(tester, 1), '300');
      final comma = ['ru', 'pt'].contains(locale.languageCode);
      final example = comma ? '0,5' : '0.5';
      final minimum = comma ? '0,001' : '0.001';
      expect(find.text('rankTimingHint'.trParams({'example': example})), findsOneWidget);
      expect(find.text('rankTimingInterval'.trParams({'time': '5 ${'rankSecondsUnit'.tr}'})), findsOneWidget);
      expect(find.text('rankTimingFallback'.trParams({'time': '5 ${'rankMinutesUnit'.tr}'})), findsOneWidget);
      expect(tester.widget<ChoiceChip>(_chip(5, 'rankSecondsUnit')).selected, isTrue);
      expect(tester.widget<ChoiceChip>(_chip(5, 'rankMinutesUnit')).selected, isTrue);
      await _enter(tester, 0, example);
      expect(find.text('500 ${'rankMillisecondsUnit'.tr}'), findsOneWidget);
      await _enter(tester, 1, comma ? '1.000' : '1,000');
      expect(find.text('rankTimingInvalid'.trParams({'min': minimum, 'max': '8640000000000'})), findsOneWidget);
      expect(tester.widget<FilledButton>(_saveButton).onPressed, isNull);
      await tester.tap(_saveButton);
      expect(ranklistSetting.timing.value, RanklistSetting.defaults);
      await _enter(tester, 1, comma ? '2,125' : '2.125');
      expect(find.text('2125 ${'rankMillisecondsUnit'.tr}'), findsOneWidget);
      await _save(tester);
      await _open(tester);
      expect(_text(tester, 0), example);
      expect(_text(tester, 1), comma ? '2,125' : '2.125');
      await tapRankControl(tester, find.text('rankRestoreTiming'.tr));
      expect(_text(tester, 0), '5');
      expect(_text(tester, 1), '300');
      await tapRankControl(tester, find.widgetWithText(TextButton, 'cancel'.tr));
      expect(ranklistSetting.timing.value, (requestInterval: const Duration(milliseconds: 500), fallbackCooldown: const Duration(milliseconds: 2125)));
      expect(logic.requests.map((r) => r.$2), [0]);
      expect(tester.takeException(), isNull);
    });
  }

  _testTiming('keyboard entry, cancelled edits, validation and a database reopen preserve the ranking and the saved pair', (tester) async {
    final logic = await pumpRanklistFixture(tester, width: 900, desktop: true);
    final filter = find.byType(TextField);
    await tester.enterText(filter, 'unfinished filter');
    await _openByKeyboard(tester);
    await tapRankControl(tester, _chip(10, 'rankSecondsUnit'));
    await tapRankControl(tester, _chip(15, 'rankMinutesUnit'));
    expect(_text(tester, 0), '10');
    expect(_text(tester, 1), '900');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpRankFrames(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.ranklistSetting)), isNull);
    expect(tester.widget<TextField>(filter).controller!.text, 'unfinished filter');
    await _open(tester);
    await _enter(tester, 0, '0.001');
    for (final invalid in ['0', '-1', '1e3', '0.0001', '8640000000000.001', '1,234.567']) {
      await _enter(tester, 1, invalid);
      expect(tester.widget<FilledButton>(_saveButton).onPressed, isNull, reason: invalid);
    }
    expect(await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.ranklistSetting)), isNull);
    await _enter(tester, 1, '8640000000000');
    await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = ON'));
    await tester.tap(_saveButton);
    await pumpUntil(tester, () => find.text('saveFailed'.tr).evaluate().isNotEmpty);
    expect(ranklistSetting.timing.value, RanklistSetting.defaults);
    expect(_text(tester, 1), '8640000000000');
    await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = OFF'));
    await _save(tester);
    await pumpOperation(tester, appDb.close());
    appDb = AppDb();
    ranklistSetting.applyBeanConfig('{}');
    await pumpOperation(tester, ranklistSetting.initBean());
    final record = await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.ranklistSetting));
    expect(jsonDecode(record!), {'requestIntervalMs': 1, 'fallbackCooldownMs': RanklistSetting.maxMilliseconds});
    await _open(tester);
    expect(_text(tester, 0), '0.001');
    expect(_text(tester, 1), '8640000000000');
    await _enter(tester, 0, '0.0009');
    expect(tester.widget<FilledButton>(_saveButton).onPressed, isNull);
    await tester.tap(_saveButton);
    expect(await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.ranklistSetting)), record);
    expect(ranklistSetting.timing.value.requestInterval, const Duration(milliseconds: 1));
    await tapRankControl(tester, find.text('rankRestoreTiming'.tr));
    await _save(tester);
    expect(ranklistSetting.timing.value, RanklistSetting.defaults);
    expect(logic.requests.map((r) => r.$2), [0]);
    expect(tester.widget<TextField>(filter).controller!.text, 'unfinished filter');
  });

  _testTiming('saving longer and shorter intervals retimes the same pending page from its original completion', (tester) async {
    final now = tester.binding.clock.now;
    final start = now();
    final sent = <DateTime>[];
    final logic = await pumpRanklistFixture(tester,
        fixture: FixtureRanklistLogic(
          pageCount: 2,
          now: now,
          gate: RanklistRequestGate(timing: ranklistSetting.timing, now: now, elapsed: () => now().difference(start)),
          beforePage: (_, __, ___) async => sent.add(now()),
        ));
    await submitRankFilter(tester, 'Coastal Sketch 49');
    final retained = logic.state.visibleGalleries.single;
    expect(logic.state.ranklistRequestReadyAt, sent.first.add(const Duration(seconds: 5)));
    await _open(tester);
    await tapRankControl(tester, _chip(10, 'rankSecondsUnit'));
    await _save(tester);
    expect(logic.state.ranklistRequestReadyAt, sent.first.add(const Duration(seconds: 10)));
    await _open(tester);
    await _enter(tester, 0, '6.125');
    await _save(tester);
    final deadline = sent.first.add(const Duration(milliseconds: 6125));
    expect(logic.state.ranklistRequestReadyAt, deadline);
    expect(logic.state.visibleGalleries.single, same(retained));
    expect(find.byType(InputChip), findsOneWidget);
    await tester.pump(deadline.difference(now()) - const Duration(milliseconds: 1));
    expect(logic.requests.map((r) => r.$2), [0]);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(sent, [sent.first, deadline]);
    expect(logic.state.filterStatus, RanklistFilterStatus.complete);
    await tapRankControl(tester, find.text('rankClearFilters'.tr));
    await submitRankFilter(tester, 'River Atlas');
    expect(rankLabel(51), findsOneWidget);
    expect(rankLabel(52), findsOneWidget);
    await _open(tester);
    await _enter(tester, 0, '0.5');
    await _save(tester);
    await tapRankControl(tester, rankCard('River Atlas'));
    expect(find.text('Fixture details #51'), findsOneWidget);
    await tapRankControl(tester, find.byType(BackButton));
    expect(rankLabel(51), findsOneWidget);
    expect(logic.requests.map((r) => r.$2), [0, 1]);
  });

  for (final siteSeconds in [20, null]) {
    _testTiming('editing a cooldown preserves its deadline and requires a manual retry (Retry-After $siteSeconds)', (tester) async {
      final now = tester.binding.clock.now;
      final start = now();
      final sent = <DateTime>[];
      final logic = await pumpRanklistFixture(tester,
          locale: const Locale('pt', 'BR'),
          fixture: FixtureRanklistLogic(
            now: now,
            gate: RanklistRequestGate(timing: ranklistSetting.timing, now: now, elapsed: () => now().difference(start)),
            beforePage: (_, page, __) async {
              sent.add(now());
              if (page == 1 && sent.length == 2) {
                final options = RequestOptions(path: '/toplist.php');
                final headers = Headers();
                if (siteSeconds != null) {
                  headers.set('retry-after', '$siteSeconds');
                }
                throw DioException.badResponse(
                    statusCode: 429, requestOptions: options, response: Response(requestOptions: options, statusCode: 429, headers: headers));
              }
            },
          ));
      await _open(tester);
      await _enter(tester, 0, '0,5');
      await _enter(tester, 1, '12,125');
      await _save(tester);
      await submitRankFilter(tester, 'Coastal Sketch 49');
      final until = sent[1].add(siteSeconds == null ? const Duration(milliseconds: 12125) : Duration(seconds: siteSeconds));
      expect(logic.ranklistCooldownUntil, until);
      final resume = find.widgetWithText(TextButton, 'rankCheckAll'.tr);
      expect(tester.widget<TextButton>(resume).onPressed, isNull);
      await _open(tester);
      await _enter(tester, 1, '0,001');
      await _save(tester);
      expect(logic.ranklistCooldownUntil, until);
      expect(tester.widget<TextButton>(resume).onPressed, isNull);
      expect(rankLabel(49), findsOneWidget);
      await tester.pump(until.difference(now()) + const Duration(seconds: 1));
      expect(logic.requests.map((r) => r.$2), [0, 1]);
      await tester.tap(resume);
      await tester.pump();
      expect(logic.requests.map((r) => r.$2), [0, 1, 1]);
      await tester.pump(const Duration(milliseconds: 499));
      expect(sent, hasLength(3));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(sent[3].difference(sent[2]), const Duration(milliseconds: 500));
      expect(logic.requests.map((r) => r.$2), [0, 1, 1, 2]);
      expect(logic.state.filterStatus, RanklistFilterStatus.complete);
    });
  }

  _testTiming('backgrounding with the editor open cancels the wait and returning offers a manual continuation', (tester) async {
    final now = tester.binding.clock.now;
    final start = now();
    final logic = await pumpRanklistFixture(tester,
        fixture: FixtureRanklistLogic(
          pageCount: 2,
          now: now,
          gate: RanklistRequestGate(timing: ranklistSetting.timing, now: now, elapsed: () => now().difference(start)),
        ));
    await submitRankFilter(tester, 'Coastal Sketch 49');
    expect(logic.state.waitingForRanklistRequest, isTrue);
    await _open(tester);
    await _enter(tester, 0, '0.001');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 10));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _save(tester);
    await tester.pump(const Duration(seconds: 10));
    expect(logic.requests.map((r) => r.$2), [0]);
    expect(find.textContaining('rankStopped'.tr), findsOneWidget);
    expect(rankLabel(49), findsOneWidget);
    await tapRankControl(tester, find.widgetWithText(TextButton, 'rankCheckAll'.tr));
    expect(logic.requests.map((r) => r.$2), [0, 1]);
    expect(logic.state.filterStatus, RanklistFilterStatus.complete);
  });
}

Finder get _gear => find.byTooltip('rankTimingTitle'.tr);
Finder get _dialog => find.byType(AlertDialog);
Finder get _saveButton => find.descendant(of: _dialog, matching: find.byType(FilledButton));
Finder _field(int index) => find.descendant(of: _dialog, matching: find.byType(TextField)).at(index);
Finder _chip(int number, String unitKey) => find.widgetWithText(ChoiceChip, '$number ${unitKey.tr}');
String _text(WidgetTester tester, int index) => tester.widget<TextField>(_field(index)).controller!.text;

Future<void> _open(WidgetTester tester) async {
  await tapRankControl(tester, _gear);
  expect(find.text('rankTimingTitle'.tr), findsOneWidget);
}

Future<void> _openByKeyboard(WidgetTester tester) async {
  final gear = tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.settings_outlined));
  for (int i = 0; i < 20; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    if (FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<IconButton>() == gear) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpRankFrames(tester);
      expect(_dialog, findsOneWidget);
      return;
    }
  }
  fail('The timing gear was unreachable with Tab');
}

Future<void> _enter(WidgetTester tester, int index, String text) async {
  await tester.ensureVisible(_field(index));
  await tester.enterText(_field(index), text);
  await tester.pump();
}

Future<void> _save(WidgetTester tester) async {
  expect(tester.widget<FilledButton>(_saveButton).onPressed, isNotNull);
  await tester.tap(_saveButton);
  await pumpUntil(tester, () => _dialog.evaluate().isEmpty);
}

// Use the same SQLite settings row and notifier as the app, with an isolated file per case.
void _testTiming(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    final root = Directory.systemTemp.createTempSync('jhentai-ranklist-editor-');
    final previousDb = appDb;
    final previousPaths = pathService;
    final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    final previousTiming = ranklistSetting.toConfigString();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    appDb = AppDb();
    ranklistSetting.applyBeanConfig('{}');
    try {
      await body(tester);
    } finally {
      await pumpOperation(tester, appDb.close());
      appDb = previousDb;
      pathService = previousPaths;
      ranklistSetting.applyBeanConfig(previousTiming);
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
      root.deleteSync(recursive: true);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
