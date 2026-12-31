import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// Redirecting via HttpClientResponse.redirect would also send the GET
/// before the reader could recheck access after opening the next socket.
class ReaderRedirects {
  final records = <RedirectRecord>[];

  Uri next(Uri source, int status, String? location, int maximum) {
    if (location == null || records.length >= maximum) {
      throw const RedirectException('Missing redirect location or too many redirects', []);
    }
    final target = Uri.parse(location);
    final resolved = source.resolveUri(target);
    if ((!resolved.isScheme('http') && !resolved.isScheme('https')) || records.any((r) => r.location == target)) {
      throw const RedirectException('Invalid or repeated redirect', []);
    }
    records.add(RedirectRecord(status, 'GET', target));
    return resolved;
  }

  // Match dart:io's redirect boundary, including scheme and effective port.
  // The client supplies the new Host and chooses credentials for its proxy.
  static Map<String, T> headers<T>(Map<String, T> previous, Uri from, Uri to) {
    final related = from.scheme == to.scheme && from.port == to.port && (from.host == to.host || to.host.endsWith('.${from.host}'));
    return Map.of(previous)
      ..removeWhere((key, _) {
        final name = key.toLowerCase();
        if (name == 'host') {
          return from.host != to.host || from.port != to.port;
        }
        return name == 'proxy-authorization' || (!related && const {'authorization', 'www-authenticate', 'cookie', 'cookie2'}.contains(name));
      });
  }
}

const readerErrorBytes = 16 * 1024;
const readerErrorTimeout = Duration(seconds: 2);

/// A refusal may be an unlabelled text page, a broken stream, or an
/// arbitrarily large download. Neither progress nor a partial chunk restarts
/// the deadline. Retain only the prefix even when a single chunk is huge.
Future<Uint8List> readerErrorPrefix(Stream<List<int>> stream, {Future<Object?>? cancelled, Duration? timeout}) async {
  final data = BytesBuilder(copy: false);
  final done = Completer<void>();
  void finish() {
    if (!done.isCompleted) {
      done.complete();
    }
  }

  final timer = Timer(timeout != null && timeout > Duration.zero && timeout < readerErrorTimeout ? timeout : readerErrorTimeout, finish);
  final subscription = stream.listen((chunk) {
    final remaining = readerErrorBytes - data.length;
    if (chunk.length >= remaining) {
      data.add(chunk.sublist(0, remaining));
      finish();
    } else {
      data.add(chunk);
    }
  }, onError: (Object _) => finish(), onDone: finish);
  cancelled?.then((_) => finish()).ignore();
  await done.future;
  timer.cancel();
  subscription.cancel().ignore();
  return data.takeBytes();
}
