import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'online_reader_http.dart';
import 'online_reader_limits.dart';

typedef RanklistHeaderObservation = ({String? provisionalId, Future<void>? pendingWrite});
typedef _ResponseHeaders = RanklistHeaderObservation? Function(int status, List<String>? retryAfter);

/// Keeps Dio's native client and pool. Marked requests check cancellation
/// during socket open and record cooldown headers before consuming the body.
class RanklistHttpAdapter extends IOHttpClientAdapter {
  RanklistHttpAdapter({
    HttpClient Function()? createClient,
    _ResponseHeaders? onResponseHeaders,
    _ResponseHeaders? onGalleryMetadataResponseHeaders,
    _ResponseHeaders? onFavoriteResponseHeaders,
  })
      : _onResponseHeaders = onResponseHeaders,
        _onGalleryMetadataResponseHeaders = onGalleryMetadataResponseHeaders,
        _onFavoriteResponseHeaders = onFavoriteResponseHeaders,
        super(createHttpClient: () => _RanklistHttpClient(createClient?.call() ?? (HttpClient()..idleTimeout = const Duration(seconds: 3))));

  static const requestExtraKey = 'ranklistRequest';
  static const galleryMetadataRequestExtraKey = 'galleryMetadataRequest';
  static const favoriteSendGuardExtraKey = 'favoriteSendGuard';
  static const externalDetailGuardExtraKey = 'externalDetailGuard';
  static const searchResumeGuardExtraKey = 'searchResumeGuard';
  static const tagSuggestionHeadersExtraKey = 'tagSuggestionHeaders';
  static const headerObservationKey = 'ranklistHeaderObservation';
  static final _transferKey = Object();
  final _ResponseHeaders? _onResponseHeaders;
  final _ResponseHeaders? _onGalleryMetadataResponseHeaders;
  final _ResponseHeaders? _onFavoriteResponseHeaders;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) {
    final isRanklist = options.extra[requestExtraKey] == true;
    final isGalleryMetadata = options.extra[galleryMetadataRequestExtraKey] == true;
    final favoriteSendGuard = options.extra[favoriteSendGuardExtraKey] as void Function()?;
    final searchResumeGuard = options.extra[searchResumeGuardExtraKey] as ({void Function() beforeSend, _ResponseHeaders observeHeaders})?;
    final tagSuggestionHeaders = options.extra[tagSuggestionHeadersExtraKey] as _ResponseHeaders?;
    final detailGuard = options.extra[externalDetailGuardExtraKey] as bool Function()?;
    if (options.cancelToken case final OnlineReaderToken reader) {
      return _fetchReader(options, reader, detailGuard);
    }
    final managed = isRanklist || isGalleryMetadata || favoriteSendGuard != null || searchResumeGuard != null || tagSuggestionHeaders != null || detailGuard != null;
    final token = managed ? options.cancelToken : null;
    if (token == null) {
      return super.fetch(options, requestStream, cancelFuture);
    }
    if (token.isCancelled) {
      return Future.error(token.cancelError!);
    }
    if (detailGuard != null) {
      // A bodyless GET commits at close(). Recheck after the socket opens,
      // without firing a cooldown observer or changing the POST guard.
      return _fetchWithEarlyHeaders(options, requestStream, token, null, null, beforeClose: () {
        if (token.isCancelled) {
          return token.cancelError;
        }
        return detailGuard() ? null : DioException.requestCancelled(requestOptions: options, reason: null);
      });
    }
    final observeHeaders = searchResumeGuard?.observeHeaders ??
        tagSuggestionHeaders ??
        (favoriteSendGuard != null
            ? _onFavoriteResponseHeaders
            : isGalleryMetadata
                ? _onGalleryMetadataResponseHeaders
                : _onResponseHeaders);
    return _fetchWithEarlyHeaders(options, requestStream, token, observeHeaders, searchResumeGuard?.beforeSend ?? favoriteSendGuard);
  }

  Future<ResponseBody> _fetchReader(RequestOptions options, OnlineReaderToken reader, bool Function()? detailGuard) async {
    DioException? blocked() => reader.canSend && (detailGuard?.call() ?? true)
        ? null
        : reader.cancelError ?? DioException.requestCancelled(requestOptions: options, reason: null);

    final redirects = ReaderRedirects();
    var hop = options.copyWith(followRedirects: false);
    while (true) {
      if (blocked() case final error?) {
        throw error;
      }
      final response = await _fetchWithEarlyHeaders(hop, null, reader, (status, headers) {
        reader.observeHeaders(status, headers);
        return null;
      }, null, beforeClose: blocked);
      if (response.statusCode >= 300) {
        // Observe the refusal before Dio can translate a 403 or discard a
        // malformed error document. Replay only this bounded prefix to Dio.
        final bytes = await readerErrorPrefix(response.stream, cancelled: reader.whenCancel, timeout: options.receiveTimeout);
        reader.observeWarning(utf8.decode(bytes, allowMalformed: true));
        response.stream = Stream.value(bytes);
      }
      if (!response.isRedirect || !options.followRedirects || reader.limited) {
        if (redirects.records.isNotEmpty) {
          response.redirects = redirects.records;
        }
        return response;
      }
      final next = redirects.next(hop.uri, response.statusCode, response.headers[HttpHeaders.locationHeader]?.singleOrNull, options.maxRedirects);
      reader.redirect(next);
      hop = hop.copyWith(
        path: next.toString(),
        queryParameters: {},
        headers: ReaderRedirects.headers(hop.headers, hop.uri, next),
      );
    }
  }

  Future<ResponseBody> _fetchWithEarlyHeaders(
    RequestOptions options, Stream<Uint8List>? requestStream, CancelToken token, _ResponseHeaders? observeHeaders, void Function()? beforeSend, {
    DioException? Function()? beforeClose,
  }) async {
    final transfer = _RanklistTransfer(token, observeHeaders, beforeSend, beforeClose);
    // This layer owns native cancellation so we can reclaim a response that
    // Dio's cancellation race would otherwise discard before exposing its body.
    final response = await runZoned(() => super.fetch(options, requestStream, null), zoneValues: {_transferKey: transfer});
    if (transfer.headers?.pendingWrite case final write?) {
      await write;
    }
    if (token.isCancelled) {
      await response.stream.listen(null).cancel();
      throw token.cancelError!;
    }
    if (observeHeaders != null) {
      response.extra[headerObservationKey] = transfer.headers;
    }
    return response;
  }
}

