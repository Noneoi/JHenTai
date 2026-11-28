import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';

/// Hashes exactly [length] bytes supplied by [read] in a reusable native buffer.
String hashGalleryRepairPage(int length, int bufferSize, void Function(ffi.Pointer<ffi.Uint8> buffer, int count, int offset) read) =>
    using((arena) {
      final buffer = arena<ffi.Uint8>(length < bufferSize ? length : bufferSize);

      void readChunks(void Function(int count) update) {
        for (int offset = 0; offset < length;) {
          final remaining = length - offset;
          final count = remaining < bufferSize ? remaining : bufferSize;
          read(buffer, count, offset);
          update(count);
          offset += count;
        }
      }

      final native = _commonCrypto;
      if (native != null) {
        final context = arena<_CommonCryptoSha256Context>();
        const digestLength = 32;
        final digest = arena<ffi.Uint8>(digestLength);
        // CommonCrypto's SHA-256 streaming functions always return 1.
        native.init(context);
        readChunks((count) => native.update(context, buffer.cast(), count));
        native.finish(digest, context);
        return Digest(digest.asTypedList(digestLength)).toString();
      }

      late final Digest digest;
      final sink = sha256.startChunkedConversion(ChunkedConversionSink<Digest>.withCallback((values) => digest = values.single));
      readChunks((count) => sink.add(buffer.asTypedList(count)));
      sink.close();
      return digest.toString();
    });

final _CommonCryptoSha256? _commonCrypto = _CommonCryptoSha256.load();

class _CommonCryptoSha256 {
  _CommonCryptoSha256(ffi.DynamicLibrary system)
    : init = system
          .lookupFunction<ffi.Int Function(ffi.Pointer<_CommonCryptoSha256Context>), int Function(ffi.Pointer<_CommonCryptoSha256Context>)>(
            'CC_SHA256_Init',
          ),
      update = system
          .lookupFunction<
            ffi.Int Function(ffi.Pointer<_CommonCryptoSha256Context>, ffi.Pointer<ffi.Void>, ffi.Uint32),
            int Function(ffi.Pointer<_CommonCryptoSha256Context>, ffi.Pointer<ffi.Void>, int)
          >('CC_SHA256_Update'),
      finish = system
          .lookupFunction<
            ffi.Int Function(ffi.Pointer<ffi.Uint8>, ffi.Pointer<_CommonCryptoSha256Context>),
            int Function(ffi.Pointer<ffi.Uint8>, ffi.Pointer<_CommonCryptoSha256Context>)
          >('CC_SHA256_Final');

  final int Function(ffi.Pointer<_CommonCryptoSha256Context>) init;
  final int Function(ffi.Pointer<_CommonCryptoSha256Context>, ffi.Pointer<ffi.Void>, int) update;
  final int Function(ffi.Pointer<ffi.Uint8>, ffi.Pointer<_CommonCryptoSha256Context>) finish;

  static _CommonCryptoSha256? load() {
    if (!Platform.isMacOS) {
      return null;
    }
    try {
      // libSystem re-exports CommonCrypto on macOS.
      return _CommonCryptoSha256(ffi.DynamicLibrary.process());
    } on ArgumentError {
      // A missing symbol leaves the Dart implementation available.
      return null;
    }
  }
}

// Public CC_SHA256_CTX from CommonCrypto/CommonDigest.h on arm64 and x86_64.
final class _CommonCryptoSha256Context extends ffi.Struct {
  @ffi.Array(2)
  external ffi.Array<ffi.Uint32> count;
  @ffi.Array(8)
  external ffi.Array<ffi.Uint32> hash;
  @ffi.Array(16)
  external ffi.Array<ffi.Uint32> workBuffer;
}
