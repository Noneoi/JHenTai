import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart' show createProxyHttpClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/ranklist_cooldown_store.dart';
import 'package:jhentai/src/network/ranklist_http_adapter.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/ranklist_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:system_network_proxy_platform_interface/system_network_proxy_platform_interface.dart';

import 'fixtures/ranklist_pages.dart';

const _initialTiming = (requestInterval: Duration(milliseconds: 1), fallbackCooldown: Duration(milliseconds: 12125));
final _epoch = DateTime.utc(2026, 11, 29, 12);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _TestLog testLog;
  setUp(() async {
    final root = await Directory.systemTemp.createTemp('ranklist-cooldown-');
    final oldDb = appDb;
    final oldPaths = pathService;
    final oldLog = log;
    final oldWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    log = testLog = _TestLog();
    appDb = AppDb();
    addTearDown(() async {
      await appDb.close();
      appDb = oldDb;
      pathService = oldPaths;
      log = oldLog;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = oldWarning;
      await root.delete(recursive: true);
    });
  });

  test('a network change can recover a legacy deadline with one verified page after restart', () async {
    final until = DateTime.now().toUtc().add(const Duration(seconds: 62660));
    await localConfigService.write(configKey: ConfigEnum.ranklistCooldown, value: until.microsecondsSinceEpoch.toString());
    await _reopenDatabase();
    addTearDown(await _prepareApp());
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final pages = <int>[];
    server.listen((request) async {
      pages.add(int.parse(request.uri.queryParameters['p']!));
      request.response.write(fixtureRanklistHtml(RanklistType.day, 0, 3, [(1, 'Atlas Map', 'english')]));
      await request.response.close();
    });
    final proxy = _RanklistLoopback(server.port);
    addTearDown(proxy.close);
    await HttpOverrides.runWithHttpOverrides(() async {
      final ranking = RanklistPageLogic();
      final owner = Object();
      await ranking.onInit();
      try {
        ranking.setRanklistVisibility(owner, visible: true);
        await _waitFor(() => ranking.state.filterStatus == RanklistFilterStatus.cooldown);
        expect(ranking.ranklistCooldownUntil, until);
        await DashboardPageLogic().loadRanklist();
        expect(pages, isEmpty);
        await ranking.handleRefresh();
        expect(pages, isEmpty);
        expect(ranking.canRecheckRanklist, isTrue);
        ranking.addFilter('Missing');
        ranking.reportRanklistViewport(owner, minimumMatches: 10, revision: ranking.state.filterRevision);
        await Future.wait([ranking.recheckRanklist(owner), ranking.recheckRanklist(owner)]);
        expect(pages, [0]);
        expect(ranking.state.scannedPageCount, 1);
        expect(ranking.ranklistCooldownUntil, isNull);
        expect(await RanklistCooldownStore(appDb).read(), isNull);
      } finally {
        ranking.onClose();
      }
    }, proxy);
  });

  for (final scenario in ['invalid HTML', 'wrong period', 'IP warning', '429', 'Retry-After', 'network error', 'cancelled']) {
    test('one rejected network recheck preserves the legacy wait after $scenario', () async {
      final until = DateTime.now().toUtc().add(const Duration(seconds: 62660));
      final store = RanklistCooldownStore(appDb);
      await store.extend(until);
      addTearDown(await _prepareApp());
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final pending = Completer<void>();
      addTearDown(() {
        if (!pending.isCompleted) {
          pending.complete();
        }
      });
      var requests = 0;
      server.listen((request) async {
        requests++;
        final response = request.response;
        if (scenario == 'network error') {
          (await response.detachSocket(writeHeaders: false)).destroy();
          return;
        }
        if (scenario == 'cancelled') {
          await pending.future;
        }
        if (scenario == '429') {
          response.statusCode = 429;
        }
        if (scenario == 'Retry-After') {
          response.headers.set(HttpHeaders.retryAfterHeader, '300');
        }
        response.write(switch (scenario) {
          'invalid HTML' => '<title>Sign in</title>',
          'IP warning' => 'Your IP address is temporarily banned. Try again in 1 hour.',
          'wrong period' => fixtureRanklistHtml(RanklistType.month, 0, 2, [(1, 'Atlas', '')]),
          _ => fixtureRanklistHtml(RanklistType.day, 0, 2, [(1, 'Atlas', '')]),
        });
        await response.close();
      });
      final proxy = _RanklistLoopback(server.port);
      addTearDown(proxy.close);
      await HttpOverrides.runWithHttpOverrides(() async {
        final ranking = RanklistPageLogic();
        final owner = Object();
        await ranking.onInit();
        try {
          ranking.setRanklistVisibility(owner, visible: true);
          await _waitFor(() => ranking.state.filterStatus == RanklistFilterStatus.cooldown);
          final check = ranking.recheckRanklist(owner);
          if (scenario == 'cancelled') {
            await _waitFor(() => requests == 1);
            await DashboardPageLogic().loadRanklist();
            ranking.setRanklistVisibility(owner, visible: false);
            pending.complete();
          }
          await check;
          expect(ranking.canRecheckRanklist, isFalse);
          await ranking.recheckRanklist(owner);
          expect(requests, 1);
          expect(ranking.state.scannedPageCount, 0);
          expect(ranking.ranklistCooldownUntil, until);
          expect(await store.read(), until);
          final reopened = RanklistRequestGate(cooldownStore: store);
          await reopened.restoreCooldown();
          final siteLimit = scenario == '429' || scenario == 'Retry-After';
          expect(reopened.canRecheckNetwork, !siteLimit);
          expect(reopened.activeSiteDeadline != null, siteLimit);
          if (siteLimit) {
            await expectLater(
              reopened.request<String>(
                cancelToken: CancelToken(),
                validateNetworkRecheck: (_) async {},
                send: () async => fail('site limit bypassed'),
              ),
              throwsA(_cooldownAt(until)),
            );
          }
        } finally {
          ranking.onClose();
        }
      }, proxy);
    });
  }

  test('a shorter site wait blocks a legacy recheck until expiry, including after restart', () async {
    final store = RanklistCooldownStore(appDb);
    var elapsed = Duration.zero;
    final gate = RanklistRequestGate(cooldownStore: store, now: () => _epoch.add(elapsed), elapsed: () => elapsed);
    final until = _epoch.add(const Duration(seconds: 62660));
    await store.extend(until);
    await gate.restoreCooldown();
    final site = _epoch.add(const Duration(minutes: 1));
    await store.extend(site, siteLimit: true);
    var sends = 0;
    Future<void> check() => gate.request<String>(
          cancelToken: CancelToken(),
          send: () async {
            sends++;
            return Response(requestOptions: RequestOptions(path: '/toplist.php'), statusCode: 200);
          },
          validateNetworkRecheck: (_) async {},
        );

    await expectLater(check(), throwsA(_cooldownAt(until)));
    expect(sends, 0);
    expect(gate.activeSiteDeadline, site);
    expect(gate.canRecheckNetwork, isFalse);
    elapsed = const Duration(minutes: 1);
    expect(gate.canRecheckNetwork, isTrue);
    await check();
    expect(sends, 1);
    await _reopenDatabase();
    expect(await RanklistCooldownStore(appDb).read(), isNull);
  });

  for (final site in [true, false]) {
    test('an independent shorter ${site ? "site" : "IP"} deadline survives a verified recheck', () async {
      final store = RanklistCooldownStore(appDb);
      final otherDb = AppDb();
      addTearDown(otherDb.close);
      final other = RanklistCooldownStore(otherDb);
      final until = _epoch.add(const Duration(hours: 1));
      final shorter = _epoch.add(const Duration(minutes: 1));
      await store.extend(until);
      final gate = RanklistRequestGate(cooldownStore: store, now: () => _epoch);
      await gate.restoreCooldown();
      await expectLater(
        gate.request<String>(
          cancelToken: CancelToken(),
          send: () async => Response(requestOptions: RequestOptions(path: '/toplist.php'), statusCode: 200),
          validateNetworkRecheck: (_) => other.extend(shorter, siteLimit: site),
        ),
        throwsStateError,
      );
      expect(await store.read(), until);
      expect(gate.cooldownUntil, until);
      expect(gate.activeSiteDeadline, site ? shorter : null);
    });
  }

  for (final (label, status, retry, body, delay) in [
    ('the later of two Retry-After values', 429, ['2', HttpDate.format(_epoch.add(const Duration(seconds: 871)))], '', const Duration(seconds: 871)),
    ('a 503 shorter than the configured fallback', 503, ['3'], '', const Duration(seconds: 3)),
    (
      'a ban in the body longer than the header',
      429,
      ['2'],
      'Your IP address is temporarily banned. Try again in 40 seconds.',
      const Duration(seconds: 40)
    ),
    (
      'a header longer than the ban in the body',
      429,
      ['8'],
      'Your IP address is temporarily banned. Try again in 3 seconds.',
      const Duration(seconds: 8)
    ),
    (
      'a body deadline shorter than the provisional 429 fallback',
      429,
      <String>[],
      'Your IP address is temporarily banned. Try again in 3 seconds.',
      const Duration(seconds: 3)
    ),
    (
      'a body deadline shorter than the provisional 503 fallback',
      503,
      ['invalid'],
      'Your IP address is temporarily banned. Try again in 3 seconds.',
      const Duration(seconds: 3)
    ),
    (
      'a body deadline longer than the provisional 429 fallback',
      429,
      <String>[],
      'Your IP address is temporarily banned. Try again in 40 seconds.',
      const Duration(seconds: 40)
    ),
    (
      'a body deadline longer than the provisional 503 fallback',
      503,
      ['invalid'],
      'Your IP address is temporarily banned. Try again in 40 seconds.',
      const Duration(seconds: 40)
    ),
    (
      'a 200 with a deadline only in the body',
      200,
      <String>[],
      'Your IP address is temporarily banned. Try again in 3 seconds.',
      const Duration(seconds: 3)
    ),
    (
      'a 503 without a Retry-After header with a deadline only in the body',
      503,
      <String>[],
      'Your IP address is temporarily banned. Try again in 3 seconds.',
      const Duration(seconds: 3)
    ),
    (
      'the fallback when the body expiry is no longer in the future',
      429,
      <String>[],
      'Your IP address is temporarily banned. Try again in 0 seconds.',
      _initialTiming.fallbackCooldown
    ),
    ('the originally configured fallback', 429, <String>[], '', _initialTiming.fallbackCooldown),
  ]) {
    test('persists $label across a new file connection and timing changes', () async {
      final prefs = RanklistSetting();
      await prefs.saveTiming(_initialTiming);
      final store = RanklistCooldownStore(appDb);
      var elapsed = Duration.zero;
      final gate = RanklistRequestGate(timing: prefs.timing, cooldownStore: store, now: () => _epoch.add(elapsed), elapsed: () => elapsed);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      server.listen((request) async {
        if (++requests == 1) {
          request.response.statusCode = status;
          request.response.headers.noFolding(HttpHeaders.retryAfterHeader);
          for (final value in retry) {
            request.response.headers.add(HttpHeaders.retryAfterHeader, value);
          }
          request.response.write(body);
        }
        await request.response.close();
      });
      final dio = _localDio(gate);
      addTearDown(() => dio.close(force: true));
      final url = 'http://127.0.0.1:${server.port}/toplist.php';
      final deadline = _epoch.add(delay);

      await expectLater(_get(gate, dio, url), throwsA(_cooldownAt(deadline)));
      expect(await store.read(), deadline);
      await prefs.saveTiming((requestInterval: const Duration(milliseconds: 1), fallbackCooldown: const Duration(milliseconds: 1)));
      await prefs.saveTiming(RanklistSetting.defaults);
      await expectLater(_get(gate, dio, url, explicit: true), throwsA(_cooldownAt(deadline)));
      expect(requests, 1);

      await _reopenDatabase();
      final reopenedPrefs = RanklistSetting();
      await reopenedPrefs.initBean();
      expect(reopenedPrefs.timing.value, RanklistSetting.defaults);
      final reopenedStore = RanklistCooldownStore(appDb);
      final reopened = RanklistRequestGate(
        timing: reopenedPrefs.timing,
        cooldownStore: reopenedStore,
        now: () => _epoch.add(elapsed),
        elapsed: () => elapsed,
      );
      await reopened.restoreCooldown();
      expect(reopened.cooldownUntil, deadline);
      expect(reopened.canRecheckNetwork, status != 429 && retry.isEmpty && body.startsWith('Your IP'));
      final reopenedDio = _localDio(reopened);
      addTearDown(() => reopenedDio.close(force: true));
      elapsed = delay - const Duration(milliseconds: 1);
      await expectLater(_get(reopened, reopenedDio, url, explicit: true), throwsA(_cooldownAt(deadline)));
      elapsed = delay;
      await expectLater(_get(reopened, reopenedDio, url), throwsA(_cooldownAt(deadline)));
      expect(requests, 1);
      expect((await _get(reopened, reopenedDio, url, explicit: true)).statusCode, 200);
      expect(requests, 2);
      expect(await reopenedStore.read(), isNull);
    });
  }

  test('keeps the latest valid UTC value against stale writes and acknowledgements', () async {
    final first = RanklistCooldownStore(appDb);
    final secondDb = AppDb();
    addTearDown(secondDb.close);
    final second = RanklistCooldownStore(secondDb);
    expect(await first.read(), isNull);
    for (final bad in ['broken', '999999999999999999999', '8640000000000000001']) {
      await localConfigService.write(configKey: ConfigEnum.ranklistCooldown, value: bad);
      expect(await first.read(), isNull);
      await second.extend(_epoch);
      expect(await first.read(), _epoch);
    }
    final later = _epoch.add(const Duration(milliseconds: 123));
    await second.extend(later);
    await first.extend(_epoch);
    await first.acknowledge(_epoch);
    expect(await first.read(), later);
    expect(await localConfigService.read(configKey: ConfigEnum.ranklistSetting), isNull);
  });

  test('resolving one fallback never deletes another response with the same deadline', () async {
    final store = RanklistCooldownStore(appDb);
    final secondDb = AppDb();
    addTearDown(secondDb.close);
    final other = RanklistCooldownStore(secondDb);
    final fallback = _epoch.add(_initialTiming.fallbackCooldown);
    final shorter = _epoch.add(const Duration(seconds: 3));
    final later = _epoch.add(const Duration(seconds: 8));
    await store.extend(fallback, provisionalId: 'first-response');
    await other.extend(fallback, provisionalId: 'second-response');
    expect(await store.resolveProvisional('first-response', shorter), fallback);
    await store.acknowledge(shorter);
    expect(await store.read(), fallback);
    expect(await other.resolveProvisional('second-response', later), later);
    expect(await store.resolveProvisional('first-response', shorter), later);
    await store.acknowledge(shorter);
    expect(await other.read(), later);
  });

  for (final independentSeconds in [2, 7]) {
    test('body correction respects a $independentSeconds second deadline written by another connection', () async {
      const bodyDelay = Duration(seconds: 3);
      const normalInterval = Duration(seconds: 10);
      final independent = _epoch.add(Duration(seconds: independentSeconds));
      final deadline = _epoch.add(independentSeconds > bodyDelay.inSeconds ? Duration(seconds: independentSeconds) : bodyDelay);
      final prefs = RanklistSetting();
      await prefs.saveTiming((requestInterval: normalInterval, fallbackCooldown: _initialTiming.fallbackCooldown));
      final store = RanklistCooldownStore(appDb);
      final otherDb = AppDb();
      addTearDown(otherDb.close);
      final other = RanklistCooldownStore(otherDb);
      var elapsed = Duration.zero;
      final gate = RanklistRequestGate(timing: prefs.timing, cooldownStore: store, now: () => _epoch.add(elapsed), elapsed: () => elapsed);
      final headersSeen = Completer<void>();
      final releaseBody = Completer<void>();
      final dio = _localDio(gate, afterHeaders: (status) {
        if (status == 429) {
          headersSeen.complete();
        }
      });
      addTearDown(() => dio.close(force: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      addTearDown(() {
        if (!releaseBody.isCompleted) {
          releaseBody.complete();
        }
      });
      var requests = 0;
      server.listen((request) async {
        if (++requests == 1) {
          await _sendPartial(
            request.response,
            status: 429,
            until: releaseBody.future,
            body: 'Your IP address is temporarily banned. Try again in 3 seconds.',
          );
        } else {
          await request.response.close();
        }
      });
      final url = 'http://127.0.0.1:${server.port}/toplist.php';
      final completed = expectLater(_get(gate, dio, url), throwsA(_cooldownAt(deadline)));
      await headersSeen.future;
      final fallback = _epoch.add(_initialTiming.fallbackCooldown);
      expect(gate.cooldownUntil, fallback);
      await gate.finishCooldownWrites();
      expect(await other.read(), fallback);
      await other.extend(independent);
      await prefs.saveTiming((requestInterval: normalInterval, fallbackCooldown: const Duration(milliseconds: 1)));
      await expectLater(_get(gate, dio, url, explicit: true), throwsA(_cooldownAt(fallback)));
      releaseBody.complete();
      await completed;
      expect(gate.cooldownUntil, deadline);
      expect(await other.read(), deadline);

      elapsed = deadline.difference(_epoch) - const Duration(milliseconds: 1);
      await expectLater(_get(gate, dio, url, explicit: true), throwsA(_cooldownAt(deadline)));
      elapsed += const Duration(milliseconds: 1);
      await expectLater(_get(gate, dio, url), throwsA(_cooldownAt(deadline)));
      final waits = <DateTime>[];
      final continuation = _get(gate, dio, url, explicit: true, onWaitChanged: (waiting, until) {
        if (waiting && until != null) {
          waits.add(until);
        }
      });
      await _waitFor(() => waits.isNotEmpty);
      expect(waits, [_epoch.add(normalInterval)]);
      expect(requests, 1);
      elapsed = normalInterval;
      await prefs.saveTiming(_initialTiming); // Notify the pacing wait at the advanced clock.
      expect((await continuation).statusCode, 200);
      expect(requests, 2);
      expect(await other.read(), isNull);
    });
  }

  test('an explicit resume observes a newer independent deadline before starting transport', () async {
    final store = RanklistCooldownStore(appDb);
    var elapsed = Duration.zero;
    final gate = RanklistRequestGate(cooldownStore: store, now: () => _epoch.add(elapsed), elapsed: () => elapsed);
    const initialDelay = Duration(seconds: 2);
    await store.extend(_epoch.add(initialDelay), provisionalId: 'cancelled-response');
    await gate.restoreCooldown();
    final otherDb = AppDb();
    addTearDown(otherDb.close);
    final independent = _epoch.add(const Duration(seconds: 8));
    await RanklistCooldownStore(otherDb).extend(independent);
    elapsed = initialDelay;
    await expectLater(
      gate.request<String>(
        cancelToken: CancelToken(),
        allowAfterCooldown: true,
        send: () async => throw StateError('transport started before the independently persisted deadline'),
      ),
      throwsA(_cooldownAt(independent)),
    );
    expect(await store.read(), independent);
  });

  test('received 503 headers still stop GETs when the database rejects writes and the body is cancelled', () async {
    final store = RanklistCooldownStore(appDb);
    await store.read(); // Set up the file before making this connection read-only.
    await appDb.customStatement('PRAGMA query_only = ON');
    final deadline = _epoch.add(const Duration(seconds: 1));
    final settings = ValueNotifier<RanklistTiming>((requestInterval: const Duration(seconds: 2), fallbackCooldown: _initialTiming.fallbackCooldown));
    addTearDown(settings.dispose);
    var elapsed = Duration.zero;
    final gate = RanklistRequestGate(timing: settings, cooldownStore: store, now: () => _epoch.add(elapsed), elapsed: () => elapsed);
    final parsed = Completer<void>();
    final dio = _localDio(gate, afterHeaders: (status) {
      if (status == 503) {
        parsed.complete();
      }
    });
    addTearDown(() => dio.close(force: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final untilTestEnds = Completer<void>();
    addTearDown(untilTestEnds.complete);
    var requests = 0;
    server.listen((request) async {
      if (++requests == 1) {
        await _sendPartial(request.response, status: 503, retryAfter: '1', until: untilTestEnds.future);
      } else {
        await request.response.close();
      }
    });
    final url = 'http://127.0.0.1:${server.port}/toplist.php';
    final token = CancelToken();
    final response = expectLater(
      _get(gate, dio, url, token: token),
      throwsA(isA<DioException>().having((error) => error.type, 'type', DioExceptionType.cancel)),
    );
    await parsed.future;
    expect(gate.cooldownUntil, deadline);
    token.cancel();
    await expectLater(_get(gate, dio, url, explicit: true), throwsA(_cooldownAt(deadline)));
    await response;
    expect(await store.read(), isNull);
    expect(testLog.errors, contains('Could not persist the ranklist cooldown'));

    elapsed = const Duration(seconds: 1);
    await expectLater(_get(gate, dio, url), throwsA(_cooldownAt(deadline)));
    final waits = <DateTime>[];
    final continuation = _get(gate, dio, url, explicit: true, onWaitChanged: (waiting, until) {
      if (waiting && until != null) {
        waits.add(until);
      }
    });
    await _waitFor(() => waits.isNotEmpty);
    expect(waits, [_epoch.add(const Duration(seconds: 2))]);
    expect(requests, 1);
    elapsed = const Duration(seconds: 2);
    settings.value = _initialTiming; // Wake the waiting caller at the advanced clock.
    expect((await continuation).statusCode, 200);
    expect(requests, 2);
  });

  for (final (label, status, retryAfter, stop) in [
    ('stopping an unfinished 429 with a valid date', 429, 'date', true),
    ('stopping an unfinished 429 without Retry-After', 429, null, true),
    ('hiding during an unfinished 503 with invalid Retry-After', 503, 'invalid', false),
  ]) {
    test('$label protects both production entries after reopening', () async {
      final restoreApp = await _prepareApp();
      addTearDown(restoreApp);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final keepBodyOpen = Completer<void>();
      addTearDown(() {
        if (!keepBodyOpen.isCompleted) {
          keepBodyOpen.complete();
        }
      });
      final headerDeadline = retryAfter == 'date' ? HttpDate.parse(HttpDate.format(DateTime.now().toUtc().add(const Duration(seconds: 871)))) : null;
      late DateTime sentHeadersAt;
      late DateTime until;
      final pages = <int>[];
      server.listen((request) async {
        expect(request.method, 'GET');
        expect(request.uri.path, '/toplist.php');
        final page = int.parse(request.uri.queryParameters['p']!);
        pages.add(page);
        if (page == 1) {
          sentHeadersAt = DateTime.now().toUtc();
          await _sendPartial(
            request.response,
            status: status,
            retryAfter: headerDeadline == null ? retryAfter : HttpDate.format(headerDeadline),
            until: keepBodyOpen.future,
            body: 'Your IP address is temporarily banned. Try again in 1 second.',
          );
        } else {
          request.response.write(fixtureRanklistHtml(RanklistType.day, page, 2, [(1, 'Atlas Map', 'english')]));
          await request.response.close();
        }
      });

      final proxy = _RanklistLoopback(server.port);
      addTearDown(proxy.close);
      await HttpOverrides.runWithHttpOverrides(() async {
        final ranking = RanklistPageLogic();
        final owner = Object();
        await ranking.onInit();
        try {
          ranking.setRanklistVisibility(owner, visible: true);
          await _waitFor(() => ranking.state.scannedPageCount == 1);
          ranking.addFilter('Atlas');
          final scan = ranking.startFullRanklistScan(owner);
          await _waitFor(() => ehRequest.ranklistCooldownUntil != null);
          until = ehRequest.ranklistCooldownUntil!;
          if (headerDeadline != null) {
            expect(until, headerDeadline);
          } else {
            expect(until.isBefore(sentHeadersAt.add(_initialTiming.fallbackCooldown)), isFalse);
            expect(until.isAfter(DateTime.now().toUtc().add(_initialTiming.fallbackCooldown)), isFalse);
          }
          expect(pages, [0, 1]);
          expect(keepBodyOpen.isCompleted, isFalse);
          if (stop) {
            ranking.stopRanklistScan(owner);
          }
          ranking.setRanklistVisibility(owner, visible: false);
          ranking.setRanklistVisibility(owner, visible: true);
          await ranklistSetting.saveTiming((requestInterval: _initialTiming.requestInterval, fallbackCooldown: const Duration(milliseconds: 1)));
          await ranking.handleRefresh();
          await scan;
          keepBodyOpen.complete();
          expect(ranking.state.refreshState, LoadingState.error);
          expect(ranking.state.visibleGalleries.map(ranking.state.rankOf), [1]);
          expect(pages, [0, 1]);
        } finally {
          ranking.onClose();
        }

        await ehRequest.finishRanklistCooldownWrites();
        expect(await RanklistCooldownStore(appDb).read(), until);
        await _reopenDatabase();
        ehRequest = EHRequest();
        await ranklistSetting.initBean();
        await ehRequest.doInitBean();
        expect(ehRequest.ranklistCooldownUntil, until);
        final dashboard = DashboardPageLogic();
        await dashboard.loadRanklist(explicit: false);
        await dashboard.loadRanklist();
        expect(dashboard.state.ranklistLoadingState, LoadingState.error);
        expect(dashboard.state.ranklistGalleries, isEmpty);
        final reopened = RanklistPageLogic();
        await reopened.onInit();
        try {
          reopened.setRanklistVisibility(Object(), visible: true);
          await _waitFor(() => reopened.state.filterStatus == RanklistFilterStatus.cooldown);
          expect(reopened.ranklistCooldownUntil, until);
          expect(reopened.canRecheckRanklist, isFalse);
          expect(reopened.state.scannedPageCount, 0);
          expect(pages, [0, 1]);
        } finally {
          reopened.onClose();
        }
      }, proxy);
    });
  }
}

Future<void> _reopenDatabase() async {
  await appDb.close();
  appDb = AppDb();
}

Matcher _cooldownAt(DateTime date) => isA<RanklistCooldown>().having((error) => error.until, 'UTC deadline', date);

Dio _localDio(RanklistRequestGate gate, {void Function(int)? afterHeaders}) =>
    Dio(BaseOptions(responseType: ResponseType.plain, extra: {RanklistHttpAdapter.requestExtraKey: true}))
      ..httpClientAdapter = RanklistHttpAdapter(
        createClient: () => createProxyHttpClient()..findProxy = (_) => 'DIRECT',
        onResponseHeaders: (status, retryAfter) {
          final observation = gate.observeResponseHeaders(status, retryAfter);
          afterHeaders?.call(status);
          return observation;
        },
      );

Future<Response<String>> _get(
  RanklistRequestGate gate,
  Dio dio,
  String url, {
  CancelToken? token,
  bool explicit = false,
  void Function(bool, DateTime?)? onWaitChanged,
}) {
  final cancel = token ?? CancelToken();
  return gate.request(
    cancelToken: cancel,
    allowAfterCooldown: explicit,
    onWaitChanged: onWaitChanged,
    send: () => dio.get<String>(url, cancelToken: cancel),
  );
}

Future<void> _sendPartial(
  HttpResponse response, {
  required int status,
  String? retryAfter,
  required Future<void> until,
  String body = 'Partial synthetic reply',
}) async {
  response
    ..statusCode = status
    ..bufferOutput = false;
  if (retryAfter != null) {
    response.headers.set(HttpHeaders.retryAfterHeader, retryAfter);
  }
  response.write(body);
  await response.flush();
  await until;
  response.close().ignore();
}

Future<void> _waitFor(bool Function() predicate) async {
  final since = Stopwatch()..start();
  while (!predicate()) {
    if (since.elapsed > const Duration(seconds: 3)) {
      fail('Ranklist controller did not reach the expected state');
    }
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
}

Future<void Function()> _prepareApp() async {
  final oldRequest = ehRequest;
  final oldPlatform = debugDefaultTargetPlatformOverride;
  final oldProxy = SystemNetworkProxyPlatform.instance;
  final oldOverrides = HttpOverrides.current;
  final oldProxyType = networkSetting.proxyType.value;
  final oldDomainFronting = networkSetting.enableDomainFronting.value;
  final oldPreload = preferenceSetting.preloadGalleryCover.value;
  final oldTiming = ranklistSetting.toConfigString();
  final oldIsolate = isolateService;
  final oldRules = localBlockRuleService;
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  SystemNetworkProxyPlatform.instance = _NoProxy();
  networkSetting.proxyType.value = JProxyType.direct;
  networkSetting.enableDomainFronting.value = false;
  preferenceSetting.preloadGalleryCover.value = false;
  isolateService = _InlineParser();
  localBlockRuleService = LocalBlockRuleService();
  ehRequest = EHRequest();
  await localBlockRuleService.doInitBean();
  await ranklistSetting.saveTiming(_initialTiming);
  await ehRequest.doInitBean();
  return () {
    ehRequest = oldRequest;
    debugDefaultTargetPlatformOverride = oldPlatform;
    SystemNetworkProxyPlatform.instance = oldProxy;
    HttpOverrides.global = oldOverrides;
    networkSetting.proxyType.value = oldProxyType;
    networkSetting.enableDomainFronting.value = oldDomainFronting;
    preferenceSetting.preloadGalleryCover.value = oldPreload;
    ranklistSetting.applyBeanConfig(oldTiming);
    isolateService = oldIsolate;
    localBlockRuleService = oldRules;
  };
}

class _NoProxy extends SystemNetworkProxyPlatform {
  @override
  Future<bool> getProxyEnable() async => false;
}

class _InlineParser extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async => await callback(message);
}

class _TestLog extends LogService {
  final errors = <Object>[];

  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => errors.add(msg);
}

class _RanklistLoopback extends HttpOverrides {
  _RanklistLoopback(this.port);

  final int port;
  final _clients = <_RanklistClient>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = _RanklistClient(createProxyHttpClient()..findProxy = (_) => 'DIRECT', port);
    _clients.add(client);
    return client;
  }

  void close() {
    for (final client in _clients) {
      client.close(force: true);
    }
  }
}

class _RanklistClient implements HttpClient {
  _RanklistClient(this._client, this._port);

  final HttpClient _client;
  final int _port;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    expect((method, url.host, url.path), ('GET', 'e-hentai.org', '/toplist.php'));
    return _client.openUrl(method, Uri.http('127.0.0.1:$_port', url.path, url.queryParameters));
  }

  @override
  Duration? get connectionTimeout => _client.connectionTimeout;

  @override
  set connectionTimeout(Duration? timeout) => _client.connectionTimeout = timeout;

  @override
  set idleTimeout(Duration timeout) => _client.idleTimeout = timeout;

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
