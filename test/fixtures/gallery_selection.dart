import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:executor/executor.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart' show createProxyHttpClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/eh_raw_tag.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/network/eh_cache_manager.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/favorite_popup.dart' show FavoriteSession;
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart';
import 'package:system_network_proxy_platform_interface/system_network_proxy_platform_interface.dart';

import 'linked_gallery_pages.dart';

typedef GallerySelectionLookup = ({List<({int gid, String token})> list, CancelToken? token, Completer<List<Object?>> response});

const gallerySelectionPublishTime = '2026-01-01 10:00';

Gallery selectionGallery(int gid, {int? pages, String? title, bool isEH = true}) => Gallery(
      galleryUrl: GalleryUrl(isEH: isEH, gid: gid, token: galleryToken),
      title: title ?? 'List gallery $gid',
      category: 'Non-H',
      cover: GalleryImage(url: 'https://example.invalid/cover.png'),
      pageCount: pages,
      rating: 3,
      hasRated: false,
      publishTime: gallerySelectionPublishTime,
      isExpunged: false,
      tags: LinkedHashMap(),
    );

Map<String, Object> selectionMetadata(int gid, {String token = galleryToken, String pages = '2'}) => {
      'gid': gid,
      'token': token,
      'title': 'API gallery $gid',
      'title_jpn': '',
      'category': 'Non-H',
      'thumb': 'https://example.invalid/cover.png',
      'filecount': pages,
      'rating': '3.00',
      'uploader': 'Synthetic uploader',
      'posted': '1767261600',
      'expunged': false,
      'filesize': 100,
      'torrentcount': '0',
      'tags': ['language:english'],
    };

class GallerySelectionFixture {
  GallerySelectionFixture(this.root);

  final Directory root;
  final service = GalleryDownloadService();
  final network = GallerySelectionNetwork();
  final _oldDb = appDb;
  final _oldPath = pathService;
  final _oldSetting = downloadSetting;
  final _oldNetworkSetting = networkSetting;
  final _oldLog = log;
  final _oldRequest = ehRequest;
  final _oldIsolate = isolateService;
  final _oldDatabaseWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;

  static Future<GallerySelectionFixture> create() async {
    final root = await Directory.systemTemp.createTemp('jhentai-gallery-selection-');
    final fixture = GallerySelectionFixture(root);
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = await Directory(join(root.path, 'tmp')).create();
    appDb = AppDb();
    log = _SilentLog();
    isolateService = _InlineIsolate();
    ehRequest = fixture.network;
    downloadSetting = DownloadSetting();
    await downloadSetting.initBean();
    await fixture.service.doInitBean();
    fixture.service.executor = _NeverRunExecutor();
    return fixture;
  }

  Future<GallerySelectionEnqueueResult> enqueue(
    Iterable<Gallery> galleries, {
    GalleryDownloadGroupChoice group = const GalleryDownloadGroupChoice('Selected group'),
    bool original = true,
    CancelToken? token,
    void Function(GalleryDownloadTaskIdentity)? onCreated,
  }) =>
      service.enqueueGallerySelection(
        galleries.map(GalleryDownloadCandidate.snapshot),
        group: group,
        downloadOriginalImage: original,
        cancelToken: token,
        onCreated: onCreated,
      );

  Future<void> cacheDetail(GalleryUrl url, String html) async {
    final keyUrl = Uri.parse(url.url).replace(queryParameters: {'p': '0', 'hc': '0'}).toString();
    final options = RequestOptions(path: keyUrl, extra: {EHCacheManager.realUriExtraKey: keyUrl});
    await DioCacheDao.insertCache(DioCacheData(
      cacheKey: CacheOptions.defaultCacheKeyBuilder(options),
      url: keyUrl,
      content: utf8.encode(jsonEncode(html)),
      headers: utf8.encode('{}'),
      expireDate: DateTime.now().add(const Duration(minutes: 2)),
    ));
  }

  Future<void> withLoopback(
    Future<void> Function(HttpRequest, List<List<dynamic>>) handle,
    Future<void> Function() exercise,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final overrides = _LoopbackOverrides(server.port);
    final previousOverrides = HttpOverrides.current;
    final previousProxy = SystemNetworkProxyPlatform.instance;
    SystemNetworkProxyPlatform.instance = _NoProxy();
    networkSetting = NetworkSetting()..proxyType.value = JProxyType.direct;
    await localConfigService.write(
      configKey: ConfigEnum.ehCookie,
      value: jsonEncode(['ipb_member_id=1234', 'ipb_pass_hash=synthetic-test-hash', 'igneous=synthetic-personal-cookie']),
    );
    server.listen((request) async {
      try {
        expect(request.method, 'POST');
        expect(request.uri.path, '/api.php');
        expect(request.headers[HttpHeaders.cookieHeader], isNull);
        expect(request.headers[HttpHeaders.authorizationHeader], isNull);
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>;
        expect(body.keys, unorderedEquals(['method', 'gidlist', 'namespace']));
        expect(body['method'], 'gdata');
        expect(body['namespace'], 1);
        final list = (body['gidlist'] as List).cast<List<dynamic>>();
        await handle(request, list);
      } finally {
        try {
          await request.response.close();
        } on SocketException {
          // The caller can cancel while the response is being sent.
        }
      }
    });
    try {
      await HttpOverrides.runWithHttpOverrides(() async {
        ehRequest = EHRequest();
        await ehRequest.doInitBean();
        await exercise();
      }, overrides);
    } finally {
      overrides.close();
      await server.close(force: true);
      SystemNetworkProxyPlatform.instance = previousProxy;
      HttpOverrides.global = previousOverrides;
      ehRequest = network;
    }
  }

