import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart' show createProxyHttpClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/online_reader_image.dart';
import 'package:jhentai/src/network/online_reader_limits.dart';
import 'package:jhentai/src/service/macos_reader_page_files.dart';
import 'package:path/path.dart' as path;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'fixtures/reader_file_channel.dart';
import 'fixtures/reader_image_server.dart';

const _idle = Duration(milliseconds: 240);
const _wait = Duration(seconds: 5);
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGOY/B8AAigBk9fAOzkAAAAASUVORK5CYII=');
final _otherPng = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQ8r34HwAENQJI6uOmaAAAAABJRU5ErkJggg==');

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late ReaderImageServer server;
  late Directory cache;
  late HttpClient client;

  setUp(() async {
    server = await ReaderImageServer.start();
    cache = await Directory.systemTemp.createTemp('jhentai-reader-test-');
    client = ReaderSocketAccess().createHttpClient(null)
      ..autoUncompress = false
      ..findProxy = (_) => 'DIRECT';

    final previousPaths = PathProviderPlatform.instance;
    final previousClient = debugNetworkImageHttpClientProvider;
    PathProviderPlatform.instance = _TemporaryPathProvider(cache.path);
    debugNetworkImageHttpClientProvider = () => client;

    addTearDown(() async {
      debugNetworkImageHttpClientProvider = previousClient;
      PathProviderPlatform.instance = previousPaths;
      clearMemoryImageCache();
      client.close(force: true);
      await server.close();
      await cache.delete(recursive: true);
    });
  });

  OnlineReaderImageLoad location({bool visible = true}) => OnlineReaderImageLoad(visible: visible, idleTimeout: _idle);
  ImageProvider<Object> provider(String url, OnlineReaderImageLoad load, {bool disk = true, int? maxBytes}) =>
      OnlineReaderImageProvider(url, load: load, cache: disk, printError: false).imageProvider(maxBytes: maxBytes);
  File cacheFile(String url) => File(path.join(cache.path, cacheImageFolderName, keyToMd5(url)));

  for (final status in ['429 Too Many Requests', '503 Unavailable', '302 Found']) {
    test('$status pauses new body opens and redirects until the deadline, preserving disk hits', () async {
      final now = DateTime.utc(2024);
      var clock = now;
      final limits = OnlineReaderLimits(now: () => clock);
      _ResolvedImage open(String target) => _ResolvedImage(provider(server.url(target), OnlineReaderImageLoad(visible: true, limits: limits)));
      final first = open('/one');
      final failure = expectLater(first.finished, throwsStateError);
      final request = await server.next();
      request.headers(0, status: status, extra: 'Retry-After: 12\r\nLocation: /later\r\n');
      await failure;
      expect(limits.until, now.add(const Duration(seconds: 12)));
      await expectLater(open('/two').finished, throwsStateError);
      final disk = cacheFile(server.url('/warm'));
      await disk.parent.create(recursive: true);
      await disk.writeAsBytes(_png);
      await open('/warm').finished;
      expect(server.targets, ['/one']);
      clock = now.add(const Duration(seconds: 12));
      final resumed = open('/two');
      await (await server.next()).complete(_png);
      await resumed.finished;
      expect(server.targets, ['/one', '/two']);
    });
  }

  test('a pause while connecting to the redirect destination prevents its GET', () async {
    final next = await ReaderImageServer.start();
    addTearDown(next.close);
    final limits = OnlineReaderLimits();
    client.connectionFactory = (uri, _, __) async {
      if (uri.port == next.port) {
        limits.observeHeaders(429, ['90']);
      }
      return Socket.startConnect(InternetAddress.loopbackIPv4, uri.port);
    };
    final image = _ResolvedImage(provider(server.url('/start'), OnlineReaderImageLoad(visible: true, limits: limits)));
    final redirect = await server.next();
    redirect.headers(0, status: '302 Found', extra: 'Location: ${next.url('/target')}\r\n');
    await redirect.flush();
    await expectLater(image.finished, throwsStateError);
    expect(limits.until, isNotNull);
    expect(next.targets, isEmpty);
    expect(server.targets, ['/start']);
  });

  for (final status in ['200 OK', '403 Forbidden', '429 Too Many Requests']) {
    test('an unlabelled $status body can extend a short pause without buffering an entire error page', () async {
      final now = DateTime.utc(2026);
      final limits = OnlineReaderLimits(now: () => now);
      final image = _ResolvedImage(provider(server.url('/limited'), OnlineReaderImageLoad(visible: true, limits: limits)));
      final request = await server.next();
      final header = status.startsWith('200') ? '' : 'Retry-After: 30\r\n';
      request.socket.add(ascii.encode('HTTP/1.1 $status\r\nContent-Length: 10000000\r\n$header\r\n'));
      final message = ascii.encode('This IP address has been temporarily banned. Your ban expires in 15 minutes. ');
      await request.write([...message, ...List.filled(16384, 32)]);
      await expectLater(image.finished, throwsStateError);
      await request.peerClosed.timeout(_wait);
      expect(limits.until, now.add(const Duration(minutes: 15)));
      expect(server.targets, ['/limited']);
    });
  }

  test('a stalled error response releases its socket after inspecting the available warning', () async {
    final now = DateTime.utc(2026);
    final limits = OnlineReaderLimits(now: () => now);
    final image = _ResolvedImage(provider(server.url('/stall'), OnlineReaderImageLoad(visible: true, limits: limits)));
    final request = await server.next();
    request.headers(4096, status: '503 Unavailable', extra: 'Retry-After: 1200\r\n');
    await request.write(ascii.encode('This IP address has been temporarily banned. Your ban expires in 5 minutes.'));
    await expectLater(image.finished, throwsStateError);
    await request.peerClosed.timeout(_wait);
    expect(limits.until, now.add(const Duration(minutes: 20)));
    expect(server.targets, ['/stall']);
  });

  test('guarded relative redirects preserve ordinary headers and drop private headers across domains', () async {
    const origin = 'http://reader-fixture.invalid';
    const destination = 'http://cdn-fixture.invalid/image.png';
    client.findProxy = (_) => 'PROXY 127.0.0.1:${server.port}';
    final image = _ResolvedImage(OnlineReaderImageProvider(
      '$origin/start',
      load: OnlineReaderImageLoad(visible: true, limits: OnlineReaderLimits()),
      headers: const {'Cookie': 'fixture=1', 'Cookie2': 'test=2', 'Authorization': 'fixture', 'X-Test': 'yes'},
    ));
    final start = await server.next();
    start.headers(0, status: '302 Found', extra: 'Location: next?ok\r\n');
    await start.flush();
    final within = await server.next();
    expect(within.target, '$origin/next?ok');
    expect(within.requestHeaders['cookie'], 'fixture=1');
    expect(within.requestHeaders['authorization'], 'fixture');
    within.headers(0, status: '307 Temporary Redirect', extra: 'Location: $destination\r\n');
    await within.flush();
    final across = await server.next();
    expect(across.target, destination);
    expect(across.requestHeaders['x-test'], 'yes');
    expect(across.requestHeaders.keys, isNot(contains('cookie')));
    expect(across.requestHeaders.keys, isNot(contains('cookie2')));
    expect(across.requestHeaders.keys, isNot(contains('authorization')));
    await across.complete(_png);
    await image.finished;
  });

  for (final size in [null, 4096]) {
    test('a paused site neither joins nor stops another site loading the same image at size $size', () async {
      final paused = OnlineReaderLimits()..observeHeaders(429, ['60']);
      final active = OnlineReaderLimits();
      final url = server.url('/shared');
      _ResolvedImage open(OnlineReaderLimits limits) =>
          _ResolvedImage(provider(url, OnlineReaderImageLoad(visible: true, limits: limits), maxBytes: size, disk: false));
      final ready = open(active);
      final denied = open(paused);
      await expectLater(denied.finished, throwsStateError);
      final redirected = OnlineReaderImageLoad(visible: true, limits: active, redirectedSite: paused);
      final blocked = _ResolvedImage(provider(url, redirected, maxBytes: size, disk: false));
      await expectLater(blocked.finished, throwsStateError);
      final sameSite = open(active);
      await (await server.next()).complete(_png);
      await Future.wait([ready.finished, sameSite.finished]);
      expect(ready.stream.completer, same(sameSite.stream.completer));
      expect(active.until, isNull);
      expect(server.targets, ['/shared']);
    });
  }

  test('a stale transfer cannot publish a body or cancel a replacement at the same URL', () async {
    final url = server.url('/same');
    var current = true;
    final old = _ResolvedImage(provider(url, OnlineReaderImageLoad(visible: true, isCurrent: () => current)));
    final cancelled = expectLater(old.finished, throwsA(isA<OperationCanceledError>()));
    final first = await server.next();
    current = false;
    final next = _ResolvedImage(provider(url, location()));
    await cancelled;
    await (await server.next()).complete(_otherPng);
    await next.finished;
    await first.complete(_png);
    expect(await cacheFile(url).readAsBytes(), _otherPng);
    expect(server.targets, ['/same', '/same']);
  });

  test('steady bytes keep the visible request alive beyond the idle threshold', () async {
    final url = server.url('/slow.png');
    final image = _ResolvedImage(provider(url, location()));
    final request = await server.next();
    final watch = Stopwatch()..start();
    request.headers(_png.length);
    for (var start = 0; start < _png.length; start += 10) {
      final end = (start + 10).clamp(0, _png.length);
      await request.write(_png.sublist(start, end));
      await image.untilBytes(end);
      if (end != _png.length) {
        await Future<void>.delayed(const Duration(milliseconds: 90));
      }
    }
    await image.finished;
    expect(watch.elapsed, greaterThan(_idle));
    expect(server.targets, ['/slow.png']);
    expect(image.progress.map((event) => event.cumulativeBytesLoaded), [10, 20, 30, 40, 50, 60, _png.length]);
    expect(await cacheFile(url).readAsBytes(), _png);
  });

  test('the response can take longer than the body timeout to send headers', () async {
    final image = _ResolvedImage(provider(server.url('/headers.png'), location()));
    final request = await server.next();
    await Future<void>.delayed(_idle * 2);
    expect(server.targets, ['/headers.png']);
    await request.complete(_png);
    await image.finished;
    expect(server.targets, ['/headers.png']);
  });

  test('suspending a prefetch during redirected headers stops the next hop and keeps the original connection reusable', () async {
    final redirectTarget = await ReaderImageServer.start();
    addTearDown(redirectTarget.close);
    final url = server.url('/leave-redirect.png');
    final owner = location(visible: false);
    final image = _ResolvedImage(provider(url, owner));
    final expectedCancellation = expectLater(image.finished, throwsA(isA<OperationCanceledError>()));
    final first = await server.next();
    first.headers(0, status: '302 Found', extra: 'Location: ${redirectTarget.url('/late.png')}\r\n');
    await first.flush();

    final redirected = await redirectTarget.next();
    owner.cancelUnfinished();
    await expectedCancellation;
    redirected.headers(_png.length, status: '307 Temporary Redirect', extra: 'Location: /unexpected.png\r\n');
    await redirected.write(_png.sublist(0, 10));
    await redirected.peerClosed.timeout(_wait);
    expect(image.progress, isEmpty);
    expect(await cacheFile(url).exists(), isFalse);

    final unrelated = _ResolvedImage(provider(server.url('/next.png'), location()));
    final next = await server.next();
    expect(identical(first.socket, next.socket), isTrue);
    await next.complete(_png);
    await unrelated.finished;
    expect(server.targets, ['/leave-redirect.png', '/next.png']);
    expect(redirectTarget.targets, ['/late.png']);
  });

  test('suspending during a redirect body closes that connection without following Location', () async {
    final url = server.url('/redirect-body.png');
    final owner = location();
    final image = _ResolvedImage(provider(url, owner));
    final expectedCancellation = expectLater(image.finished, throwsA(isA<OperationCanceledError>()));
    final first = await server.next();
    first.headers(10, status: '302 Found', extra: 'Location: /unexpected.png\r\n');
    await first.write([1]);
    await Future<void>.delayed(_idle * 2);
    owner.cancelUnfinished();
    await first.peerClosed.timeout(_wait);
    await expectedCancellation;
    expect(image.progress, isEmpty);
    expect(await cacheFile(url).exists(), isFalse);
    expect(server.targets, ['/redirect-body.png']);
  });

  test('a connection error before headers still follows the existing opening retry policy', () async {
    final image = _ResolvedImage(provider(server.url('/reconnect.png'), location()));
    final first = await server.next();
    first.socket.destroy();
    final recovery = await server.next();
    await recovery.complete(_png);
    await image.finished;
    expect(server.targets, ['/reconnect.png', '/reconnect.png']);
  });

  test('a stalled body closes its socket before recovering at the exact same URL', () async {
    final url = server.url('/stall.png?node=current');
    final image = _ResolvedImage(provider(url, location()));
    final first = await server.next();
    first.headers(_png.length);
    await first.write(_png.sublist(0, 10));
    await image.untilBytes(10);
    expect(await cacheFile(url).exists(), isFalse);

    final second = await server.next();
    await first.peerClosed.timeout(_wait);
    expect(identical(first.socket, second.socket), isFalse);
    await second.complete(_otherPng);
    await image.finished;
    expect(server.targets, ['/stall.png?node=current', '/stall.png?node=current']);
    expect(await cacheFile(url).readAsBytes(), _otherPng);
  });

  test('two stalls exhaust the recovery and a fresh generation can load the same resized key', () async {
    final url = server.url('/always.png');
    final failed = _ResolvedImage(provider(url, location(), maxBytes: 1024));
    final expectedFailure = expectLater(failed.finished, throwsStateError);
    final first = await server.next();
    first.headers(_png.length);
    await first.write(_png.sublist(0, 10));
    await failed.untilBytes(10);

    final second = await server.next();
    await first.peerClosed.timeout(_wait);
    second.headers(_png.length);
    await second.flush();
    await second.peerClosed.timeout(_wait);
    await expectedFailure;
    await Future<void>.delayed(_idle * 2);
    expect(server.targets, ['/always.png', '/always.png']);
    expect(await cacheFile(url).exists(), isFalse);

    final manual = _ResolvedImage(provider(url, location(), maxBytes: 1024));
    await (await server.next()).complete(_otherPng);
    await manual.finished;
    expect(server.targets, ['/always.png', '/always.png', '/always.png']);
    expect(await cacheFile(url).readAsBytes(), _otherPng);
  });

  test('a connection error on the recovery spends the final attempt', () async {
    final url = server.url('/recovery-error.png');
    final image = _ResolvedImage(provider(url, location()));
    final expectedFailure = expectLater(image.finished, throwsStateError);
    final first = await server.next();
    first.headers(_png.length);
    await first.write(_png.sublist(0, 10));
    await image.untilBytes(10);

    final second = await server.next();
    second.socket.destroy();
    await expectedFailure;
    await Future<void>.delayed(_idle * 2);
    expect(server.targets, ['/recovery-error.png', '/recovery-error.png']);
    expect(await cacheFile(url).exists(), isFalse);
  });

  test('leaving cancels a body immediately while an unseen neighbor continues prefetching', () async {
    final url = server.url('/leave.png');
    final visible = location();
    final image = _ResolvedImage(provider(url, visible));
    final expectedCancellation = expectLater(image.finished, throwsA(isA<OperationCanceledError>()));
    final first = await server.next();
    first.headers(_png.length);
    await first.write(_png.sublist(0, 10));
    await image.untilBytes(10);

    final neighbor = location(visible: false);
    final prefetch = _ResolvedImage(provider(server.url('/neighbor.png'), neighbor));
    final second = await server.next();
    second.headers(_png.length);
    await second.write(_png.sublist(0, 10));
    await prefetch.untilBytes(10);

    visible.setVisible(false);
    expect(visible.isCancelled, isTrue);
    await first.peerClosed.timeout(_wait);
    await expectedCancellation;
    await Future<void>.delayed(_idle * 2);
    expect(server.targets, ['/leave.png', '/neighbor.png']);
    expect(image.progress.map((event) => event.cumulativeBytesLoaded), [10]);
    expect(await cacheFile(url).exists(), isFalse);

    await second.write(_png.sublist(10));
    await prefetch.finished;
    expect(neighbor.isCancelled, isFalse);
  });

  test('disposing the last reader listener during cancellation does not report an image error', () async {
    final owner = location();
    final stream = provider(server.url('/dispose.png'), owner).resolve(ImageConfiguration.empty);
    final body = Completer<void>();
    final listener = ImageStreamListener((info, _) => info.dispose(), onChunk: (_) => body.complete());
    stream.addListener(listener);
    final request = await server.next();
    request.headers(_png.length);
    await request.write(_png.sublist(0, 10));
    await body.future.timeout(_wait);

    stream.removeListener(listener);
    owner.cancel();
    await request.peerClosed.timeout(_wait);
    await Future<void>.delayed(_idle * 2);
    expect(server.targets, ['/dispose.png']);
    expect(PaintingBinding.instance.imageCache.pendingImageCount, 0);
  });

  test('entering the viewport arms a stalled prefetch while another visible page also recovers', () async {
    final first = location(visible: false);
    final firstImage = _ResolvedImage(provider(server.url('/a.png'), first));
    final firstRequest = await server.next();
    firstRequest.headers(_png.length);
    await firstRequest.write(_png.sublist(0, 10));
    await firstImage.untilBytes(10);
    await Future<void>.delayed(_idle * 2);
    expect(server.targets, ['/a.png']);

    final secondImage = _ResolvedImage(provider(server.url('/b.png'), location()));
    final secondRequest = await server.next();
    secondRequest.headers(_png.length);
    await secondRequest.write(_png.sublist(0, 10));
    await secondImage.untilBytes(10);

    first.setVisible(true);
    final retries = [await server.next(), await server.next()];
    expect(retries.map((request) => request.target), unorderedEquals(['/a.png', '/b.png']));
    await Future.wait([firstRequest.peerClosed, secondRequest.peerClosed]).timeout(_wait);
    for (final retry in retries) {
      await retry.complete(_png);
    }
    await Future.wait([firstImage.finished, secondImage.finished]);
  });

  test('same resized memory key stays alive when its other visible owner leaves', () async {
    final url = server.url('/shared.png');
    final first = location();
    final firstImage = _ResolvedImage(provider(url, first, maxBytes: 1024));
    final request = await server.next();
    request.headers(_png.length);
    await request.write(_png.sublist(0, 10));
    await firstImage.untilBytes(10);

    final second = location();
    final secondImage = _ResolvedImage(provider(url, second, maxBytes: 1024));
    expect(identical(firstImage.stream.completer, secondImage.stream.completer), isTrue);
    first.setVisible(false);
    expect(first.isCancelled, isTrue);
    expect(second.isCancelled, isFalse);
    await request.write(_png.sublist(10));
    await Future.wait([firstImage.finished, secondImage.finished]);
    expect(server.targets, ['/shared.png']);
  });

  test('the remaining owner of a shared URL can finish a late redirect', () async {
    final url = server.url('/shared-redirect.png');
    final departing = location();
    final firstImage = _ResolvedImage(provider(url, departing, maxBytes: 1024));
    final first = await server.next();
    final remaining = location();
    final secondImage = _ResolvedImage(provider(url, remaining, maxBytes: 1024));
    expect(secondImage.stream.completer, same(firstImage.stream.completer));
    departing.cancel();

    first.headers(0, status: '308 Permanent Redirect', extra: 'Location: /shared-body.png\r\n');
    await first.flush();
    final redirected = await server.next();
    expect(redirected.socket, same(first.socket));
    await redirected.complete(_otherPng);
    await secondImage.finished;
    expect(remaining.isCancelled, isFalse);
    expect(await cacheFile(url).readAsBytes(), _otherPng);
    expect(server.targets, ['/shared-redirect.png', '/shared-body.png']);
  });

  for (final maxBytes in <int?>[null, 1024]) {
    test('refresh splits a shared ${maxBytes == null ? 'native' : 'resized'} transfer and protects the new caches', () async {
      const target = '/shared-refresh.png';
      final url = server.url(target);
      final selected = OnlineReaderImageLoad(visible: true);
      final neighbor = OnlineReaderImageLoad(visible: true);
      ImageProvider<Object> body(OnlineReaderImageLoad load) => _ControlledDecodeProvider(url, load).imageProvider(maxBytes: maxBytes);
      final original = _ResolvedImage(body(selected));
      final adjacent = _ResolvedImage(body(neighbor), capturePixels: true);
      final first = await server.next();
      first.headers(_png.length);
      await first.write(_png.sublist(0, 10));
      await adjacent.untilBytes(10);
      expect(original.stream.completer, same(adjacent.stream.completer));

      selected.cancel();
      final refresh = OnlineReaderImageRefresh();
      final updated = _ResolvedImage(body(OnlineReaderImageLoad(visible: true, refresh: refresh)), capturePixels: true);
      final second = await server.next();
      expect(second.socket, isNot(same(first.socket)));
      expect(updated.stream.completer, isNot(same(adjacent.stream.completer)));
      final duplicate = _ResolvedImage(body(OnlineReaderImageLoad(visible: true, refresh: refresh)));
      expect(duplicate.stream.completer, same(updated.stream.completer));
      await second.complete(_otherPng);
      await duplicate.finished;
      expect(await updated.pixels, [42, 77, 209, 255]);
      expect(await cacheFile(url).readAsBytes(), _otherPng);

      await first.write(_png.sublist(10));
      expect(await adjacent.pixels, [147, 147, 147, 255]);
      expect(neighbor.isCancelled, isFalse);
      final rebuiltNeighbor = _ResolvedImage(body(neighbor), capturePixels: true);
      expect(await rebuiltNeighbor.pixels, [147, 147, 147, 255]);
      neighbor.cancel(evictCompleted: true);
      final memoryHit = _ResolvedImage(body(location()), capturePixels: true);
      expect(memoryHit.stream.completer, same(updated.stream.completer));
      expect(await memoryHit.pixels, [42, 77, 209, 255]);
      expect(await cacheFile(url).readAsBytes(), _otherPng);

      clearMemoryImageCache();
      final diskHit = _ResolvedImage(ExtendedNetworkImageProvider(url, cache: true, printError: false), capturePixels: true);
      expect(await diskHit.pixels, [42, 77, 209, 255]);
      expect(server.targets, [target, target]);
      expect(await cache.list().map((entry) => path.basename(entry.path)).toList(), [cacheImageFolderName]);
    });
  }

  test('refresh bypasses a warm memory and disk entry', () async {
    const target = '/warm-refresh.png';
    final url = server.url(target);
    final neighbor = location();
    final original = _ResolvedImage(provider(url, neighbor, maxBytes: 1024), capturePixels: true);
    await (await server.next()).complete(_png);
    expect(await original.pixels, [147, 147, 147, 255]);
    final nativeSize = _ResolvedImage(provider(url, location()), capturePixels: true);
    expect(await nativeSize.pixels, [147, 147, 147, 255]);

    final load = OnlineReaderImageLoad(visible: true, refresh: OnlineReaderImageRefresh());
    final refreshed = _ResolvedImage(provider(url, load, maxBytes: 1024), capturePixels: true);
    final second = await server.next();
    expect(await cacheFile(url).readAsBytes(), _png);
    final duringRefresh = _ResolvedImage(provider(url, location()), capturePixels: true);
    expect(duringRefresh.stream.completer, isNot(same(nativeSize.stream.completer)));
    expect(await duringRefresh.pixels, [147, 147, 147, 255]);
    await second.complete(_otherPng);
    expect(await refreshed.pixels, [42, 77, 209, 255]);
    final rebuiltNeighbor = _ResolvedImage(provider(url, neighbor, maxBytes: 1024), capturePixels: true);
    expect(await rebuiltNeighbor.pixels, [147, 147, 147, 255]);
    final latestNative = _ResolvedImage(provider(url, location()), capturePixels: true);
    expect(await latestNative.pixels, [42, 77, 209, 255]);
    expect(await cacheFile(url).readAsBytes(), _otherPng);
    expect(server.targets, [target, target]);
  });

  test('suspending the reader releases an unseen prefetch and invalidates a deferred resolve', () async {
    const target = '/never-visible.png';
    final unseen = location(visible: false);
    final prefetch = _ResolvedImage(provider(server.url(target), unseen, maxBytes: 1024));
    final visible = location();
    final reading = _ResolvedImage(provider(server.url(target), visible, maxBytes: 1024));
    final request = await server.next();
    request.headers(_png.length);
    await request.write(_png.sublist(0, 10));
    await prefetch.untilBytes(10);
    final settled = location();
    final completed = _ResolvedImage(provider(server.url('/completed.png'), settled));
    await (await server.next()).complete(_otherPng);
    await completed.finished;
    final deferred = location(visible: false);
    final deferredProvider = provider(server.url('/deferred.png'), deferred, maxBytes: 1024);

    visible.cancelUnfinished();
    expect(unseen.isCancelled, isFalse);
    unseen.cancelUnfinished();
    deferred.cancelUnfinished();
    settled.cancelUnfinished();
    expect(unseen.isCancelled, isTrue);
    expect(deferred.isCancelled, isTrue);
    expect(settled.isCancelled, isFalse);
    await request.peerClosed.timeout(_wait);
    await expectLater(reading.finished, throwsA(isA<OperationCanceledError>()));
    await expectLater(prefetch.finished, throwsA(isA<OperationCanceledError>()));
    expect(deferredProvider.resolve(ImageConfiguration.empty).completer, isNull);
    await Future<void>.delayed(_idle * 2);
    expect(server.targets, [target, '/completed.png']);
    expect(cacheFile(server.url(target)).existsSync(), isFalse);
  });

  test('a displaced neighbor can finish decoding without publishing its staged bytes', () async {
    const target = '/staged-neighbor.png';
    final url = server.url(target);
    final selected = location();
    final decoding = Completer<void>();
    final releaseDecode = Completer<void>();
    final original = _ResolvedImage(_ControlledDecodeProvider(url, selected, beforeDecode: () {
      decoding.complete();
      return releaseDecode.future;
    }).imageProvider());
    final neighbor = _ResolvedImage(_ControlledDecodeProvider(url, location()).imageProvider(), capturePixels: true);
    try {
      expect(neighbor.stream.completer, same(original.stream.completer));
      await (await server.next()).complete(_png);
      await decoding.future.timeout(_wait);
      selected.cancel();

      final load = OnlineReaderImageLoad(visible: true, refresh: OnlineReaderImageRefresh());
      final updated = _ResolvedImage(_ControlledDecodeProvider(url, load).imageProvider(), capturePixels: true);
      await (await server.next()).complete(_otherPng);
      expect(await updated.pixels, [42, 77, 209, 255]);
    } finally {
      releaseDecode.complete();
    }
    expect(await neighbor.pixels, [147, 147, 147, 255]);
    expect(await cacheFile(url).readAsBytes(), _otherPng);
    expect(server.targets, [target, target]);
    expect(await cache.list().map((entry) => path.basename(entry.path)).toList(), [cacheImageFolderName]);
  });

  test('a mount switching to a warm resize key releases its previous pending work', () async {
    const target = '/switch-resize.png';
    final url = server.url(target);
    final warm = _ResolvedImage(provider(url, location(), maxBytes: 1024));
    await (await server.next()).complete(_otherPng);
    await warm.finished;
    await cacheFile(url).delete();

    final load = location();
    final original = _ResolvedImage(provider(url, load));
    final pending = await server.next();
    pending.headers(_png.length);
    await pending.write(_png.sublist(0, 10));
    await original.untilBytes(10);

    final resized = _ResolvedImage(provider(url, load, maxBytes: 1024), capturePixels: true);
    expect(resized.stream.completer, same(warm.stream.completer));
    load.cancelUnfinished();
    expect(load.isCancelled, isFalse);
    await pending.peerClosed.timeout(_wait);
    await expectLater(original.finished, throwsA(isA<OperationCanceledError>()));
    expect(await resized.pixels, [42, 77, 209, 255]);
    expect(server.targets, [target, target]);
  });

  test('a cancelled decode cannot overwrite the fresh generation or its disk cache', () async {
    final url = server.url('/refresh.png');
    final published = <(String, String, String)>[];
    OnlineReaderImageLoad tracedLoad(String tag) => OnlineReaderImageLoad(
          visible: true,
          onCacheReady: (url, file, stamp) => published.add((tag, file.path, stamp.revision)),
        );
    messenger.setMockMethodCallHandler(macosReaderPageOperations, readerFileOperation);
    addTearDown(() => messenger.setMockMethodCallHandler(macosReaderPageOperations, null));

    final load = tracedLoad('old');
    final releaseDecode = Completer<void>();
    final decoding = Completer<void>();
    final old = _ResolvedImage(_ControlledDecodeProvider(url, load, beforeDecode: () async {
      decoding.complete();
      await releaseDecode.future;
    }).imageProvider());
    final expectedCancellation = expectLater(old.finished, throwsA(isA<OperationCanceledError>()));
    await (await server.next()).complete(_png);
    await decoding.future.timeout(_wait);
    expect(published, isEmpty);
    load.cancel();

    final fresh = _ResolvedImage(_ControlledDecodeProvider(url, tracedLoad('fresh')).imageProvider());
    await (await server.next()).complete(_otherPng);
    await fresh.finished;
    releaseDecode.complete();
    await expectedCancellation;
    expect(await cacheFile(url).readAsBytes(), _otherPng);
    expect(published, [('fresh', cacheFile(url).path, base64Encode(_otherPng))]);
    expect(await cache.list().map((entry) => path.basename(entry.path)).toList(), [cacheImageFolderName]);
  });

  test('redirects use the supplied proxy and compressed bytes report real progress', () async {
    const origin = 'http://reader-fixture.invalid';
    final proxyAuthorization = 'Basic ${base64Encode(utf8.encode('fixture:proxy'))}';
    client.close(force: true);
    client = createProxyHttpClient()..autoUncompress = false;
    client.findProxy = (_) => 'PROXY fixture:proxy@127.0.0.1:${server.port}';
    final image = _ResolvedImage(provider('$origin/redirect.png', location()));
    final redirect = await server.next();
    expect(redirect.target, '$origin/redirect.png');
    expect(redirect.requestHeaders['proxy-authorization'], proxyAuthorization);
    redirect.headers(0, status: '302 Found', extra: 'Location: /body.png?resolved\r\n');
    await redirect.flush();

    final body = await server.next();
    expect(body.target, '$origin/body.png?resolved');
    expect(body.socket, same(redirect.socket));
    expect(body.requestHeaders['proxy-authorization'], proxyAuthorization);
    final compressed = gzip.encode(_png);
    body.headers(compressed.length, extra: 'Content-Encoding: gzip\r\n');
    await body.write(compressed);
    await image.finished;
    expect(image.progress.last.cumulativeBytesLoaded, compressed.length);
    expect(image.progress.last.expectedTotalBytes, compressed.length);
    expect(await cacheFile('$origin/redirect.png').readAsBytes(), _png);

    final denied = _ResolvedImage(provider('$origin/denied.png', location()));
    final expectedFailure = expectLater(denied.finished, throwsStateError);
    final protected = await server.next();
    protected.headers(0, status: '403 Forbidden');
    await protected.flush();
    await expectedFailure;
    await Future<void>.delayed(_idle * 2);
    expect(server.targets, ['$origin/redirect.png', '$origin/body.png?resolved', '$origin/denied.png']);
    expect(await cacheFile('$origin/denied.png').exists(), isFalse);
  });

  test('redirects preserve site and proxy authentication and strip sensitive headers across domains', () async {
    const origin = 'http://reader-fixture.invalid';
    const destination = 'http://cdn-fixture.invalid/image.png';
    const proxyRealm = 'fixture-proxy';
    const siteRealm = 'fixture-site';
    final proxyAuthorization = 'Basic ${base64Encode(utf8.encode('fixture:proxy'))}';
    final siteAuthorization = 'Basic ${base64Encode(utf8.encode('fixture:site'))}';
    client.findProxy = (_) => 'PROXY 127.0.0.1:${server.port}';
    client.authenticateProxy = (host, port, scheme, realm) async {
      expect(realm, proxyRealm);
      client.addProxyCredentials(host, port, proxyRealm, HttpClientBasicCredentials('fixture', 'proxy'));
      return true;
    };
    client.authenticate = (uri, scheme, realm) async {
      expect(realm, siteRealm);
      client.addCredentials(uri, siteRealm, HttpClientBasicCredentials('fixture', 'site'));
      return true;
    };
    final image = _ResolvedImage(OnlineReaderImageProvider(
      '$origin/start.png',
      load: location(),
      headers: const {'Cookie': 'fixture=1', 'Cookie2': 'fixture=2', 'X-Reader': 'synthetic'},
    ));
    final first = await server.next();
    first.headers(0, status: '302 Found', extra: 'Location: /challenge.png\r\n');
    await first.flush();

    final challenge = await server.next();
    expect(challenge.target, '$origin/challenge.png');
    expect(challenge.requestHeaders['proxy-authorization'], isNull);
    challenge.headers(0, status: '407 Proxy Authentication Required', extra: 'Proxy-Authenticate: Basic realm="$proxyRealm"\r\n');
    await challenge.flush();

    final proxyAuthenticated = await server.next();
    expect(proxyAuthenticated.requestHeaders['proxy-authorization'], proxyAuthorization);
    proxyAuthenticated.headers(0, status: '401 Unauthorized', extra: 'WWW-Authenticate: Basic realm="$siteRealm"\r\n');
    await proxyAuthenticated.flush();

    final siteAuthenticated = await server.next();
    expect(siteAuthenticated.requestHeaders['authorization'], siteAuthorization);
    siteAuthenticated.headers(0, status: '303 See Other', extra: 'Location: /same-origin.png\r\n');
    await siteAuthenticated.flush();

    final sameOrigin = await server.next();
    expect(sameOrigin.target, '$origin/same-origin.png');
    expect(sameOrigin.requestHeaders['authorization'], siteAuthorization);
    expect(sameOrigin.requestHeaders['cookie'], 'fixture=1');
    expect(sameOrigin.requestHeaders['cookie2'], 'fixture=2');
    sameOrigin.headers(0, status: '301 Moved Permanently', extra: 'Location: $destination\r\n');
    await sameOrigin.flush();

    final crossDomain = await server.next();
    expect(crossDomain.target, destination);
    expect(crossDomain.requestHeaders['proxy-authorization'], proxyAuthorization);
    expect(crossDomain.requestHeaders['authorization'], isNull);
    expect(crossDomain.requestHeaders['cookie'], isNull);
    expect(crossDomain.requestHeaders['cookie2'], isNull);
    expect(crossDomain.requestHeaders['x-reader'], 'synthetic');
    await crossDomain.complete(_png);
    await image.finished;
  });

  for (final loop in [false, true]) {
    test(loop ? 'redirect loops stop on the repeated Location' : 'each opening attempt enforces the SDK redirect limit', () async {
      final network = OnlineReaderImageProvider(server.url('/hop-0.png'), load: location(), printError: false);
      final image = _ResolvedImage(network);
      final failed = expectLater(image.finished, throwsStateError);
      final lastHop = loop ? 1 : 5;
      for (var attempt = 0; attempt <= network.retries; attempt++) {
        for (var hop = 0; hop <= lastHop; hop++) {
          final request = await server.next();
          expect(request.target, '/hop-$hop.png');
          final nextHop = loop ? 1 : hop + 1;
          request.headers(0, status: '302 Found', extra: 'Location: /hop-$nextHop.png\r\n');
          await request.flush();
        }
      }
      await failed;
      expect(server.requests, hasLength((network.retries + 1) * (lastHop + 1)));
    });
  }

  test('a finished read uses the same Flutter memory and extended_image disk caches', () async {
    final url = server.url('/cache.png');
    final first = _ResolvedImage(provider(url, location()));
    final request = await server.next();
    await request.complete(_png);
    await first.finished;

    final memory = _ResolvedImage(provider(url, location()));
    await memory.finished;
    expect(identical(first.stream.completer, memory.stream.completer), isTrue);

    clearMemoryImageCache();
    final legacy = _ResolvedImage(ExtendedNetworkImageProvider(url, cache: true, printError: false));
    await legacy.finished;
    final following = _ResolvedImage(provider(server.url('/following.png'), location()));
    final next = await server.next();
    expect(identical(request.socket, next.socket), isTrue);
    await next.complete(_png);
    await following.finished;
    expect(server.targets, ['/cache.png', '/following.png']);
  });
}

