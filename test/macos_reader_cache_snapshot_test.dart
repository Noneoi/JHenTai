import 'dart:convert';
import 'dart:io';

import 'package:extended_image/extended_image.dart' show cacheImageFolderName, keyToMd5;
import 'package:flutter/painting.dart' show debugNetworkImageHttpClientProvider;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/pages/read/layout/base/single_image_save.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:path/path.dart' as p;

const _originalUrl = 'https://s.exhentai.org/image/page.png';
const _displayUrl = 'https://ehgt.org/image/page.png';
const _channel = MethodChannel('jhentai/single_image_save_as');
const _largeSize = 8 * 1024 * 1024;
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a8X8AAAAASUVORK5CYII=');

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory root;

  setUp(() async {
    final previous = pathService;
    root = await Directory.systemTemp.createTemp('jhentai-reader-cache-');
    pathService = PathService()..tempDir = root;
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_channel, null);
      pathService = previous;
      await root.delete(recursive: true);
    });
  });

  Future<File> writeCache(String url, List<int> bytes, {bool large = false}) async {
    final cache = File(p.join(root.path, cacheImageFolderName, keyToMd5(url)));
    await cache.parent.create(recursive: true);
    await cache.writeAsBytes(bytes);
    if (large) {
      final file = await cache.open(mode: FileMode.append);
      await file.truncate(_largeSize);
      await file.close();
    }
    return cache;
  }

  Future<void> expectOnlineFallback(({String url, List<String> requests}) server) async {
    await withPreparedOnlineSingleImageSave(
      url: server.url,
      fileNameStem: 'page',
      use: (image) async {
        expect(image.fileName, 'page.png');
        expect(await File(image.sourcePath).readAsBytes(), _png);
      },
    );

    expect(server.requests, ['/page.png']);
    expect(await root.list().map((entry) => p.basename(entry.path)).toList(), [cacheImageFolderName]);
  }

  group('macOS cache snapshots', skip: !Platform.isMacOS, () {
    test('copies a large cached image when the host cannot make a snapshot', () async {
      final cache = await writeCache(_displayUrl, _png, large: true);
      late File staged;

      final saved = await withPreparedOnlineSingleImageSave(
        url: _originalUrl,
        fileNameStem: 'page',
        use: (image) async {
          staged = File(image.sourcePath);
          expect(await staged.length(), _largeSize);
          expect(await FileSystemEntity.identical(staged.path, cache.path), isFalse);
          await cache.parent.delete(recursive: true);
          final reader = await staged.open();
          expect(await reader.read(_png.length), _png);
          await reader.close();
          return false;
        },
      );

      expect(saved, isFalse);
      expect(await staged.parent.exists(), isFalse);
    });

    for (final removeCache in [false, true]) {
      test(removeCache ? 'uses the other cache URL when the display entry disappears' : 'discards a bad read-only snapshot', () async {
        final display = await writeCache(_displayUrl, utf8.encode('<html>bad response</html>'), large: true);
        await writeCache(_originalUrl, _png);
        var clones = 0;
        messenger.setMockMethodCallHandler(_channel, (call) async {
          expect(call.method, 'cloneCache');
          expect(call.arguments['cachePath'], display.path);
          clones++;
          if (removeCache) {
            await display.delete();
            return false;
          }
          final staged = await display.copy(call.arguments['stagingPath'] as String);
          expect((await Process.run('/bin/chmod', ['400', staged.path])).exitCode, 0);
          return true;
        });

        await withPreparedOnlineSingleImageSave(
          url: _originalUrl,
          fileNameStem: 'page',
          use: (image) async {
            expect(await File(image.sourcePath).readAsBytes(), _png);
          },
        );

        expect(clones, 1);
        expect(await root.list().map((entry) => p.basename(entry.path)).toList(), [cacheImageFolderName]);
      });
    }

    test('a readable cache reports a staging permission error without an HTTP request', () async {
      final server = await _serveImage(status: HttpStatus.serviceUnavailable);
      final cache = await writeCache(server.url, _png);
      pathService.tempDir = _StagingDirectory(root);

      await expectLater(
        withPreparedOnlineSingleImageSave(
          url: server.url,
          fileNameStem: 'page',
          use: (_) async => fail('An unwritable staging directory cannot produce a prepared image'),
        ),
        throwsA(isA<PathAccessException>().having((error) => error.osError?.errorCode, 'errno', 13)),
      );

      expect(server.requests, isEmpty);
      expect(await cache.readAsBytes(), _png);
      expect(await root.list().map((entry) => p.basename(entry.path)).toList(), [cacheImageFolderName]);
    });

    test('a missing staged image after cloning reports the staging error without an HTTP request', () async {
      final server = await _serveImage(status: HttpStatus.serviceUnavailable);
      await writeCache(server.url, _png, large: true);
      late String stagedPath;
      messenger.setMockMethodCallHandler(_channel, (call) async {
        stagedPath = call.arguments['stagingPath'] as String;
        return true;
      });

      await expectLater(
        withPreparedOnlineSingleImageSave(url: server.url, fileNameStem: 'page', use: (_) async => fail('A missing staged file cannot be saved')),
        throwsA(isA<PathNotFoundException>().having((error) => error.path == stagedPath, 'staged path', isTrue)),
      );

      expect(server.requests, isEmpty);
      expect(await File(stagedPath).parent.exists(), isFalse);
    });

    test('a staging read error survives a later failure while removing the staging directory', () async {
      final server = await _serveImage(status: HttpStatus.serviceUnavailable);
      final cache = await writeCache(server.url, _png, large: true);
      File? staged;
      addTearDown(() async {
        final parent = staged?.parent;
        if (parent != null && await parent.exists()) {
          await _chmod(parent, '700');
        }
      });
      messenger.setMockMethodCallHandler(_channel, (call) async {
        final snapshot = await cache.copy(call.arguments['stagingPath'] as String);
        staged = snapshot;
        await _chmod(snapshot, '000');
        await _chmod(snapshot.parent, '500');
        return true;
      });

      await expectLater(
        withPreparedOnlineSingleImageSave(url: server.url, fileNameStem: 'page', use: (_) async => fail('An unreadable staged image cannot be saved')),
        throwsA(
          isA<PathAccessException>()
              .having((error) => error.path == staged?.path, 'staged path', isTrue)
              .having((error) => error.osError?.errorCode, 'errno', 13),
        ),
      );

      expect(server.requests, isEmpty);
      expect(await staged!.exists(), isTrue);
    });

    test('an invalid cache can fall back to an online image', () async {
      final server = await _serveImage();
      const invalid = '<html>bad response</html>';
      final cache = await writeCache(server.url, utf8.encode(invalid));
      await _chmod(cache, '400');

      await expectOnlineFallback(server);

      expect(await cache.readAsString(), invalid);
    });

    test('an unreadable cache can fall back to an online image', () async {
      final server = await _serveImage();
      final cache = await writeCache(server.url, _png);
      await _chmod(cache, '000');

      await expectOnlineFallback(server);
    });

    test('a cache entry removed during cloning can fall back to an online image', () async {
      final server = await _serveImage();
      final cache = await writeCache(server.url, _png, large: true);
      messenger.setMockMethodCallHandler(_channel, (call) async {
        await cache.delete();
        return false;
      });

      await expectOnlineFallback(server);
    });
  });
}

Future<({String url, List<String> requests})> _serveImage({int status = HttpStatus.ok}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = _SocketAccess().createHttpClient(null)..findProxy = (_) => 'DIRECT';
  final previousClient = debugNetworkImageHttpClientProvider;
  debugNetworkImageHttpClientProvider = () => client;
  addTearDown(() async {
    debugNetworkImageHttpClientProvider = previousClient;
    client.close(force: true);
    await server.close(force: true);
  });

  final requests = <String>[];
  server.listen((request) async {
    requests.add(request.uri.path);
    request.response.statusCode = status;
    request.response.add(_png);
    await request.response.close();
  });
  return (url: 'http://127.0.0.1:${server.port}/page.png', requests: requests);
}

Future<void> _chmod(FileSystemEntity entity, String mode) async {
  final result = await Process.run('/bin/chmod', [mode, entity.path]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
}

class _SocketAccess extends HttpOverrides {}

class _StagingDirectory implements Directory {
  _StagingDirectory(this.root);

  final Directory root;

  @override
  String get path => root.path;

  @override
  Future<Directory> createTemp([String? prefix]) async {
    final directory = await root.createTemp(prefix);
    await _chmod(directory, '500');
    return directory;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
