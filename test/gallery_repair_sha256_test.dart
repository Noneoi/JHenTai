import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/gallery_download/gallery_repair_sha256.dart';

const _bufferSize = 1024 * 1024;

void main() {
  test('gallery repair SHA-256 matches known digests', () {
    expect(
      hashGalleryRepairPage(0, _bufferSize, (buffer, count, offset) => fail('Empty input should never be read')),
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    );
    expect(
      hashGalleryRepairPage(3, _bufferSize, (buffer, count, offset) => buffer.asTypedList(count).setAll(0, [97, 98, 99])),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });

  test('gallery repair SHA-256 reads the exact range in bounded chunks', () {
    final bytes = Uint8List.fromList(List.generate(2 * _bufferSize + 8, (index) => (index * 29 + (index >> 15)) & 255));
    for (final length in [1, 55, 56, 63, 64, 65, _bufferSize - 1, _bufferSize, _bufferSize + 1, bytes.length - 1]) {
      int nextOffset = 0;
      final digest = hashGalleryRepairPage(length, _bufferSize, (buffer, count, offset) {
        expect(offset, nextOffset);
        expect(count, inInclusiveRange(1, _bufferSize));
        buffer.asTypedList(count).setRange(0, count, bytes, offset);
        nextOffset += count;
      });
      expect(nextOffset, length);
      expect(digest, sha256.convert(Uint8List.sublistView(bytes, 0, length)).toString(), reason: '$length bytes');
    }
  });

  test('gallery repair SHA-256 propagates a read error and can retry', () {
    const readError = FileSystemException('gallery page copy ended early');
    final bytes = Uint8List(_bufferSize + 1);
    void read(Pointer<Uint8> buffer, int count, int offset) => buffer.asTypedList(count).setRange(0, count, bytes, offset);

    expect(
      () => hashGalleryRepairPage(bytes.length, _bufferSize, (buffer, count, offset) {
        if (offset != 0) {
          throw readError;
        }
        read(buffer, count, offset);
      }),
      throwsA(same(readError)),
    );
    expect(hashGalleryRepairPage(bytes.length, _bufferSize, read), sha256.convert(bytes).toString());
  });
}
