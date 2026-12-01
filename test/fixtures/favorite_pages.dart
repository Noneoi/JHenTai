import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_socks_proxy/socks_proxy.dart' show createProxyHttpClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:system_network_proxy_platform_interface/system_network_proxy_platform_interface.dart';

import 'gallery_selection.dart' show selectionMetadata;
import 'linked_gallery_pages.dart';

String favoritePageHtml(List<(int, String, String)> rows, {String? prev, String? next, bool published = false, String Function(int index)? tokenAt}) {
  return '''
<div class="nosel"><div class="fp">Sample folder</div></div>
<div class="searchnav"><div><select><option selected>${published ? 'Published Time' : 'Favorited Time'}</option></select></div></div>
${prev == null ? '' : '<a id="uprev" href="/favorites.php?prev=$prev">Previous</a>'}
${next == null ? '' : '<a id="unext" href="/favorites.php?next=$next">Next</a>'}
<table class="itg gltc"><tbody>
${rows.indexed.map((entry) {
    final (gid, title, category) = entry.$2;
    return '''
<tr>
  <td class="gl1c"><div class="cn">$category</div></td>
  <td class="gl2c"><div class="glthumb"><div><img src="https://example.invalid/cover" style="height:10px;width:10px"></div></div>
    <div><div id="posted_$gid">2024-05-12 12:00</div><div class="ir" style="background-position:-16px -1px"></div></div></td>
  <td class="gl3c glname"><a href="https://e-hentai.org/g/$gid/${tokenAt?.call(entry.$1) ?? 'fixture001'}/"><div class="glink">$title</div></a></td>
</tr>''';
  }).join()}
</tbody></table>''';
}

class FavoriteBrowseSite {
  FavoriteBrowseSite._(this.server, bool allowEx) : _transport = _LoopbackOverrides(server.port, allowEx);

  final HttpServer server;
  final _LoopbackOverrides _transport;
  final _oldHttp = HttpOverrides.current;
  final _oldProxy = SystemNetworkProxyPlatform.instance;
  final _oldRequest = ehRequest;
  final _oldNetwork = networkSetting;
  final _oldSite = ehSetting;
  final _oldUsers = userSetting;
  late FutureOr<String> Function(Map<String, String>) reply;
  FutureOr<String> Function(HttpRequest)? favoritePage;
  FutureOr<String> Function(Map<String, String>)? search;
  FutureOr<String> Function(HttpRequest)? searchPage;
  String? popular;
  String? ranklist;
  String Function(GalleryUrl)? detail;
  FutureOr<String> Function(HttpRequest)? myTags;
  FutureOr<bool> Function(HttpRequest)? popup;
  FutureOr<bool> Function(HttpRequest, String)? tagSuggestions;
  bool offline = false;
  bool expectSignedIn = true;
  final requests = <(String, String)>[];
  final queries = <Map<String, String>>[];
  final details = <GalleryUrl>[];
  final metadata = <List<int>>[];

