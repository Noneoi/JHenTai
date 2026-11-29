import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _wait = Duration(seconds: 5);

class ReaderSocketAccess extends HttpOverrides {}

class ReaderImageServer {
  ReaderImageServer(this._server) {
    _server.listen(_accept);
  }

  static Future<ReaderImageServer> start() async => ReaderImageServer(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  final ServerSocket _server;
  final _requests = StreamController<ReaderImageRequest>();
  late final _incoming = StreamIterator(_requests.stream);
  final _sockets = <Socket>{};
  final requests = <ReaderImageRequest>[];

  List<String> get targets => [for (final request in requests) request.target];

  int get port => _server.port;

  String url(String target) => 'http://127.0.0.1:${_server.port}$target';

  void _accept(Socket socket) {
    _sockets.add(socket);
    final closed = Completer<void>();
    void peerClosed() {
      if (!closed.isCompleted) {
        closed.complete();
      }
      _sockets.remove(socket);
      socket.destroy();
    }

    var pending = '';
    socket.listen(
      (bytes) {
        pending += ascii.decode(bytes);
        const endOfHeader = '\r\n\r\n';
        var end = pending.indexOf(endOfHeader);
        while (end >= 0) {
          final lines = pending.substring(0, end).split('\r\n');
          final target = lines.first.split(' ')[1];
          final headers = <String, String>{};
          for (final line in lines.skip(1)) {
            final colon = line.indexOf(':');
            headers[line.substring(0, colon).toLowerCase()] = line.substring(colon + 1).trim();
          }
          pending = pending.substring(end + endOfHeader.length);
          end = pending.indexOf(endOfHeader);
          final request = ReaderImageRequest(target, socket, closed.future, headers);
          requests.add(request);
          _requests.add(request);
        }
      },
      onError: (Object error, StackTrace stack) => peerClosed(),
      onDone: peerClosed,
    );
  }

  Future<ReaderImageRequest> next() async {
    if (!await _incoming.moveNext().timeout(_wait, onTimeout: () => throw TimeoutException('Waiting for a GET after $targets', _wait))) {
      throw StateError('Loopback server stopped before the next GET');
    }
    return _incoming.current;
  }

  Future<void> close() async {
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    await _server.close();
    await _incoming.cancel();
    unawaited(_requests.close());
  }
}

class ReaderImageRequest {
  const ReaderImageRequest(this.target, this.socket, this.peerClosed, this.requestHeaders);

  final String target;
  final Socket socket;
  final Future<void> peerClosed;
  final Map<String, String> requestHeaders;

  void headers(int length, {String status = '200 OK', String extra = ''}) {
    socket.add(ascii.encode('HTTP/1.1 $status\r\nContent-Length: $length\r\nContent-Type: image/png\r\n$extra\r\n'));
  }

  Future<void> flush() => socket.flush();

  Future<void> write(List<int> bytes) {
    socket.add(bytes);
    return flush();
  }

  Future<void> complete(List<int> bytes) {
    headers(bytes.length);
    return write(bytes);
  }
}
