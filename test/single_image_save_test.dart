import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/layout/base/single_image_save.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart';

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a8X8AAAAASUVORK5CYII=');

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

  test('an expired original URL is refreshed and an extensionless response keeps its image bytes', () async {
    const originalUrl = 'https://example.invalid/original.php';
    const refreshedUrl = 'https://example.invalid/original.php?refresh=1';
    final requests = <String>[];
    ehRequest = _OriginalImageRequest((url, file) async {
      requests.add(url);
      if (url == originalUrl) {
        await file.writeAsString('<html>Invalid token</html>');
        return _response(url, 'text/html; charset=utf-8');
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

Response<dynamic> _response(String url, String contentType) {
  final headers = Headers()..set(Headers.contentTypeHeader, contentType);
  return Response(
    requestOptions: RequestOptions(path: url),
    headers: headers,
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
