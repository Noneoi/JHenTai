part of 'online_reader_image.dart';

/// One logical image load, with the existing response-header retry policy on
/// the initial request and one separate recovery for a stalled visible body.
class _OnlineReaderImageRequest {
  _OnlineReaderImageRequest(this.provider, this.onProgress);

  final OnlineReaderImageProvider provider;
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
    final body = _body;
    if (body != null) {
      unawaited(body.cancel(error, StackTrace.current));
    }
  }

  Future<Uint8List> fetch() async {
    final uri = Uri.base.resolve(provider.url);
    final response = await RetryHelper.tryRun(
      () => _open(uri),
      retries: provider.retries,
      timeRetry: provider.timeRetry,
      cancelToken: _opening,
    );
    if (response == null) {
      throw HttpException('Could not open image response', uri: uri);
    }

    try {
      return await _read(response, uri);
    } on _OnlineImageBodyIdle {
      // _read has already cancelled the previous response subscription.
      // A connection failure here consumes the one recovery attempt as well.
      return _read(await _open(uri), uri);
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

  Future<HttpClientResponse> _getResponse(Uri uri) async {
    final HttpClient client = ExtendedNetworkImageProvider.httpClient;
    final request = await client.getUrl(uri);
    if (_opening.isCanceled) {
      // A shared client's getUrl exposes the request only once it is opened.
      // Abort a late handle before writing request headers.
      request.done.ignore();
      request.abort(_opening.cancelError);
      throw _opening.cancelError!;
    }

    // The SDK inherits followRedirects on each hop. Follow one at a time so a
    // late response cannot start another request after the last owner leaves.
    request.followRedirects = false;
    provider.headers?.forEach(request.headers.add);
    var response = await request.close();
    var redirects = 0;
    while (!_opening.isCanceled && response.isRedirect) {
      await _drainRedirect(response);
      _opening.throwIfCancellationRequested();
      if (redirects >= request.maxRedirects) {
        throw RedirectException('Redirect limit exceeded', response.redirects);
      }
      redirects++;
      // The SDK resolves Location and applies its own header and proxy rules.
      response = await response.redirect();
    }
    return response;
  }

  Future<void> _drainRedirect(HttpClientResponse response) async {
    final body = _body = _OnlineReaderImageResponse(response, collect: false, onProgress: onProgress);
    try {
      await body.bytes;
    } finally {
      _body = null;
    }
  }

  Future<Uint8List> _read(HttpClientResponse response, Uri uri) async {
    if (_opening.isCanceled) {
      await _discardResponse(response);
      throw _opening.cancelError!;
    }

    final bool success = response.statusCode == HttpStatus.ok;
    final body = _body = _OnlineReaderImageResponse(
      response,
      collect: success,
      onProgress: onProgress,
    );
    try {
      if (success) {
        body.setIdleTimeout(_idleTimeout);
      }
      final bytes = await body.bytes;
      if (!success) {
        throw HttpException('Image response HTTP ${response.statusCode}', uri: uri);
      }
      if (bytes.isEmpty) {
        throw StateError('NetworkImage is an empty file: $uri');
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
    required this.collect,
    required this.onProgress,
  }) : _expectedBytes = response.compressionState == HttpClientResponseCompressionState.decompressed || response.contentLength < 0
            ? null
            : response.contentLength {
    if (collect && response.compressionState == HttpClientResponseCompressionState.compressed) {
      _decoder = gzip.decoder.startChunkedConversion(_output);
    }
    _subscription = response.listen(_onData, onError: _onError, onDone: _onDone, cancelOnError: true);
  }

  final bool collect;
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
    if (!collect || _closed || timeout == _timeout) {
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
    if (_closed || !collect || chunk.isEmpty) {
      return;
    }
    // Record fresh wire bytes even when a gzip chunk yields no decoded bytes.
    // Keeping one outstanding timer avoids replacing it on every data event.
    if (_timer != null) {
      _sinceProgress.reset();
    }
    try {
      (_decoder ?? _output).add(chunk);
      _received += chunk.length;
      onProgress(ImageChunkEvent(cumulativeBytesLoaded: _received, expectedTotalBytes: _expectedBytes));
    } catch (error, stack) {
      unawaited(cancel(error, stack));
    }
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

  @override
  void add(List<int> chunk) => builder.add(chunk);

  @override
  void close() {}
}

class _OnlineImageBodyIdle extends TimeoutException {
  _OnlineImageBodyIdle(Duration timeout) : super('Online reader image body stalled', timeout);
}
