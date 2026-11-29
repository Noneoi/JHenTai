import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';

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
    expect(waiting.last, (true, tester.binding.clock.now().add(RanklistRequestGate.interval)));
    await tester.pump(const Duration(milliseconds: 4999));
    expect(sent, ['automatic']);
    await tester.pump(const Duration(milliseconds: 1));
    await automatic;
    await dashboard;
    expect(waiting.last, (false, null));
    expect(sent, ['automatic', 'dashboard']);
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
    ('status 200 with an invalid ISO expiry', 200, null, '<p>This IP address is temporarily banned. Your ban expires at 2026-02-31T00:00:00Z.</p>', 300),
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

  test('loopback Dio cancellation reaches the transport and gates a fresh request', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final dio = Dio(BaseOptions(responseType: ResponseType.plain, followRedirects: false));
      addTearDown(() => server.close(force: true));
      addTearDown(() => dio.close(force: true));
      final accepted = Completer<void>();
      var received = 0;
      server.listen((request) async {
        if (++received == 1) {
          accepted.complete();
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
      final first = gate.request<String>(cancelToken: cancel, send: () => dio.get<String>(url, cancelToken: cancel));
      await accepted.future;
      final cancelled = expectLater(first, throwsA(_cancelled));
      cancel.cancel();
      await cancelled;
      elapsed += RanklistRequestGate.interval;
      final next = CancelToken();
      await expectLater(
        gate.request<String>(cancelToken: next, send: () => dio.get<String>(url, cancelToken: next)),
        throwsA(isA<RanklistCooldown>()),
      );
      expect(received, 2);
    }, _NativeHttpOverrides());
  });
}

class _NativeHttpOverrides extends HttpOverrides {}

final _cancelled = isA<DioException>().having((error) => error.type, 'type', DioExceptionType.cancel);

RanklistRequestGate _gate(WidgetTester tester) {
  final now = tester.binding.clock.now;
  final start = now();
  return RanklistRequestGate(now: now, elapsed: () => now().difference(start));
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
