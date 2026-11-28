import 'dart:convert';
import 'dart:io';

import 'package:extended_image/extended_image.dart' show cacheImageFolderName, keyToMd5;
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
  });
}
