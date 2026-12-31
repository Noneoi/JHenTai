part of 'online_reader_image.dart';

/// One logical image load, with the existing response-header retry policy on
/// the initial request and one separate recovery for a stalled visible body.
class _OnlineReaderImageRequest {
  _OnlineReaderImageRequest(this.entry, this.onProgress);

  final _OnlineReaderImageEntry entry;
  OnlineReaderImageProvider get provider => entry.provider;
  bool _limited = false;
  OnlineReaderLimits? _target;
  Completer<void>? _readingError;
  Timer? _retryTimer;
  final void Function(ImageChunkEvent event) onProgress;
  final _opening = CancellationToken();

  _OnlineReaderImageResponse? _body;
  Duration? _idleTimeout;

  void setIdleTimeout(Duration? timeout) {
    _idleTimeout = timeout;
    _body?.setIdleTimeout(timeout);
  }

  void cancel(OperationCanceledError error) {
    _opening.cancel(error.msg);
    _readingError?.complete();
    _retryTimer?.cancel();
    final body = _body;
    if (body != null) {
      unawaited(body.cancel(error, StackTrace.current));
    }
  }

  Future<Uint8List> fetch() async {
    final uri = Uri.base.resolve(provider.url);
    final response = await _openWithRetry(uri);
    try {
      return await _read(response, uri);
    } on _OnlineImageBodyIdle {
      // _read has already cancelled the previous response subscription.
      // A connection failure here consumes the one recovery attempt as well.
      return _read(await _open(uri), uri);
    }
  }

  Future<HttpClientResponse> _openWithRetry(Uri uri) async {
    // Keep the provider's attempt count and backoff, but own its timer so
    // disposing the last listener can release the wait immediately.
    for (var attempt = 0; ; attempt++) {
      try {
        return await _open(uri);
      } on OperationCanceledError {
        rethrow;
      } catch (_) {
        _checkAccess();
        if (_idleTimeout == null || attempt >= provider.retries) {
          rethrow;
        }
        if (attempt + 1 < provider.retries) {
          final ready = Completer<void>();
          _retryTimer = Timer(provider.timeRetry, ready.complete);
          try {
            await CancellationTokenSource.register(_opening, ready.future);
          } finally {
            _retryTimer?.cancel();
            _retryTimer = null;
          }
        }
      }
    }
  }

  Future<HttpClientResponse> _open(Uri uri) {
    _opening.throwIfCancellationRequested();
    final response = _getResponse(uri);
    return CancellationTokenSource.register(_opening, response).onError<OperationCanceledError>(
      (error, stack) {
        // An already started exchange can still be opening a socket or
        // completing authentication on the shared client.
        response.then(_discardResponse).ignore();
        Error.throwWithStackTrace(error, stack);
      },
    );
  }

  void _checkAccess() {
    _opening.throwIfCancellationRequested();
    entry._checkActive();
    if (!entry._owners.any((owner) => owner.allowNetwork?.call() ?? true)) {
      for (final owner in entry._owners) {
        owner._deferred = true;
      }
      entry._cancel();
      throw entry._cancelError;
    }
    if (_limited || _target?.until != null || provider.load?.limits?.until != null || provider.load?.redirectedSite?.until != null) {
      _limited = true;
      throw const HttpException('Reader requests paused');
    }
  }

