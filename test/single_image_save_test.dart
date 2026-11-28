import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/painting.dart' show debugNetworkImageHttpClientProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/exception/eh_image_exception.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/layout/base/single_image_save.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart';

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a8X8AAAAASUVORK5CYII=');

final _webp = base64Decode('UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA==');
const _fixtures = 'test/fixtures/single_image_save';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temporaryDirectory;

  setUp(() async {
    final previousPathService = pathService;
    final previousRequest = ehRequest;
    temporaryDirectory = await Directory.systemTemp.createTemp('single_image_save_test-');
    pathService = PathService()..tempDir = temporaryDirectory;
    addTearDown(() async {
      pathService = previousPathService;
      ehRequest = previousRequest;
      await temporaryDirectory.delete(recursive: true);
    });
  });

  test('a resampled image uses the display cache and leaves it intact after cancellation', () async {
    const url = 'https://s.exhentai.org/image/.png?test=1';
    const displayUrl = 'https://ehgt.org/image/.png?test=1';
    final cache = File(join(temporaryDirectory.path, cacheImageFolderName, keyToMd5(displayUrl)));
    await cache.parent.create();
    await cache.writeAsBytes(_png);
    late File stagedImage;

    final saved = await withPreparedOnlineSingleImageSave(
      url: url,
      fileNameStem: '123_token_0',
      use: (image) async {
        expect(image.fileName, '123_token_0.png');
        stagedImage = File(image.sourcePath);
        expect(await stagedImage.readAsBytes(), _png);
        return false;
      },
    );

    expect(saved, isFalse);
    expect(await stagedImage.parent.exists(), isFalse);
    expect(await cache.readAsBytes(), _png);
  });

  test('a resampled save discards a partial response and can retry through a gzip redirect', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = _SocketAccess().createHttpClient(null)
      ..autoUncompress = false
      ..findProxy = (_) => 'DIRECT';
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
      final response = request.response;
      if (requests.length == 1) {
        final socket = await response.detachSocket(writeHeaders: false);
        socket.add(ascii.encode('HTTP/1.1 200 OK\r\nContent-Length: ${_png.length}\r\nConnection: close\r\n\r\n'));
        socket.add(_png.sublist(0, 16));
        await socket.close();
      } else if (request.uri.path == '/page.jpg') {
        await response.redirect(Uri.parse('/redirected.php'));
      } else {
        final compressed = gzip.encode(_png);
        response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
        response.contentLength = compressed.length;
        response.add(compressed);
        await response.close();
      }
    });

    Future<bool> save(Future<bool> Function(PreparedSingleImageSave) use) =>
        withPreparedOnlineSingleImageSave(url: 'http://127.0.0.1:${server.port}/page.jpg', fileNameStem: '123_token_0', use: use);

    await expectLater(
      save((_) async => fail('A partial response must never reach the save panel')),
      throwsA(isA<StateError>().having((error) => error.message, 'message', 'Could not load the online image')),
    );
    expect(requests, ['/page.jpg']);
    expect(temporaryDirectory.listSync(), isEmpty);

    expect(
      await save((image) async {
        expect(image.fileName, '123_token_0.png');
        expect(await File(image.sourcePath).readAsBytes(), _png);
        return true;
      }),
      isTrue,
    );
    expect(requests, ['/page.jpg', '/page.jpg', '/redirected.php']);
    expect(temporaryDirectory.listSync(), isEmpty);
  });

  test('a local image keeps its stem and uses its actual format', () async {
    final source = File(join(temporaryDirectory.path, '第 1 页.jpg'));
    await source.writeAsBytes(_png);

    final archive = await prepareLocalSingleImageSave(source);
    expect(archive.fileName, '第 1 页.png');
    expect(archive.sourcePath, source.path);
    final downloaded = await prepareLocalSingleImageSave(source, fileNameStem: '123_token_0');
    expect(downloaded.fileName, '123_token_0.png');
    expect(await source.readAsBytes(), _png);
  });

  test('a local file with a known image extension still needs an image signature', () async {
    final source = File(join(temporaryDirectory.path, '001.jpg'));
    await source.writeAsString('<html>no image</html>');

    await expectLater(prepareLocalSingleImageSave(source), throwsFormatException);
    expect(await source.readAsString(), '<html>no image</html>');
  });

  test(
    'encoded AVIF and HEIF images are recognized by major or compatible brands',
    () async {
      // Both fixtures contain an encoded 8×8 image and have a compatible brand matching their major brand.
      final avif = await File('$_fixtures/still.avif').readAsBytes();
      final heic = await File('$_fixtures/still.heic').readAsBytes();
      final compatibleAvif = Uint8List.fromList(avif)..setRange(8, 12, 'mif1'.codeUnits);
      final compatibleHeic = Uint8List.fromList(heic)..setRange(8, 12, 'mif1'.codeUnits);
      final genericHeif = Uint8List.fromList(compatibleHeic)..setRange(32, 36, 'mif1'.codeUnits);
      final source = File(join(temporaryDirectory.path, 'page.jpg'));

      for (final (data, suffix) in [
        (avif, 'avif'),
        (heic, 'heic'),
        (compatibleAvif, 'avif'),
        (compatibleHeic, 'heic'),
        (genericHeif, 'heif'),
      ]) {
        await source.writeAsBytes(data);
        final prepared = await prepareLocalSingleImageSave(source);
        expect(prepared.fileName, 'page.$suffix');
        expect(await File(prepared.sourcePath).readAsBytes(), data);
      }

      // A complete ftyp followed by EOF or error HTML has no image boxes.
      final boxLength = ByteData.sublistView(avif).getUint32(0);
      final headerOnly = avif.sublist(0, boxLength);
      for (final data in [headerOnly, [...headerOnly, ...utf8.encode('<html>error</html>')]]) {
        await source.writeAsBytes(data);
        await expectLater(prepareLocalSingleImageSave(source), throwsFormatException);
      }
    },
  );

  test(
    'WebP signatures and legitimate binary or text fallback formats remain usable',
    () async {
      final tga = await File('$_fixtures/still.tga').readAsBytes();
      final svg = utf8.encode(
        '<?xml version="1.0"?><!-- image --><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"/>',
      );
      for (final (name, data, savedName) in [
        ('page.jpg', _webp, 'page.webp'),
        ('page.tga', tga, 'page.tga'),
        ('page.svg', svg, 'page.svg'),
      ]) {
        final source = await File(
          join(temporaryDirectory.path, name),
        ).writeAsBytes(data);
        final prepared = await prepareLocalSingleImageSave(source);
        expect(prepared.fileName, savedName);
        expect(await File(prepared.sourcePath).readAsBytes(), data);
      }
    },
  );

  for (final (fileName, mediaType, errorBody) in [
    (
      'original.php',
      'image/avif',
      '\ufeff  <!DOCTYPE html><html>Upstream unavailable</html>',
    ),
    (
      'original.avif',
      'application/octet-stream',
      '<html>Upstream unavailable</html>',
    ),
    ('original.php', 'image/x-tga', '{"error":"Upstream unavailable"}'),
    ('original.svg', 'image/svg+xml', '<html><body><svg/></body></html>'),
  ]) {
    test(
      'rejects an error response from $fileName ($mediaType) and allows the next save',
      () async {
        final avif = await File('$_fixtures/still.avif').readAsBytes();
        var attempts = 0;
        var panelCalls = 0;
        final output = File(join(temporaryDirectory.path, 'chosen.avif'));
        ehRequest = _OriginalImageRequest((url, file) async {
          if (attempts++ == 0) {
            await file.writeAsString(errorBody);
            return _response(url, mediaType);
          }
          await file.writeAsBytes(avif);
          return _response(url, 'application/octet-stream');
        });

        Future<void> save() => withPreparedOnlineSingleImageSave(
              url: 'https://example.invalid/$fileName',
              fileNameStem: '123_token_0_original',
              refreshOriginalUrl: () async => fail('An unknown error does not refresh the original URL'),
              use: (image) async {
                panelCalls++;
                expect(image.fileName, '123_token_0_original.avif');
                await File(image.sourcePath).copy(output.path);
              },
            );

        await expectLater(save(), throwsFormatException);
        expect(panelCalls, 0);
        expect(temporaryDirectory.listSync(), isEmpty);

        await save();
        expect(panelCalls, 1);
        expect(await output.readAsBytes(), avif);
        expect(temporaryDirectory.listSync().map((entry) => entry.path), [
          output.path,
        ]);
      },
    );
  }

  test(
    'an original quota response mislabeled as HEIC preserves the site error',
    () async {
      ehRequest = _OriginalImageRequest((url, file) async {
        await file.writeAsString(
          '<html>You have reached the image limit, and do not have sufficient GP to buy a download quota.</html>',
        );
        return _response(url, 'image/heic');
      });

      await expectLater(
        withPreparedOnlineSingleImageSave(
          url: 'https://example.invalid/original.heic',
          fileNameStem: '123_token_0_original',
          refreshOriginalUrl: () async => fail('A quota error does not refresh the original URL'),
          use: (_) async => fail('A quota error must never reach the save panel'),
        ),
        throwsA(
          isA<EHImageException>()
              .having(
                (error) => error.type,
                'type',
                EHImageExceptionType.peakHours,
              )
              .having(
                (error) => error.operation,
                'operation',
                EHImageExceptionAfterOperation.pauseAll,
              ),
        ),
      );
      expect(temporaryDirectory.listSync(), isEmpty);
    },
  );

  test('an expired original URL is refreshed and an extensionless response keeps its image bytes', () async {
    const originalUrl = 'https://example.invalid/original.php';
    const refreshedUrl = 'https://example.invalid/original.php?refresh=1';
    final requests = <String>[];
    ehRequest = _OriginalImageRequest((url, file) async {
      requests.add(url);
      if (url == originalUrl) {
        await file.writeAsString('<html>Invalid token</html>');
        return _response(url, 'image/avif');
      }
      await file.writeAsBytes(_png);
      return _response(url, 'application/octet-stream');
    });

    final output = File(join(temporaryDirectory.path, 'chosen.png'));
    await withPreparedOnlineSingleImageSave(
      url: originalUrl,
      fileNameStem: '123_token_0_original',
      refreshOriginalUrl: () async => refreshedUrl,
      use: (image) async {
        expect(image.fileName, '123_token_0_original.png');
        await File(image.sourcePath).copy(output.path);
      },
    );

    expect(requests, [originalUrl, refreshedUrl]);
    expect(await output.readAsBytes(), _png);
    expect(temporaryDirectory.listSync().map((entry) => entry.path), [output.path]);
  });

  test('partial original download and destination failure each clean up before the next attempt', () async {
    const url = 'https://example.invalid/original.php';
    var attempts = 0;
    ehRequest = _OriginalImageRequest((url, file) async {
      if (attempts++ == 0) {
        await file.writeAsString('partial download');
        throw const FileSystemException('Simulated interrupted download');
      }
      await file.writeAsBytes(_png);
      return _response(url, 'image/png');
    });

    Future<bool> save(Future<bool> Function(PreparedSingleImageSave) use) {
      return withPreparedOnlineSingleImageSave(url: url, fileNameStem: '123_token_0_original', refreshOriginalUrl: () async => null, use: use);
    }

    await expectLater(save((_) async => fail('The panel must wait for a complete source')), throwsA(isA<FileSystemException>()));
    expect(temporaryDirectory.listSync(), isEmpty);

    await expectLater(save((_) async => throw const FileSystemException('Simulated destination failure')), throwsA(isA<FileSystemException>()));
    expect(temporaryDirectory.listSync(), isEmpty);

    expect(await save((image) async => await File(image.sourcePath).exists()), isTrue);
    expect(temporaryDirectory.listSync(), isEmpty);
  });

  test('a repeated original-image error stops before opening a panel', () async {
    var attempts = 0;
    var refreshes = 0;
    const url = 'https://example.invalid/original.php';
    ehRequest = _OriginalImageRequest((url, file) async {
      attempts++;
      await file.writeAsString('<html>Invalid token</html>');
      return _response(url, 'text/html');
    });

    await expectLater(
      withPreparedOnlineSingleImageSave(
        url: url,
        fileNameStem: '123_token_0_original',
        refreshOriginalUrl: () async {
          refreshes++;
          return '$url?refresh=$refreshes';
        },
        use: (_) async => fail('Error HTML must never reach the save panel'),
      ),
      throwsFormatException,
    );
    expect(attempts, 2);
    expect(refreshes, 1);
    expect(temporaryDirectory.listSync(), isEmpty);
  });
}

class _SocketAccess extends HttpOverrides {}

Response<dynamic> _response(String url, String contentType) {
  final headers = Headers()..set(Headers.contentTypeHeader, contentType);
  return Response(
    requestOptions: RequestOptions(path: url),
    headers: headers,
    statusCode: 200,
  );
}

class _OriginalImageRequest extends EHRequest {
  _OriginalImageRequest(this.respond);

  final Future<Response<dynamic>> Function(String, File) respond;

  @override
  Future<T> download<T>({
    required String url,
    required String path,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
    bool appendMode = false,
    bool preserveHeaderCase = true,
    int? receiveTimeout,
    String? range,
    bool deleteOnError = true,
    HtmlParser<T>? parser,
  }) async {
    return await respond(url, File(path)) as T;
  }
}