  bool _closed = false;
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await service.shutdown();
    await network.lookups.close();
    await appDb.close();
    Get.reset();
    appDb = _oldDb;
    pathService = _oldPath;
    downloadSetting = _oldSetting;
    networkSetting = _oldNetworkSetting;
    ehRequest = _oldRequest;
    log = _oldLog;
    isolateService = _oldIsolate;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = _oldDatabaseWarning;
    await root.delete(recursive: true);
  }
}

class GallerySelectionNetwork extends EHRequest {
  final lookups = StreamController<GallerySelectionLookup>.broadcast();
  final detailRequests = <String>[];
  FutureOr<String> Function(GalleryUrl gallery)? detailHtml;
  FutureOr<GalleryPageInfo> Function(SearchConfig query, String? next)? page;

  @override
  FavoriteSession? favoriteSession;

  @override
  Future<T> requestGalleryPage<T>(
          {String? url, String? prevGid, String? nextGid, DateTime? seek, SearchConfig? searchConfig, required HtmlParser<T> parser}) async =>
      await page!(searchConfig!.copyWith(), nextGid) as T;

  @override
  Future<T> requestTagSuggestion<T>(String keyword, HtmlParser<T> parser, {SearchResumeSite? searchSite, bool allowRedirects = true}) async => <EHRawTag>[] as T;

  int requestCount = 0;

  @override
  Future<T> requestGalleryMetadatas<T>({
    required List<({int gid, String token})> list,
    required HtmlParser<T> parser,
    CancelToken? cancelToken,
  }) async {
    requestCount++;
    final response = Completer<List<Object?>>();
    lookups.add((list: list, token: cancelToken, response: response));
    return parser(Headers(), {'gmetadata': await response.future});
  }

  @override
  bool matchesCurrentAccount = false;

  @override
  Future<T> requestExternalDetailPage<T>({
    required GalleryUrl gallery,
    required HtmlParser<T> parser,
    int thumbnailsPageIndex = 0,
    CancelToken? cancelToken,
    bool Function()? canSend,
  }) =>
      requestDetailPage(galleryUrl: gallery.url, thumbnailsPageIndex: thumbnailsPageIndex, parser: parser, cancelToken: cancelToken);

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    detailRequests.add(galleryUrl);
    final html = detailHtml;
    if (html != null) {
      return parser(Headers(), await html(GalleryUrl.parse(galleryUrl)));
    }
    throw StateError('No synthetic detail request was configured');
  }
}

class _NeverRunExecutor implements EHExecutor {
  @override
  Future<R> scheduleTask<R>(int priority, AsyncTask<R> task) => Completer<R>().future;

  @override
  void cancelTask(AsyncTask task) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InlineIsolate extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async => await callback(message);
}

class _NoProxy extends SystemNetworkProxyPlatform {
  @override
  Future<bool> getProxyEnable() async => false;
}

class _LoopbackOverrides extends HttpOverrides {
  _LoopbackOverrides(this.port);

  final int port;
  final _clients = <HttpClient>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final native = createProxyHttpClient()..findProxy = (_) => 'DIRECT';
    _clients.add(native);
    return _LoopbackClient(native, port);
  }

  void close() {
    for (final client in _clients) {
      client.close(force: true);
    }
  }
}

class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.native, this.port);

  final HttpClient native;
  final int port;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    expect((method, url.host, url.path), ('POST', 'api.e-hentai.org', '/api.php'));
    return native.openUrl(method, Uri.http('127.0.0.1:$port', url.path, url.queryParameters));
  }

  @override
  Duration? get connectionTimeout => native.connectionTimeout;

  @override
  set connectionTimeout(Duration? timeout) => native.connectionTimeout = timeout;

  @override
  set idleTimeout(Duration timeout) => native.idleTimeout = timeout;

  @override
  void close({bool force = false}) => native.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SilentLog extends LogService {
  @override
  void trace(Object msg, [bool withStack = false]) {}

  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
