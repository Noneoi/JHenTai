import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/online_reader_image.dart';
import 'package:path/path.dart' as path;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _idle = Duration(milliseconds: 240);
const _wait = Duration(seconds: 5);
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGOY/B8AAigBk9fAOzkAAAAASUVORK5CYII=');
final _otherPng = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQ8r34HwAENQJI6uOmaAAAAABJRU5ErkJggg==');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ImageServer server;
  late Directory cache;
  late HttpClient client;

  setUp(() async {
    server = await _ImageServer.start();
    cache = await Directory.systemTemp.createTemp('jhentai-reader-test-');
    client = _SocketAccess().createHttpClient(null)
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

  test('leaving during redirected headers invalidates the pending load and discards the late body', () async {
    final redirectTarget = await _ImageServer.start();
    addTearDown(redirectTarget.close);
    final url = server.url('/leave-redirect.png');
    final owner = location();
    final image = _ResolvedImage(provider(url, owner));
    final expectedCancellation = expectLater(image.finished, throwsA(isA<OperationCanceledError>()));
    final first = await server.next();
    first.headers(0, status: '302 Found', extra: 'Location: ${redirectTarget.url('/late.png')}\r\n');
    await first.flush();

    final redirected = await redirectTarget.next();
    owner.cancel();
    await expectedCancellation;
    redirected.headers(_png.length);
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

  test('a cancelled decode cannot overwrite the fresh generation or its disk cache', () async {
    final url = server.url('/refresh.png');
    final load = location();
    final releaseDecode = Completer<void>();
    final decoding = Completer<void>();
    final old = _ResolvedImage(_ControlledDecodeProvider(url, load, beforeDecode: () async {
      decoding.complete();
      await releaseDecode.future;
    }).imageProvider());
    final expectedCancellation = expectLater(old.finished, throwsA(isA<OperationCanceledError>()));
    await (await server.next()).complete(_png);
    await decoding.future.timeout(_wait);
    load.cancel();

    final fresh = _ResolvedImage(_ControlledDecodeProvider(url, location()).imageProvider());
    await (await server.next()).complete(_otherPng);
    await fresh.finished;
    releaseDecode.complete();
    await expectedCancellation;
    expect(await cacheFile(url).readAsBytes(), _otherPng);
    expect(await cache.list().map((entry) => path.basename(entry.path)).toList(), [cacheImageFolderName]);
  });

  test('redirects use the supplied proxy and compressed bytes report real progress', () async {
    const origin = 'http://reader-fixture.invalid';
    client.findProxy = (_) => 'PROXY 127.0.0.1:${server.port}';
    final image = _ResolvedImage(provider('$origin/redirect.png', location()));
    final redirect = await server.next();
    expect(redirect.target, '$origin/redirect.png');
    redirect.headers(0, status: '302 Found', extra: 'Location: /body.png?resolved\r\n');
    await redirect.flush();

    final body = await server.next();
    expect(body.target, '$origin/body.png?resolved');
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
  _ResolvedImage(ImageProvider<Object> provider) : stream = provider.resolve(ImageConfiguration.empty) {
    _listener = ImageStreamListener(
      (info, synchronousCall) {
        info.dispose();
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
  late final ImageStreamListener _listener;
  ({int count, Completer<void> ready})? _awaitingBytes;

  Future<void> get finished => _finished.future.timeout(_wait);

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

class _ImageServer {
  _ImageServer(this._server) {
    _server.listen(_accept);
  }

  static Future<_ImageServer> start() async => _ImageServer(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  final ServerSocket _server;
  final _requests = StreamController<_ImageRequest>();
  late final _incoming = StreamIterator(_requests.stream);
  final _sockets = <Socket>{};
  final targets = <String>[];

  int get port => _server.port;

  String url(String target) => 'http://127.0.0.1:${_server.port}$target';

  void _accept(Socket socket) {
    _sockets.add(socket);
    final closed = Completer<void>();
    void peerClosed() {
      if (!closed.isCompleted) {
        closed.complete();
      }
      _sockets.remove(socket);
      socket.destroy();
    }

    var pending = '';
    socket.listen(
      (bytes) {
        pending += ascii.decode(bytes);
        const endOfHeader = '\r\n\r\n';
        var end = pending.indexOf(endOfHeader);
        while (end >= 0) {
          final target = pending.substring(0, pending.indexOf('\r\n')).split(' ')[1];
          pending = pending.substring(end + endOfHeader.length);
          end = pending.indexOf(endOfHeader);
          targets.add(target);
          _requests.add(_ImageRequest(target, socket, closed.future));
        }
      },
      onError: (Object error, StackTrace stack) => peerClosed(),
      onDone: peerClosed,
    );
  }

  Future<_ImageRequest> next() async {
    if (!await _incoming.moveNext().timeout(_wait)) {
      throw StateError('Loopback server stopped before the next GET');
    }
    return _incoming.current;
  }

  Future<void> close() async {
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    await _server.close();
    await _incoming.cancel();
    unawaited(_requests.close());
  }
}

class _ImageRequest {
  const _ImageRequest(this.target, this.socket, this.peerClosed);

  final String target;
  final Socket socket;
  final Future<void> peerClosed;

  void headers(int length, {String status = '200 OK', String extra = ''}) {
    socket.add(ascii.encode('HTTP/1.1 $status\r\nContent-Length: $length\r\nContent-Type: image/png\r\n$extra\r\n'));
  }

  Future<void> flush() => socket.flush();

  Future<void> write(List<int> bytes) {
    socket.add(bytes);
    return flush();
  }

  Future<void> complete(List<int> bytes) {
    headers(bytes.length);
    return write(bytes);
  }
}

class _TemporaryPathProvider extends PathProviderPlatform {
  _TemporaryPathProvider(this.path);

  final String path;

  @override
  Future<String> getTemporaryPath() async => path;
}

class _SocketAccess extends HttpOverrides {}