  static Future<FavoriteBrowseSite> start({bool allowEx = false}) async {
    final site = FavoriteBrowseSite._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), allowEx);
    site.server.listen(site._serve);
    try {
      SystemNetworkProxyPlatform.instance = _NoProxy();
      ehSetting = EHSetting();
      networkSetting = NetworkSetting()..proxyType.value = JProxyType.direct;
      userSetting = UserSetting()
        ..ipbMemberId.value = 991
        ..ipbPassHash.value = 'synthetic-fixture-hash';
      await localConfigService.write(
        configKey: ConfigEnum.ehCookie,
        value: jsonEncode(['ipb_member_id=991', 'ipb_pass_hash=synthetic-fixture-hash']),
      );
      ehRequest = EHRequest();
      await HttpOverrides.runWithHttpOverrides(ehRequest.doInitBean, site._transport);
      // The proxy initializer installs a global override. Keep widget callbacks on loopback too.
      HttpOverrides.global = site._transport;
      return site;
    } catch (_) {
      await site.close();
      rethrow;
    }
  }

  Future<void> _serve(HttpRequest request) async {
    var detached = false;
    try {
      requests.add((request.method, request.uri.path));
      if (offline) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      if (request.uri.path == '/api.php') {
        expectSync(request.method, 'POST');
        final body = jsonDecode(await utf8.decoder.bind(request).join());
        if (body['method'] == 'tagsuggest') {
          expectSync(body.keys, unorderedEquals(['method', 'text']));
          request.response.headers.contentType = ContentType.text;
          final reply = tagSuggestions;
          if (reply == null) {
            request.response.write('{"tags":{}}');
          } else {
            detached = await reply(request, body['text']);
          }
          return;
        }
        expectSync(request.headers.value(HttpHeaders.cookieHeader), isNull);
        expectSync(body['method'], 'gdata');
        expectSync(body['namespace'], 1);
        final rows = (body['gidlist'] as List).cast<List<dynamic>>();
        expectSync(rows.every((row) => row[1] == 'fixture001'), isTrue);
        metadata.add([for (final row in rows) row[0] as int]);
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'gmetadata': [for (final row in rows) selectionMetadata(row[0], token: row[1])]
        }));
        return;
      }
      if (expectSignedIn) {
        expectSync(request.headers.value(HttpHeaders.cookieHeader), contains('ipb_member_id=991'));
      } else {
        expectSync(request.cookies.map((cookie) => cookie.name), isNot(contains('ipb_member_id')));
        expectSync(request.cookies.map((cookie) => cookie.name), isNot(contains('ipb_pass_hash')));
      }
      request.response.headers.contentType = ContentType.html;
      if (request.uri.path == '/gallerypopups.php') {
        detached = await popup!(request);
        return;
      }
      if (request.uri.path == '/mytags' && myTags != null) {
        request.response.write(await myTags!(request));
        return;
      }
      expectSync(request.method, 'GET');
      if (request.uri.path == '/toplist.php' && ranklist != null) {
        request.response.write(ranklist);
      } else if (request.uri.path == '/popular' && popular != null) {
        request.response.write(popular);
      } else if (request.uri.path == '/' && (search != null || searchPage != null)) {
        request.response.write(await (searchPage?.call(request) ?? search!(request.uri.queryParameters)));
      } else if (request.uri.path == '/favorites.php') {
        final query = request.uri.queryParameters;
        queries.add(query);
        request.response.write(await (favoritePage?.call(request) ?? reply(query)));
      } else {
        expectSync(request.uri.queryParameters, {'p': '0', 'hc': '0'});
        final gallery = GalleryUrl.parse('https://${request.requestedUri.host}${request.uri.path}');
        details.add(gallery);
        request.response.write(detail?.call(gallery) ?? detailPageHtml(gallery, pages: 2));
      }
    } finally {
      if (!detached) {
        await request.response.close();
      }
    }
  }

  bool _closed = false;
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    for (final client in _transport.clients) {
      client.close(force: true);
    }
    await server.close(force: true);
    HttpOverrides.global = _oldHttp;
    SystemNetworkProxyPlatform.instance = _oldProxy;
    ehRequest = _oldRequest;
    networkSetting = _oldNetwork;
    ehSetting = _oldSite;
    userSetting = _oldUsers;
  }
}

class _NoProxy extends SystemNetworkProxyPlatform {
  @override
  Future<bool> getProxyEnable() async => false;
}

class _LoopbackOverrides extends HttpOverrides {
  _LoopbackOverrides(this.port, this.allowEx);

  final int port;
  final bool allowEx;
  final clients = <HttpClient>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final native = createProxyHttpClient()..findProxy = (_) => 'DIRECT';
    clients.add(native);
    return _LoopbackClient(native, port, allowEx);
  }
}

class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.native, this.port, this.allowEx);

  final HttpClient native;
  final int port;
  final bool allowEx;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final hosts = ['e-hentai.org', if (allowEx) 'exhentai.org'];
    final apiHosts = ['api.e-hentai.org', if (allowEx) 'exhentai.org'];
    expectSync(url.host, isIn(url.path == '/api.php' ? apiHosts : hosts));
    final request = await native.openUrl(method, Uri.http('127.0.0.1:$port', url.path, url.queryParameters));
    request.headers.set(HttpHeaders.hostHeader, url.host);
    return request;
  }

  @override
  Duration? get connectionTimeout => native.connectionTimeout;

  @override
  set connectionTimeout(Duration? timeout) => native.connectionTimeout = timeout;

  @override
  Duration get idleTimeout => native.idleTimeout;

  @override
  set idleTimeout(Duration timeout) => native.idleTimeout = timeout;

  @override
  void close({bool force = false}) => native.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
