import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart' show createProxyHttpClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/ranklist_http_adapter.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';
import 'package:jhentai/src/setting/ranklist_setting.dart';

void main() {
  testWidgets('one slot and five seconds from the last response, even after a long request', (tester) async {
    final gate = _gate(tester);
    final first = Completer<Response<String>>();
    final sent = <String>[];
    final waiting = <(bool, DateTime?)>[];
    final automatic = gate.request<String>(
      cancelToken: CancelToken(),
      send: () {
        sent.add('automatic');
        return first.future;
      },
    );
    final dashboard = gate.request<String>(
      cancelToken: CancelToken(),
      send: () async {
        sent.add('dashboard');
        return _response(200);
      },
      onWaitChanged: (pending, until) => waiting.add((pending, until)),
    );
    expect(sent, ['automatic']);
    expect(waiting, [(true, null)]);
    await tester.pump(const Duration(seconds: 12));
    expect(sent, ['automatic']);
    first.complete(_response(200));
    await tester.pump();
    expect(waiting.last, (true, tester.binding.clock.now().add(RanklistSetting.defaults.requestInterval)));
    await tester.pump(const Duration(milliseconds: 4999));
    expect(sent, ['automatic']);
    await tester.pump(const Duration(milliseconds: 1));
    await automatic;
    await dashboard;
    expect(waiting.last, (false, null));
    expect(sent, ['automatic', 'dashboard']);
  });

  testWidgets('edits move a queued deadline from the same completion time and unchanged intervals leave it alone', (tester) async {
    final timing = ValueNotifier(RanklistSetting.defaults);
    addTearDown(timing.dispose);
    final gate = _gate(tester, timing: timing);
    final sent = <DateTime>[];
    final waiting = <(bool, DateTime?)>[];
    final start = tester.binding.clock.now();
    Future<Response<String>> send() async {
      sent.add(tester.binding.clock.now());
      return _response(200);
    }

    await gate.request<String>(cancelToken: CancelToken(), send: send);
    final pending = gate.request<String>(
      cancelToken: CancelToken(),
      send: send,
      onWaitChanged: (active, date) => waiting.add((active, date)),
    );
    expect(sent, [start]);
    expect(waiting, [(true, start.add(const Duration(seconds: 5)))]);
    await tester.pump(const Duration(seconds: 4));
    timing.value = (requestInterval: const Duration(seconds: 9), fallbackCooldown: timing.value.fallbackCooldown);
    await tester.pump();
    expect(waiting.last, (true, start.add(const Duration(seconds: 9))));
    timing.value = (requestInterval: const Duration(seconds: 9), fallbackCooldown: RanklistSetting.defaults.fallbackCooldown);
    timing.value = (requestInterval: timing.value.requestInterval, fallbackCooldown: const Duration(seconds: 42));
    await tester.pump(const Duration(milliseconds: 2200));
    expect(waiting, hasLength(2));
    expect(sent, [start]);

    timing.value = (requestInterval: const Duration(milliseconds: 6500), fallbackCooldown: timing.value.fallbackCooldown);
    await tester.pump();
    expect(waiting.last, (true, start.add(const Duration(milliseconds: 6500))));
    await tester.pump(const Duration(milliseconds: 299));
    expect(sent, [start]);
    await tester.pump(const Duration(milliseconds: 1));
    await pending;
    expect(waiting.last, (false, null));
    await tester.pump(const Duration(seconds: 30));
    expect(sent, [start, start.add(const Duration(milliseconds: 6500))]);
  });

  testWidgets('shortening an active wait and cancelling it in the same turn never sends the cancelled page', (tester) async {
    final timing = ValueNotifier(RanklistSetting.defaults);
    addTearDown(timing.dispose);
    final gate = _gate(tester, timing: timing);
    final sent = <String>[];
    Future<Response<String>> enter(String entry, CancelToken token) => gate.request<String>(
          cancelToken: token,
          send: () async {
            sent.add(entry);
            return _response(200);
          },
        );

    await enter('first', CancelToken());
    final cancelled = CancelToken();
    final waiting = expectLater(enter('stale', cancelled), throwsA(_cancelled));
    await tester.pump(const Duration(seconds: 2));
    timing.value = (requestInterval: const Duration(milliseconds: 500), fallbackCooldown: timing.value.fallbackCooldown);
    cancelled.cancel();
    await waiting;
    await enter('fresh', CancelToken());
    await tester.pump(const Duration(seconds: 5));
    expect(sent, ['first', 'fresh']);
  });

  testWidgets('changing pace during an exchange waits for transport cancellation before releasing competing callers', (tester) async {
    final timing = ValueNotifier(RanklistSetting.defaults);
    addTearDown(timing.dispose);
    final gate = _gate(tester, timing: timing);
    final token = CancelToken();
    final transport = Completer<Response<String>>();
    final first = expectLater(gate.request<String>(cancelToken: token, send: () => transport.future), throwsA(_cancelled));
    final sent = <(String, DateTime)>[];
    Future<Response<String>> compete(String name) => gate.request<String>(
          cancelToken: CancelToken(),
          send: () async {
            sent.add((name, tester.binding.clock.now()));
            return _response(200);
          },
        );

    final dashboard = compete('dashboard');
    final navigation = compete('manual');
    final scan = compete('scan');
    timing.value = (requestInterval: const Duration(milliseconds: 500), fallbackCooldown: timing.value.fallbackCooldown);
    await tester.pump(const Duration(seconds: 4));
    expect(sent, isEmpty);
    token.cancel();
    await tester.pump(const Duration(seconds: 1));
    expect(sent, isEmpty);
    final settledAt = tester.binding.clock.now();
    transport.completeError(token.cancelError!);
    await first;
    await tester.pump(const Duration(milliseconds: 499));
    expect(sent, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    await dashboard;
    expect(sent, [('dashboard', settledAt.add(const Duration(milliseconds: 500)))]);
    await tester.pump(const Duration(milliseconds: 500));
    await navigation;
    await tester.pump(const Duration(milliseconds: 500));
    await scan;
    expect(sent, [
      ('dashboard', settledAt.add(const Duration(milliseconds: 500))),
      ('manual', settledAt.add(const Duration(seconds: 1))),
      ('scan', settledAt.add(const Duration(milliseconds: 1500))),
    ]);
  });

  testWidgets('cancellation while queued or waiting does not send a request or extend the interval', (tester) async {
    final gate = _gate(tester);
    final first = Completer<Response<String>>();
    final firstRequest = gate.request<String>(cancelToken: CancelToken(), send: () => first.future);
    final queued = CancelToken();
    final waiting = CancelToken();
    final queuedResult = expectLater(
      gate.request<String>(cancelToken: queued, send: () async => throw StateError('Stale queued request')),
      throwsA(_cancelled),
    );
    final waitingResult = expectLater(
      gate.request<String>(cancelToken: waiting, send: () async => throw StateError('Stale waiting request')),
      throwsA(_cancelled),
    );
    queued.cancel();
    await queuedResult;
    first.complete(_response(200));
    await firstRequest;
    await tester.pump(const Duration(seconds: 2));
    waiting.cancel();
    await waitingResult;
    var sent = 0;
    final fresh = gate.request<String>(
      cancelToken: CancelToken(),
      send: () async {
        sent++;
        return _response(200);
      },
    );
    await tester.pump(const Duration(milliseconds: 2999));
    expect(sent, 0);
    await tester.pump(const Duration(milliseconds: 1));
    await fresh;
    expect(sent, 1);
  });

  testWidgets('429 stops waiting callers and requires a new explicit request after its deadline', (tester) async {
    final gate = _gate(tester);
    final first = Completer<Response<String>>();
    var sent = 0;
    Future<Response<String>> attempt({bool explicit = false}) => gate.request<String>(
          cancelToken: CancelToken(),
          allowAfterCooldown: explicit,
          send: () async {
            sent++;
            return _response(200);
          },
        );
    final limited = gate.request<String>(cancelToken: CancelToken(), send: () => first.future);
    final queued = attempt(explicit: true);
    final until = tester.binding.clock.now().add(const Duration(seconds: 37));
    final cooldown = throwsA(isA<RanklistCooldown>().having((error) => error.until, 'deadline', until));
    final limitedResult = expectLater(limited, cooldown);
    final queuedResult = expectLater(queued, cooldown);
    first.completeError(_badResponse(429, retry: '37'));
    await limitedResult;
    await queuedResult;
    await tester.pump(const Duration(milliseconds: 36999));
    await expectLater(attempt(explicit: true), cooldown);
    await tester.pump(const Duration(seconds: 1));
    expect(sent, 0);
    await expectLater(attempt(), cooldown);
    await attempt(explicit: true);
    expect(sent, 1);
    expect(gate.cooldownUntil, isNull);
  });

  for (final (label, status, header, body, seconds) in [
    ('503 with HTTP-date', 503, 'date', '', 72),
    ('403 with an explicit delay', 403, '72', '', 72),
    ('redirect with HTTP-date', 302, 'date', '', 72),
    ('status 200 with an explicit delay', 200, '72', '', 72),
    ('429 with an invalid header', 429, 'invalid HTTP-date', '', 300),
    ('503 with an invalid header', 503, '-50', '', 300),
    ('status 200 with the site warning', 200, null, '<p>You are opening pages too fast, thus placing a heavy load on the server.</p>', 300),
    (
      'status 200 with a relative ban expiry and malformed header',
      200,
      'invalid',
      '<p>Your IP address has been temporarily banned for excessive pageloads.<br>Your ban expires in 1 minute and 12 seconds.</p>',
      72
    ),
    ('status 200 with an ISO ban expiry', 200, null, '<p>This IP address is temporarily banned. Your ban expires at DATE.</p>', 72),
    (
      'status 200 with an invalid ISO expiry',
      200,
      null,
      '<p>This IP address is temporarily banned. Your ban expires at 2026-02-31T00:00:00Z.</p>',
      300
    ),
  ]) {
    testWidgets('uses the applicable deadline for $label', (tester) async {
      final gate = _gate(tester);
      final until = tester.binding.clock.now().toUtc().add(Duration(seconds: seconds));
      final retry = header == 'date' ? HttpDate.format(until) : header;
      final text = body.replaceAll('DATE', until.toIso8601String());
      final result = gate.request<String>(
        cancelToken: CancelToken(),
        send: () async {
          if (status >= 300) {
            throw _badResponse(status, retry: retry, body: text);
          }
          return _response(status, retry: retry, body: text);
        },
      );
      await expectLater(result, throwsA(isA<RanklistCooldown>()));
      expect(gate.cooldownUntil!.isAtSameMomentAs(until), isTrue);
    });
  }

  for (final (label, status, retry, body, milliseconds) in [
    ('429 with conflicting deadlines', 429, '4', 'Your IP address has been temporarily banned. Try again in 7 seconds.', 7000),
    ('503 with an HTTP-date earlier than the fallback', 503, 'date', '', 9000),
    ('known temporary ban without a deadline', 200, null, 'This IP address is temporarily banned.', 12125),
    ('429 without a deadline', 429, null, '', 12125),
    ('503 with an expired HTTP-date', 503, 'expired', '', 12125),
  ]) {
    testWidgets('$label preserves its cooldown across edits, reset and manual recovery', (tester) async {
      const initial = (requestInterval: Duration(seconds: 2), fallbackCooldown: Duration(milliseconds: 12125));
      final timing = ValueNotifier<RanklistTiming>(initial);
      addTearDown(timing.dispose);
      final gate = _gate(tester, timing: timing);
      final now = tester.binding.clock.now();
      final until = now.add(Duration(milliseconds: milliseconds));
      final header = switch (retry) {
        'date' => HttpDate.format(until),
        'expired' => HttpDate.format(now.subtract(const Duration(seconds: 1))),
        _ => retry,
      };
      final blocked = throwsA(isA<RanklistCooldown>().having((error) => error.until.isAtSameMomentAs(until), 'holds deadline', isTrue));
      await expectLater(
        gate.request<String>(cancelToken: CancelToken(), send: () async => _response(status, retry: header, body: body)),
        blocked,
      );
      var sent = 0;
      Future<Response<String>> enter({bool explicit = false}) => gate.request<String>(
            cancelToken: CancelToken(),
            allowAfterCooldown: explicit,
            send: () async {
              sent++;
              return _response(200);
            },
          );

      const minimum = Duration(milliseconds: RanklistSetting.minMilliseconds);
      await tester.pump(const Duration(seconds: 1));
      timing.value = (requestInterval: minimum, fallbackCooldown: minimum);
      await expectLater(enter(explicit: true), blocked);
      timing.value = RanklistSetting.defaults;
      await expectLater(enter(explicit: true), blocked);
      await tester.pump(Duration(milliseconds: milliseconds - 1001));
      await expectLater(enter(explicit: true), blocked);
      await tester.pump(minimum);
      expect(sent, 0);
      await expectLater(enter(), blocked);
      await enter(explicit: true);
      expect(sent, 1);
      expect(gate.cooldownUntil, isNull);
    });
  }

  testWidgets('manual recovery still waits when the normal interval outlasts the site deadline', (tester) async {
    final timing =
        ValueNotifier<RanklistTiming>((requestInterval: const Duration(seconds: 20), fallbackCooldown: RanklistSetting.defaults.fallbackCooldown));
    addTearDown(timing.dispose);
    final gate = _gate(tester, timing: timing);
    final start = tester.binding.clock.now();
    final blocked = throwsA(isA<RanklistCooldown>());
    await expectLater(
      gate.request<String>(cancelToken: CancelToken(), send: () async => _response(429, retry: '2')),
      blocked,
    );
    await tester.pump(const Duration(seconds: 2));
    final deadlines = <DateTime?>[];
    var sent = 0;
    final resumed = gate.request<String>(
      cancelToken: CancelToken(),
      allowAfterCooldown: true,
      onWaitChanged: (_, date) => deadlines.add(date),
      send: () async {
        sent++;
        return _response(200);
      },
    );
    expect(deadlines.single, start.add(const Duration(seconds: 20)));
    expect(sent, 0);
    timing.value = RanklistSetting.defaults;
    await tester.pump();
    expect(deadlines.last, start.add(const Duration(seconds: 5)));
    await tester.pump(const Duration(milliseconds: 2999));
    expect(sent, 0);
    await tester.pump(const Duration(milliseconds: 1));
    await resumed;
    expect(sent, 1);
  });

  testWidgets('a late response remains protected when a different response corrects its fallback', (tester) async {
    const initial = (requestInterval: Duration(seconds: 2), fallbackCooldown: Duration(seconds: 12));
    final timing = ValueNotifier<RanklistTiming>(initial);
    addTearDown(timing.dispose);
    final gate = _gate(tester, timing: timing);
    final body = Completer<Response<String>>();
    final start = tester.binding.clock.now().toUtc();
    final deadline = start.add(const Duration(seconds: 8));
    final result = expectLater(
      gate.request<String>(cancelToken: CancelToken(), send: () => body.future),
      throwsA(isA<RanklistCooldown>().having((error) => error.until, 'deadline', deadline)),
    );
    final headers = gate.observeResponseHeaders(429, null);
    expect(gate.cooldownUntil, start.add(initial.fallbackCooldown));
    timing.value = (requestInterval: initial.requestInterval, fallbackCooldown: const Duration(seconds: 8));
    gate.observeResponseHeaders(503, ['invalid']);
    gate.observeResponseHeaders(429, ['7']);
    body.complete(_response(429, body: 'Your IP address is temporarily banned. Try again in 3 seconds.')
      ..extra[RanklistHttpAdapter.headerObservationKey] = headers);
    await result;
    expect(gate.cooldownUntil, deadline);
  });

  testWidgets('very large supported times keep their wait cancellable and their deadline representable', (tester) async {
    const maximum = Duration(milliseconds: RanklistSetting.maxMilliseconds);
    final timing = ValueNotifier<RanklistTiming>((requestInterval: maximum, fallbackCooldown: maximum));
    addTearDown(timing.dispose);
    final gate = _gate(tester, timing: timing);
    final status = <(bool, DateTime?)>[];
    await gate.request<String>(cancelToken: CancelToken(), send: () async => _response(200));
    final cancelled = CancelToken();
    final pending = expectLater(
      gate.request<String>(
        cancelToken: cancelled,
        send: () async => throw StateError('Stale request'),
        onWaitChanged: (waiting, date) => status.add((waiting, date)),
      ),
      throwsA(_cancelled),
    );
    expect(status.single, (true, DateTime.utc(275760, 9, 13)));
    await tester.pump(const Duration(days: 2));
    cancelled.cancel();
    await pending;
    timing.value = (requestInterval: const Duration(milliseconds: 1), fallbackCooldown: maximum);
    await expectLater(
      gate.request<String>(cancelToken: CancelToken(), send: () async => _response(429)),
      throwsA(isA<RanklistCooldown>()),
    );
    expect(gate.cooldownUntil, DateTime.utc(275760, 9, 13));
  });

  testWidgets('ordinary service errors propagate and a gallery quoting the warning does not open cooldown', (tester) async {
    final gate = _gate(tester);
    final unavailable = _badResponse(503);
    await expectLater(
      gate.request<String>(cancelToken: CancelToken(), send: () async => throw unavailable),
      throwsA(same(unavailable)),
    );
    expect(gate.cooldownUntil, isNull);
    final valid = gate.request<String>(
      cancelToken: CancelToken(),
      send: () async => _response(
        200,
        body: '<table class="itg gltc"><tr><td><div class="glink">Your IP address has been temporarily banned for excessive pageloads</div>'
            '</td></tr></table>',
      ),
    );
    await tester.pump(const Duration(seconds: 5));
    expect((await valid).statusCode, 200);
    expect(gate.cooldownUntil, isNull);
  });

  for (final partialBody in [false, true]) {
    test('loopback Dio cancels ${partialBody ? 'while reading the body' : 'while waiting for headers'} and gates a fresh request', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final dio = Dio(BaseOptions(
          responseType: ResponseType.plain,
          followRedirects: false,
          extra: {RanklistHttpAdapter.requestExtraKey: true},
        ))
          ..httpClientAdapter = RanklistHttpAdapter();
        addTearDown(() => server.close(force: true));
        addTearDown(() => dio.close(force: true));
        final accepted = Completer<void>();
        final firstChunk = Completer<void>();
        var received = 0;
        server.listen((request) async {
          if (++received == 1) {
            accepted.complete();
            if (partialBody) {
              request.response
                ..bufferOutput = false
                ..contentLength = 50
                ..write('Synthetic partial body');
              await request.response.flush();
            }
            return;
          }
          request.response.statusCode = 302;
          request.response.headers.set(HttpHeaders.locationHeader, '/redirected');
          request.response.headers.set(HttpHeaders.retryAfterHeader, '60');
          await request.response.close();
        });
        var elapsed = Duration.zero;
        final gate = RanklistRequestGate(elapsed: () => elapsed);
        final url = 'http://127.0.0.1:${server.port}/toplist.php';
        final cancel = CancelToken();
        final first = gate.request<String>(
          cancelToken: cancel,
          send: () => dio.get<String>(url, cancelToken: cancel, onReceiveProgress: (receivedBytes, totalBytes) {
            if (receivedBytes > 0 && !firstChunk.isCompleted) {
              firstChunk.complete();
            }
          }),
        );
        await accepted.future;
        if (partialBody) {
          await firstChunk.future;
        }
        final cancelled = expectLater(first, throwsA(_cancelled));
        cancel.cancel();
        await cancelled;
        elapsed += RanklistSetting.defaults.requestInterval;
        final next = CancelToken();
        await expectLater(
          gate.request<String>(cancelToken: next, send: () => dio.get<String>(url, cancelToken: next)),
          throwsA(isA<RanklistCooldown>()),
        );
        expect(received, 2);
      }, _NativeHttpOverrides());
    });
  }

  test('a cancelled socket open cannot put an obsolete rank request on the wire', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final native = _DelayedRanklistOpen(createProxyHttpClient());
    final dio = Dio(BaseOptions(responseType: ResponseType.plain))..httpClientAdapter = RanklistHttpAdapter(createClient: () => native);
    addTearDown(() => server.close(force: true));
    addTearDown(() => dio.close(force: true));
    final received = <String>[];
    server.listen((request) async {
      received.add(request.uri.path);
      await request.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';
    final timing = ValueNotifier<RanklistTiming>(
        (requestInterval: const Duration(milliseconds: 1), fallbackCooldown: RanklistSetting.defaults.fallbackCooldown));
    addTearDown(timing.dispose);
    var elapsed = Duration.zero;
    final gate = RanklistRequestGate(timing: timing, elapsed: () => elapsed);
    Future<Response<String>> enter(String path, CancelToken token) => gate.request<String>(
          cancelToken: token,
          send: () => dio.get<String>(
            '$base$path',
            cancelToken: token,
            options: Options(followRedirects: false, extra: {RanklistHttpAdapter.requestExtraKey: true}),
          ),
        );

    final late = CancelToken();
    final cancelled = expectLater(enter('/obsolete', late), throwsA(_cancelled));
    final lateRequest = await native.opened.future;
    late.cancel();
    await cancelled;
    elapsed += timing.value.requestInterval;
    await enter('/new', CancelToken());
    final abortedBeforeSend = expectLater(lateRequest.done, throwsA(same(late.cancelError)));
    native.release.complete();
    await abortedBeforeSend;
    await dio.get<String>('$base/other-api');
    expect(received, ['/new', '/other-api']);
  });
}