class _ResolvedImage {
  _ResolvedImage(ImageProvider<Object> provider, {bool capturePixels = false}) : stream = provider.resolve(ImageConfiguration.empty) {
    _finished.future.ignore();
    _listener = ImageStreamListener(
      (info, synchronousCall) {
        if (capturePixels && _pixels == null) {
          _pixels = info.image.toByteData(format: ui.ImageByteFormat.rawRgba).then((data) => data!.buffer.asUint8List()).whenComplete(info.dispose);
        } else {
          info.dispose();
        }
        if (!_finished.isCompleted) {
          _finished.complete();
        }
      },
      onChunk: (event) {
        progress.add(event);
        final awaiting = _awaitingBytes;
        if (awaiting != null && event.cumulativeBytesLoaded >= awaiting.count) {
          _awaitingBytes = null;
          awaiting.ready.complete();
        }
      },
      onError: (error, stack) {
        if (!_finished.isCompleted) {
          _finished.completeError(error, stack);
        }
      },
    );
    stream.addListener(_listener);
    addTearDown(() => stream.removeListener(_listener));
  }

  final ImageStream stream;
  final progress = <ImageChunkEvent>[];
  final _finished = Completer<void>();
  Future<Uint8List>? _pixels;
  late final ImageStreamListener _listener;
  ({int count, Completer<void> ready})? _awaitingBytes;

  Future<void> get finished => _finished.future.timeout(_wait);

  Future<Uint8List> get pixels async {
    await finished;
    return _pixels!.timeout(_wait);
  }

  Future<void> untilBytes(int count) {
    if (progress.any((event) => event.cumulativeBytesLoaded >= count)) {
      return Future<void>.value();
    }
    final ready = Completer<void>();
    _awaitingBytes = (count: count, ready: ready);
    return ready.future.timeout(_wait);
  }
}

class _ControlledDecodeProvider extends OnlineReaderImageProvider {
  _ControlledDecodeProvider(String url, OnlineReaderImageLoad load, {this.beforeDecode}) : super(url, load: load, cache: true, printError: false);

  final Future<void> Function()? beforeDecode;

  @override
  Future<ui.Codec> instantiateImageCodec(Uint8List data, ImageDecoderCallback decode) async {
    await beforeDecode?.call();
    return super.instantiateImageCodec(data, decode);
  }
}

class _TemporaryPathProvider extends PathProviderPlatform {
  _TemporaryPathProvider(this.path);

  final String path;

  @override
  Future<String> getTemporaryPath() async => path;
}
