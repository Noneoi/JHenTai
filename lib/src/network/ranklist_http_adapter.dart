import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

/// Keeps Dio's proxy, connection pool and response handling. Only marked
/// ranking requests need the additional cancellation check during socket open.
class RanklistHttpAdapter extends IOHttpClientAdapter {
  RanklistHttpAdapter({HttpClient Function()? createClient})
      : super(createHttpClient: () => _RanklistHttpClient(createClient?.call() ?? (HttpClient()..idleTimeout = const Duration(seconds: 3))));

  static const requestExtraKey = 'ranklistRequest';
  static final _openingToken = Object();

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) {
    final token = options.extra[requestExtraKey] == true ? options.cancelToken : null;
    if (token == null) {
      return super.fetch(options, requestStream, cancelFuture);
    }
    if (token.isCancelled) {
      return Future.error(token.cancelError!);
    }
    return runZoned(() => super.fetch(options, requestStream, cancelFuture), zoneValues: {_openingToken: token});
  }
}

/// The native Dio adapter uses these HttpClient members. It handles aborts
/// after opening, which is too late to prevent a cancelled, still-opening GET.
class _RanklistHttpClient implements HttpClient {
  _RanklistHttpClient(this._client);

  final HttpClient _client;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    final token = Zone.current[RanklistHttpAdapter._openingToken] as CancelToken?;
    final opening = _client.openUrl(method, url);
    if (token == null) {
      return opening;
    }
    return opening.then((request) {
      if (token.isCancelled) {
        final error = token.cancelError!;
        request.done.ignore();
        request.abort(error);
        throw error;
      }
      return request;
    });
  }

  @override
  Duration? get connectionTimeout => _client.connectionTimeout;

  @override
  set connectionTimeout(Duration? timeout) => _client.connectionTimeout = timeout;

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
