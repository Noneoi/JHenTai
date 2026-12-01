import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_original_pages.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/macos_reader_page_files.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:path/path.dart' as p;

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a8X8AAAAASUVORK5CYII=');

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory root;
  late List<String> clipboardCalls;
  late void Function(List<Object?> pages) onPrepareClipboard;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('original-reader-pages-');
    final previous = pathService;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    clipboardCalls = [];
    onPrepareClipboard = (_) {};
    messenger.setMockMethodCallHandler(macosReaderPageOperations, (call) async {
      switch (call.method) {
        case 'fileStamps':
          return [for (final path in (call.arguments as List).cast<String>()) await _stamp(File(path))];
        case 'prepareClipboard':
          clipboardCalls.add(call.method);
          onPrepareClipboard(call.arguments as List);
          return {'id': 'fixture'};
        case 'discardClipboard':
          clipboardCalls.add(call.method);
          expect(call.arguments, 'fixture');
          return null;
        default:
          fail('Unexpected native call: ${call.method}');
      }
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(macosReaderPageOperations, null);
      pathService = previous;
      await root.delete(recursive: true);
    });
  });

  ReadPageLogic open(ReadMode mode, List<GalleryImage> images) {
    final reader = ReadPageLogic(
      readPageInfo: ReadPageInfo(
        mode: mode,
        gid: mode == ReadMode.online ? 420 : null,
        galleryTitle: 'Synthetic book',
        initialIndex: 0,
        pageCount: images.length,
        readProgressRecordStorageKey: 'fixture',
        images: images,
        useSuperResolution: false,
      ),
    );
    addTearDown(() {
      reader.closeOnlineReader();
      reader.state.dispose();
    });
    return reader;
  }

  File file(String name) => File(p.join(root.path, name));

  test('the selected revisions are sorted and discarded when cancelled or removed', () async {
    const names = ['incorrect.jpg', 'missing.png', 'last.png'];
    final images = [for (final name in names) GalleryImage(url: '', path: name)];
    await file(names.first).writeAsBytes(_png);
    await file(names.last).writeAsBytes(_png);
    final originals = open(ReadMode.local, images).originalPages;
    final available = await originals.available([2, 0, 1, 30]);
    expect(available[1]!.status, ReaderOriginalPageStatus.unavailable);
    expect(available[30]!.status, ReaderOriginalPageStatus.unavailable);
    final last = available[2]!.page!;
    final first = available[0]!.page!;
    expect(first.identity, (await originals.inspect(0)).page!.identity);

    var cancelled = false;
    onPrepareClipboard = (inputs) {
      expect(inputs.map((image) => (image as Map)['index']), [0, 2]);
      expect(inputs.map((image) => (image as Map)['name']), ['page-0001.png', 'page-0003.png']);
      cancelled = true;
    };
    final abandoned = await originals.copy([last, first, first], isCancelled: () => cancelled);
    expect(abandoned.status, ReaderPageCopyStatus.cancelled);
    expect(clipboardCalls, ['prepareClipboard', 'discardClipboard']);

    onPrepareClipboard = (_) => images.removeLast();
    final changed = await originals.copy([last, first]);
    expect(changed.status, ReaderPageCopyStatus.changed);
    expect(changed.pageIndex, 2);
    expect(clipboardCalls, ['prepareClipboard', 'discardClipboard', 'prepareClipboard', 'discardClipboard']);
  }, skip: !ReaderOriginalPages.isSupported);

  test('an online page needs cache provenance from this reader and the matching file revision', () async {
    const url = 'https://example.invalid/body.png';
    final source = await file('cache-without-extension').writeAsBytes(_png);
    final image = GalleryImage(url: url);
    final reader = open(ReadMode.online, [image]);
    final originals = reader.originalPages;
    reader.state.images[0] = image;
    expect((await originals.inspect(0)).status, ReaderOriginalPageStatus.unavailable);

    final stamp = (await _stamp(source))!.first;
    originals.rememberOnline(0, image, 'https://example.invalid/thumbnail.png', source, (revision: stamp, contentId: stamp));
    expect((await originals.inspect(0)).status, ReaderOriginalPageStatus.unavailable);
    originals.rememberOnline(0, image, url, source, (revision: stamp, contentId: stamp));
    final ready = (await originals.inspect(0)).page!;
    final another = open(ReadMode.online, [image]);
    another.state.images[0] = image;
    expect((await another.originalPages.inspect(0)).status, ReaderOriginalPageStatus.unavailable);
    expect((await another.originalPages.copy([ready])).status, ReaderPageCopyStatus.changed);

    late File snapshot;
    final extracted = await originals.withStaged(ready, (file) async {
      snapshot = file;
      expect(p.extension(file.path), '.png');
      expect(await file.readAsBytes(), _png);
      expect(await FileSystemEntity.identical(file.path, source.path), isFalse);
      await source.writeAsBytes([..._png, 0]);
      return 'stale local result';
    });
    expect(extracted.status, ReaderOriginalPageStatus.changed);
    expect(await snapshot.exists(), isFalse);
    expect((await originals.inspect(0)).status, ReaderOriginalPageStatus.changed);

    reader.state.images[0] = GalleryImage(url: url);
    originals.rememberOnline(0, image, url, source, (revision: stamp, contentId: stamp));
    expect(ready.isCurrent, isFalse);
    expect((await originals.inspect(0)).status, ReaderOriginalPageStatus.unavailable);
  }, skip: !ReaderOriginalPages.isSupported);
}

Future<List<String>?> _stamp(File path) async {
  if (!await path.exists()) {
    return null;
  }
  final key = base64Encode(await path.readAsBytes());
  return [key, key];
}