  Future<HttpClientResponse> _getResponse(Uri uri) async {
    final client = ExtendedNetworkImageProvider.httpClient;
    final redirects = ReaderRedirects();
    var headers = provider.headers ?? const <String, String>{};
    if (_target?.until != null) {
      _limited = true;
    }
    // CDN links belong to the page that supplied them. A cross-site page
    // must still be allowed by its original source before each send.
    _target = (provider.load?.redirectedSite ?? provider.load?.limits)?.forAddress(uri);
    while (true) {
      _checkAccess();
      final request = await client.getUrl(uri);
      try {
        _checkAccess();
      } catch (error) {
        request.done.ignore();
        request.abort(error);
        rethrow;
      }
      request.followRedirects = false;
      headers.forEach(request.headers.add);
      var response = await request.close();
      // Without reader access controls, leave all redirects to the SDK.
      // Its authentication handshake can add headers that are private to
      // the resulting response and unavailable on the original request.
      if (_target == null && provider.load?.isCurrent == null && provider.load?.allowNetwork == null) {
        while (!_opening.isCanceled && response.isRedirect) {
          await _readError(response);
          _checkAccess();
          if (response.redirects.length >= request.maxRedirects) {
            throw RedirectException('Redirect limit exceeded', response.redirects);
          }
          response = await response.redirect();
        }
        return response;
      }
      if (_opening.isCanceled) {
        return response;
      }
      entry._releaseStaleOwners();
      if (_opening.isCanceled) {
        return response;
      }
      _limited = _target?.observeHeaders(response.statusCode, response.headers[HttpHeaders.retryAfterHeader]) ?? false;
      if (!response.isRedirect || _limited) {
        return response;
      }
      await _readError(response);
      _checkAccess();
      final next = redirects.next(uri, response.statusCode, response.headers.value(HttpHeaders.locationHeader), request.maxRedirects);
      headers = ReaderRedirects.headers(headers, uri, next);
      _target = _target?.forAddress(next);
      uri = next;
    }
  }

  Future<void> _readError(HttpClientResponse response) async {
    final cancelled = _readingError = Completer<void>();
    try {
      final source = response.compressionState == HttpClientResponseCompressionState.compressed ? gzip.decoder.bind(response) : response;
      final bytes = await readerErrorPrefix(source, cancelled: cancelled.future);
      _opening.throwIfCancellationRequested();
      entry._checkActive();
      if (_target?.observeWarning(utf8.decode(bytes, allowMalformed: true), limited: _limited) == true) {
        _limited = true;
      }
    } finally {
      _readingError = null;
    }
  }

  Future<Uint8List> _read(HttpClientResponse response, Uri uri) async {
    if (_opening.isCanceled) {
      await _discardResponse(response);
      throw _opening.cancelError!;
    }

    if (response.statusCode != HttpStatus.ok) {
      await _readError(response);
      throw HttpException('Image response HTTP ${response.statusCode}', uri: uri);
    }
    final body = _body = _OnlineReaderImageResponse(response, onProgress: onProgress);
    try {
      body.setIdleTimeout(_idleTimeout);
      final bytes = await body.bytes;
      if (bytes.isEmpty) {
        throw StateError('NetworkImage is an empty file: $uri');
      }
      if (body.isText) {
        entry._checkActive();
        _target?.observeWarning(utf8.decode(bytes, allowMalformed: true), limited: _limited);
        throw const HttpException('Expected an image');
      }
      return bytes;
    } finally {
      _body = null;
    }
  }

  static Future<void> _discardResponse(HttpClientResponse response) {
    return response.listen(null, onError: (Object error, StackTrace stack) {}).cancel();
  }
}

class _OnlineReaderImageResponse {
  _OnlineReaderImageResponse(
    HttpClientResponse response, {
    required this.onProgress,
  }) : _expectedBytes = response.compressionState == HttpClientResponseCompressionState.decompressed || response.contentLength < 0
            ? null
            : response.contentLength {
    if (response.compressionState == HttpClientResponseCompressionState.compressed) {
      _decoder = gzip.decoder.startChunkedConversion(_output);
    }
    _output.textLabel = response.headers[HttpHeaders.contentTypeHeader]?.firstOrNull?.toLowerCase().startsWith('text/') == true;
    _subscription = response.listen(_onData, onError: _onError, onDone: _onDone, cancelOnError: true);
  }

  bool get isText => _output.isText;
  final void Function(ImageChunkEvent event) onProgress;
  final int? _expectedBytes;
  final _ImageBytesSink _output = _ImageBytesSink();
  final _result = Completer<Uint8List>();
  final _sinceProgress = Stopwatch();

  ChunkedConversionSink<List<int>>? _decoder;
  late final StreamSubscription<List<int>> _subscription;
  int _received = 0;
  bool _closed = false;
  Duration? _timeout;
  Timer? _timer;