class _RanklistTransfer {
  _RanklistTransfer(this.token, this.observeHeaders, this.beforeSend, this.beforeClose);

  final DioException? Function()? beforeClose;

  final CancelToken token;
  final _ResponseHeaders? observeHeaders;
  final void Function()? beforeSend;
  RanklistHeaderObservation? headers;
}

/// The native Dio adapter uses these HttpClient members. It handles aborts
/// after opening, which is too late to prevent a cancelled, still-opening GET.
class _RanklistHttpClient implements HttpClient {
  _RanklistHttpClient(this._client);

  final HttpClient _client;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    final transfer = Zone.current[RanklistHttpAdapter._transferKey] as _RanklistTransfer?;
    final opening = _client.openUrl(method, url);
    if (transfer == null) {
      return opening;
    }
    final token = transfer.token;
    return opening.then((request) {
      // Recheck the caller's intent after socket open and before sending bytes.
      transfer.beforeSend?.call();
      if (token.isCancelled) {
        final error = token.cancelError!;
        request.done.ignore();
        request.abort(error);
        throw error;
      }
      unawaited(token.whenCancel.then((_) => request.abort()));
      return transfer.observeHeaders == null && transfer.beforeClose == null ? request : _RanklistHeadersRequest(request, transfer);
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

/// Observe the native response before the adapter or Dio can drop it on cancellation.
class _RanklistHeadersRequest implements HttpClientRequest {
  _RanklistHeadersRequest(this._request, this._transfer);

  final HttpClientRequest _request;
  final _RanklistTransfer _transfer;

  @override
  Future<HttpClientResponse> close() async {
    if (_transfer.beforeClose?.call() case final error?) {
      _request.done.ignore();
      _request.abort(error);
      throw error;
    }
    final response = await _request.close();
    _transfer.headers = _transfer.observeHeaders?.call(response.statusCode, response.headers[HttpHeaders.retryAfterHeader]);
    return response;
  }

  @override
  HttpHeaders get headers => _request.headers;

  @override
  set followRedirects(bool value) => _request.followRedirects = value;

  @override
  set maxRedirects(int value) => _request.maxRedirects = value;

  @override
  set persistentConnection(bool value) => _request.persistentConnection = value;

  @override
  Future<void> addStream(Stream<List<int>> stream) => _request.addStream(stream);

  @override
  void abort([Object? exception, StackTrace? stackTrace]) => _request.abort(exception, stackTrace);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
