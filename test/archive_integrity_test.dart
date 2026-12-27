import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/archive_util.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, output;
  late File input;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('jhentai-zip-check-');
    output = root.createTempSync('extract-');
    input = File(p.join(root.path, 'sample.zip'));
    addTearDown(() => root.delete(recursive: true));
  });

  void pack(Map<String, List<int>> files, {bool compress = true}) {
    final archive = Archive();
    for (final entry in files.entries) {
      archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value)..compress = compress);
    }
    input.writeAsBytesSync(ZipEncoder().encode(archive)!);
  }

  test('an existing file is never replaced by gallery extraction', () async {
    final file = File(p.join(output.path, '1.jpg'))..writeAsStringSync('mine');
    pack({'1.jpg': [1, 2]});
    expect(await extractZipArchive(input.path, output.path), isFalse);
    expect(file.readAsStringSync(), 'mine');
  });

  test('two names normalized to one page cannot be counted as a complete archive', () async {
    pack({'1.jpg': [1], './1.jpg': [2]});
    expect(await extractZipArchive(input.path, output.path), isFalse);
    expect(input.existsSync(), isTrue);
  });

  test('case variants follow the actual volume without merging two pages', () async {
    File(p.join(root.path, 'Probe')).createSync();
    final distinct = !File(p.join(root.path, 'probe')).existsSync();
    pack({'Page.jpg': [1, 2], 'page.jpg': [3]});
    expect(await extractZipArchive(input.path, output.path), distinct);
    if (distinct) {
      expect(File(p.join(output.path, 'Page.jpg')).readAsBytesSync(), [1, 2]);
      expect(File(p.join(output.path, 'page.jpg')).readAsBytesSync(), [3]);
    }
    expect(input.existsSync(), isTrue);
  });

  test('a damaged stored page fails the ZIP checksum even when its length still matches', () async {
    final sample = utf8.encode('SYNTHETIC-PAGE-PAYLOAD');
    pack({'1.png': sample}, compress: false);
    final data = input.readAsBytesSync();
    final index = latin1.decode(data).indexOf(latin1.decode(sample));
    expect(index, greaterThan(0));
    data[index] ^= 1;
    input.writeAsBytesSync(data);
    expect(await extractZipArchive(input.path, output.path), isFalse);
    expect(input.readAsBytesSync(), data);
  });

  test('updating an installed model can still replace an existing component', () async {
    final component = File(p.join(output.path, 'model.bin'))..writeAsBytesSync([0]);
    final adjacent = File(p.join(output.path, 'other.bin'))..writeAsBytesSync([9]);
    pack({'model.bin': [7, 8]});
    expect(await extractZipArchive(input.path, output.path, updateModel: true), isTrue);
    expect(component.readAsBytesSync(), [7, 8]);
    expect(adjacent.readAsBytesSync(), [9]);
  });

  for (final compressed in [false, true]) {
    test('valid pages, nested files and empty sidecars extract in order (compressed=$compressed)', () async {
      final sources = {'1.png': List.generate(256 * 1024 + 17, (i) => i % 256), '子目录/p.png': [2], 'empty.txt': <int>[]};
      pack(sources, compress: compressed);
      expect(await extractZipArchive(input.path, output.path), isTrue);
      for (final entry in sources.entries) {
        expect(File(p.join(output.path, entry.key)).readAsBytesSync(), entry.value);
      }
    });
  }
}