  Future<Uint8List> get bytes => _result.future;

  void setIdleTimeout(Duration? timeout) {
    if (isText || _closed || timeout == _timeout) {
      return;
    }
    _timeout = timeout;
    _stopObservation();
    if (timeout != null) {
      _sinceProgress
        ..reset()
        ..start();
      _timer = Timer(timeout, _checkActivity);
    }
  }

  void _checkActivity() {
    final timeout = _timeout!;
    final remaining = timeout - _sinceProgress.elapsed;
    if (remaining > Duration.zero) {
      _timer = Timer(remaining, _checkActivity);
    } else {
      unawaited(cancel(_OnlineImageBodyIdle(timeout), StackTrace.current));
    }
  }

  void _onData(List<int> chunk) {
    if (_closed || chunk.isEmpty) {
      return;
    }
    // Record fresh wire bytes even when a gzip chunk yields no decoded bytes.
    // Keeping one outstanding timer avoids replacing it on every data event.
    if (_timer != null) {
      _sinceProgress.reset();
    }
    try {
      final wasText = isText;
      (_decoder ?? _output).add(chunk);
      if (isText) {
        if (!wasText) {
          _stopObservation();
          _timer = Timer(readerErrorTimeout, _finishText);
        }
        if (_output.full) {
          _finishText();
        }
        return;
      }
      _received += chunk.length;
      onProgress(ImageChunkEvent(cumulativeBytesLoaded: _received, expectedTotalBytes: _expectedBytes));
    } catch (error, stack) {
      unawaited(cancel(error, stack));
    }
  }

  void _finishText() {
    _close();
    _decoder = null;
    _subscription.cancel().ignore();
    _result.complete(_output.builder.takeBytes());
  }

  void _onDone() {
    if (_closed) {
      return;
    }
    _close();
    try {
      _decoder?.close();
      _result.complete(_output.builder.takeBytes());
    } catch (error, stack) {
      _result.completeError(error, stack);
    }
    _decoder = null;
  }

  void _onError(Object error, StackTrace stack) {
    if (!_closed) {
      _close();
      _finishWithError(error, stack);
    }
  }

  Future<void> cancel(Object error, StackTrace stack) async {
    if (_closed) {
      return;
    }
    _close();
    try {
      // HttpClientRequest.abort() is ineffective once headers arrive. A
      // cancelled body subscription closes that connection on dart:io.
      await _subscription.cancel();
    } catch (cleanupError, cleanupStack) {
      _finishWithError(cleanupError, cleanupStack);
      return;
    }
    _finishWithError(error, stack);
  }

  void _close() {
    _closed = true;
    _stopObservation();
  }

  void _stopObservation() {
    _timer?.cancel();
    _timer = null;
    _sinceProgress.stop();
  }

  void _finishWithError(Object error, StackTrace stack) {
    _decoder = null;
    _output.builder.clear();
    _result.completeError(error, stack);
  }
}

class _ImageBytesSink extends ByteConversionSink {
  final builder = BytesBuilder(copy: false);

  bool isText = false;
  bool textLabel = false;
  bool get full => builder.length >= readerErrorBytes;

  @override
  void add(List<int> chunk) {
    if (builder.isEmpty && chunk.isNotEmpty) {
      // A refusal can be sent as 200 with an incorrect or absent MIME type.
      // These initial bytes cover markup, whitespace and the site messages.
      final first = chunk.first;
      isText = const {9, 10, 13, 32, 60, 84, 89, 116, 121, 0xef}.contains(first) ||
          (textLabel && first >= 32 && first < 127 && !const {66, 71, 82}.contains(first));
    }
    if (isText) {
      final remaining = readerErrorBytes - builder.length;
      if (remaining > 0) {
        builder.add(chunk.length > remaining ? chunk.sublist(0, remaining) : chunk);
      }
    } else {
      builder.add(chunk);
    }
  }

  @override
  void close() {}
}

class _OnlineImageBodyIdle extends TimeoutException {
  _OnlineImageBodyIdle(Duration timeout) : super('Online reader image body stalled', timeout);
}