class _NativeHttpOverrides extends HttpOverrides {}

class _DelayedRanklistOpen implements HttpClient {
  _DelayedRanklistOpen(this._client);

  final HttpClient _client;
  final opened = Completer<HttpClientRequest>();
  final release = Completer<void>();

  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) async {
    final request = await _client.openUrl(method, uri);
    if (uri.path == '/obsolete') {
      opened.complete(request);
      await release.future;
    }
    return request;
  }

  @override
  Duration? get connectionTimeout => _client.connectionTimeout;

  @override
  set connectionTimeout(Duration? timeout) => _client.connectionTimeout = timeout;

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _cancelled = isA<DioException>().having((error) => error.type, 'type', DioExceptionType.cancel);

RanklistRequestGate _gate(WidgetTester tester, {ValueListenable<RanklistTiming>? timing}) {
  final now = tester.binding.clock.now;
  final start = now();
  return RanklistRequestGate(timing: timing, now: now, elapsed: () => now().difference(start));
}

Response<String> _response(int status, {String? retry, String body = ''}) => Response(
      requestOptions: RequestOptions(path: '/toplist.php'),
      statusCode: status,
      data: body,
      headers: Headers.fromMap({
        if (retry != null) HttpHeaders.retryAfterHeader: [retry]
      }),
    );

DioException _badResponse(int status, {String? retry, String body = ''}) {
  final response = _response(status, retry: retry, body: body);
  return DioException.badResponse(statusCode: status, requestOptions: response.requestOptions, response: response);
}
