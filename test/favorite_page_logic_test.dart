import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart' show createProxyHttpClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/favorite/favorite_page_logic.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:system_network_proxy_platform_interface/system_network_proxy_platform_interface.dart';

typedef _Row = (int, String, String);
typedef _Reply = FutureOr<String> Function(Map<String, String> query);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'filters 1/0/1 across bounded site pages and maps title sorting back to the loaded rows',
    () => _exercise((logic, site) async {
      site.reply = (query) => switch (query['next']) {
            null => _page([(801, 'Travel Vol 10', 'Non-H'), (802, 'Side story', 'Manga')], next: '760-5'),
            '760-5' => _page([(803, 'Another story', 'Manga'), (802, 'Side story', 'Manga')], prev: '805', next: '733-4'),
            '733-4' => _page([(804, 'Travel Vol 2', 'Non-H')], prev: '760-5'),
            _ => throw StateError('Unexpected cursor'),
          };
      await logic.applyFavoriteSearchConfig(SearchConfig(
        keyword: 'title:"Travel book"',
        tags: [const TagData(namespace: 'artist', key: 'sample ink')],
        searchFavoriteCategoryIndex: 3,
        includeManga: false,
        minimumRating: 5,
      ));
      const query = {'f_search': r'title:"Travel book" artist:"sample ink$"', 'favcat': '3'};
      expect(site.queries, [query]);
      expect(logic.loadedPageCount, 1);
      expect(logic.hasPreviousPage, isFalse);
      expect(logic.hasNextPage, isTrue);

      final epoch = logic.gallerySelectionEpoch.value;
      logic.setLocalGalleryCategory('Non-H');
      expect(logic.gallerySelectionEpoch.value, epoch + 1);
      logic.setSortLoadedByTitle(true);
      expect(logic.gallerySelectionEpoch.value, epoch + 1);
      final firstProjection = logic.visibleGalleries;
      final original = firstProjection.single;
      expect(original.gid, 801);
      expect(logic.openRandomLoadedGallery(), isTrue);
      expect(logic.opened.single, same(original));
      expect(site.queries, [query]);

      await logic.loadMore();
      expect(logic.scannedGalleryCount, 4);
      expect(logic.loadedGalleryCount, 3);
      expect(_gids(logic.visibleGalleries), [801]);
      expect(logic.loadedPageCount, 2);
      expect(logic.hasNextPage, isTrue);
      expect(logic.isLoadedRangeComplete, isFalse);
      expect(site.queries, [
        query,
        {...query, 'next': '760-5'}
      ]);

      await logic.loadMore();
      expect(logic.loadedPageCount, 3);
      expect(logic.hasNextPage, isFalse);
      expect(logic.hasPreviousPage, isFalse);
      expect(logic.isLoadedRangeComplete, isTrue);
      expect(_gids(logic.state.galleries), [801, 802, 803, 804]);
      expect(_gids(logic.visibleGalleries), [804, 801]);
      expect(logic.visibleGalleries, same(logic.visibleGalleries));
      expect(logic.gallerySelectionPosition(original, 1), 0);
      expect(logic.gallerySelectionPosition(logic.visibleGalleries.first, 0), 3);
      expect(logic.isCurrentGalleryAt(0, original), isTrue);
      expect(logic.isCurrentGalleryAt(1, logic.state.galleries[1]), isFalse);
      expect(logic.openRandomLoadedGallery(random: Random(48)), isTrue);
      expect(logic.opened.last.gid, anyOf(801, 804));
      await logic.loadMore();
      await logic.loadBefore();
      logic.setLocalGalleryCategory('Game CG');
      expect(logic.visibleGalleries, isEmpty);
      expect(logic.canOpenRandomLoadedGallery, isFalse);
      expect(logic.openRandomLoadedGallery(), isFalse);
      expect(logic.isCurrentGalleryAt(0, original), isFalse);
      expect(site.queries, [
        query,
        {...query, 'next': '760-5'},
        {...query, 'next': '733-4'}
      ]);
    }),
  );

  test(
    'date seek and refresh discard outstanding pages and prepend preserves selections and the other cursor',
    () => _exercise((logic, site) async {
      final firstAppendStarted = Completer<void>();
      final firstAppend = Completer<String>();
      final secondAppendStarted = Completer<void>();
      final secondAppend = Completer<String>();
      var roots = 0;
      site.reply = (query) {
        if (query.containsKey('seek')) {
          expect(query, {'seek': '2022-06-02', 'next': '812-3'});
          return _page([(711, 'Series 2', 'Non-H'), (710, 'series 2', 'Non-H')], prev: '900-4', next: '750-2');
        }
        if (query.containsKey('prev')) {
          expect(query, {'prev': '900-4'});
          return _page([(776, 'Series 2', 'Non-H')], next: '701');
        }
        if (query['next'] == '812-3') {
          firstAppendStarted.complete();
          return firstAppend.future;
        }
        if (query['next'] == '750-2') {
          secondAppendStarted.complete();
          return secondAppend.future;
        }
        return roots++ == 0 ? _page([(812, 'Front row', 'Manga')], next: '812-3') : _page([]);
      };

      await logic.loadMore();
      final older = logic.loadMore();
      await firstAppendStarted.future;
      await logic.jumpPage(DateTime(2022, 6, 2));
      firstAppend.complete(_page([(805, 'Late row', 'Manga')], next: '804'));
      await older;
      expect(_gids(logic.state.galleries), [711, 710]);
      expect(logic.loadedPageCount, 1);
      expect(logic.hasPreviousPage, isTrue);
      expect(logic.hasNextPage, isTrue);
      expect(logic.isLoadedRangeComplete, isFalse);

      final selected = logic.state.galleries.first;
      logic.setSortLoadedByTitle(true);
      final epoch = logic.gallerySelectionEpoch.value;
      expect(_gids(logic.visibleGalleries), [711, 710]);
      await logic.handlePullDown();
      expect(_gids(logic.visibleGalleries), [776, 711, 710]);
      expect(logic.gallerySelectionEpoch.value, epoch);
      expect(logic.gallerySelectionPosition(selected, 1), 0);
      expect(logic.gallerySelectionPosition(logic.visibleGalleries.first, 0), -1);
      expect(logic.isCurrentGalleryAt(0, selected), isTrue);
      expect(logic.loadedPageCount, 2);
      expect(logic.hasPreviousPage, isFalse);
      expect(logic.hasNextPage, isTrue);
      expect(logic.state.nextGid, '750-2');

      final beforeRefresh = logic.loadMore();
      await secondAppendStarted.future;
      await logic.handleRefresh();
      secondAppend.complete(_page([(702, 'Late again', 'Non-H')], next: '700'));
      await beforeRefresh;
      expect(logic.state.galleries, isEmpty);
      expect(logic.loadedPageCount, 1);
      expect(logic.scannedGalleryCount, 0);
      expect(logic.isLoadedRangeComplete, isTrue);
      expect(logic.gallerySelectionEpoch.value, epoch + 1);
      expect(logic.isCurrentGalleryAt(0, selected), isFalse);
      expect(site.queries, [
        <String, String>{},
        {'next': '812-3'},
        {'seek': '2022-06-02', 'next': '812-3'},
        {'prev': '900-4'},
        {'next': '750-2'},
        <String, String>{},
      ]);
    }),
  );

  test(
    'new query and folder reject late results and follow a pending site sort with their own parameters',
    () => _exercise((logic, site) async {
      final oldStarted = Completer<void>();
      final oldReply = Completer<String>();
      final sortStarted = Completer<void>();
      final sortReply = Completer<String>();
      var published = false;
      site.reply = (query) async {
        if (query['inline_set'] == 'fs_p') {
          sortStarted.complete();
          final body = await sortReply.future;
          published = true;
          return body;
        }
        if (query['f_search'] == 'old term') {
          oldStarted.complete();
          return oldReply.future;
        }
        return _page([(505, 'Current result', 'Manga')], published: published);
      };

      final old = logic.submitFavoriteKeyword('old term');
      await oldStarted.future;
      await logic.applyFavoriteSearchConfig(SearchConfig(keyword: 'new term', searchFavoriteCategoryIndex: 6));
      oldReply.complete(_page([(502, 'Outdated result', 'Non-H')], next: '502'));
      await old;
      expect(_gids(logic.state.galleries), [505]);
      expect(logic.isLoadedRangeComplete, isTrue);

      final sort = logic.setFavoriteSortOrder(FavoriteSortOrder.publishedTime);
      await sortStarted.future;
      final newQuery = logic.submitFavoriteKeyword(' qualifiers tag:"ink" ');
      await Future<void>.delayed(Duration.zero);
      expect(logic.loadedPageCount, 0);
      expect(logic.isLoadedRangeComplete, isFalse);
      expect(site.queries.last, {'inline_set': 'fs_p'});
      sortReply.complete(_page([(504, 'Sort response from a different folder', 'Manga')], published: true));
      await sort;
      await newQuery;
      await logic.submitFavoriteKeyword('');
      await logic.setFavoriteFolder(null);
      expect(site.queries, [
        {'f_search': 'old term'},
        {'f_search': 'new term', 'favcat': '6'},
        {'inline_set': 'fs_p'},
        {'f_search': 'qualifiers tag:"ink"', 'favcat': '6'},
        {'f_search': '', 'favcat': '6'},
        {'f_search': ''},
      ]);
      expect(_gids(logic.state.galleries), [505]);
      expect(logic.state.favoriteSortOrder, FavoriteSortOrder.publishedTime);
    }),
  );

  test('signed-out and unrecognized HTML cannot mark the range complete', () {
    for (final html in ['<form name="ipb_login_form"><input type="password"></form>', '<p>Unknown response</p>']) {
      expect(() => EHSpiderParser.favoriteGalleryPage2GalleryPageInfo(Headers(), html), throwsA(isA<EHSiteException>()));
    }
  });
}

List<int> _gids(Iterable<Gallery> rows) => rows.map((row) => row.gid).toList();

String _page(List<_Row> rows, {String? prev, String? next, bool published = false}) {
  return '''
<div class="nosel"><div class="fp">Sample folder</div></div>
<div class="searchnav"><div><select><option selected>${published ? 'Published Time' : 'Favorited Time'}</option></select></div></div>
${prev == null ? '' : '<a id="uprev" href="/favorites.php?prev=$prev">Previous</a>'}
${next == null ? '' : '<a id="unext" href="/favorites.php?next=$next">Next</a>'}
<table class="itg gltc"><tbody>
${rows.map((row) {
    final (gid, title, category) = row;
    return '''
<tr>
  <td class="gl1c"><div class="cn">$category</div></td>
  <td class="gl2c"><div class="glthumb"><div><img src="https://example.invalid/cover" style="height:10px;width:10px"></div></div>
    <div><div id="posted_$gid">2024-05-12 12:00</div><div class="ir" style="background-position:-16px -1px"></div></div></td>
  <td class="gl3c glname"><a href="https://e-hentai.org/g/$gid/fixture001/"><div class="glink">$title</div></a></td>
</tr>''';
  }).join()}
</tbody></table>''';
}

class _TestFavoriteLogic extends FavoritePageLogic {
  final opened = <Gallery>[];

  @override
  bool get autoLoadForFirstTime => false;

  @override
  void handleTapGalleryCard(Gallery gallery) => opened.add(gallery);
}

class _Site {
  final queries = <Map<String, String>>[];
  late _Reply reply;

  Future<void> serve(HttpRequest request) async {
    try {
      expect(request.method, 'GET');
      expect(request.uri.path, '/favorites.php');
      expect(request.headers.value(HttpHeaders.cookieHeader), contains('ipb_member_id=991'));
      final query = request.uri.queryParameters;
      queries.add(query);
      request.response.headers.contentType = ContentType.html;
      request.response.write(await reply(query));
    } finally {
      await request.response.close();
    }
  }
}

Future<void> _exercise(Future<void> Function(_TestFavoriteLogic, _Site) action) async {
  final root = await Directory.systemTemp.createTemp('jhentai-favorite-browse-');
  final oldPlatform = debugDefaultTargetPlatformOverride;
  final oldProxy = SystemNetworkProxyPlatform.instance;
  final oldDb = appDb;
  final oldPaths = pathService;
  final oldRequest = ehRequest;
  final oldNetwork = networkSetting;
  final oldUsers = userSetting;
  final oldSite = ehSetting;
  final oldIsolate = isolateService;
  final oldLog = log;
  final oldDbWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final site = _Site();
  final overrides = _LoopbackOverrides(server.port);
  server.listen(site.serve);
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  SystemNetworkProxyPlatform.instance = _NoProxy();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  log = _TestLog();
  pathService = PathService()
    ..appDocDir = root
    ..tempDir = root;
  appDb = AppDb();
  ehSetting = EHSetting();
  networkSetting = NetworkSetting()..proxyType.value = JProxyType.direct;
  userSetting = UserSetting()
    ..ipbMemberId.value = 991
    ..ipbPassHash.value = 'synthetic-fixture-hash';
  isolateService = _InlineIsolate();
  ehRequest = EHRequest();
  try {
    await localConfigService.write(
      configKey: ConfigEnum.ehCookie,
      value: jsonEncode(['ipb_member_id=991', 'ipb_pass_hash=synthetic-fixture-hash']),
    );
    await HttpOverrides.runWithHttpOverrides(() async {
      await ehRequest.doInitBean();
      final logic = Get.put<FavoritePageLogic>(_TestFavoriteLogic()) as _TestFavoriteLogic;
      try {
        await logic.state.searchConfigInitCompleter.future;
        await action(logic, site);
      } finally {
        Get.delete<FavoritePageLogic>();
      }
    }, overrides);
  } finally {
    for (final client in overrides.clients) {
      client.close(force: true);
    }
    await server.close(force: true);
    await appDb.close();
    appDb = oldDb;
    pathService = oldPaths;
    ehRequest = oldRequest;
    networkSetting = oldNetwork;
    userSetting = oldUsers;
    ehSetting = oldSite;
    isolateService = oldIsolate;
    log = oldLog;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = oldDbWarning;
    SystemNetworkProxyPlatform.instance = oldProxy;
    debugDefaultTargetPlatformOverride = oldPlatform;
    await root.delete(recursive: true);
  }
}

class _InlineIsolate extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async {
    try {
      return await callback(message);
    } catch (error, stack) {
      throw StateError('$error\n$stack');
    }
  }
}

class _TestLog extends LogService {
  @override
  void trace(Object msg, [bool withStack = false]) {}

  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => fail('$msg: ${error is Object Function() ? error() : error}');
}

class _NoProxy extends SystemNetworkProxyPlatform {
  @override
  Future<bool> getProxyEnable() async => false;
}

class _LoopbackOverrides extends HttpOverrides {
  _LoopbackOverrides(this.port);

  final int port;
  final clients = <HttpClient>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final native = createProxyHttpClient()..findProxy = (_) => 'DIRECT';
    clients.add(native);
    return _LoopbackClient(native, port);
  }
}

class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.native, this.port);

  final HttpClient native;
  final int port;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    expect(url.host, 'e-hentai.org');
    return native.openUrl(method, Uri.http('127.0.0.1:$port', url.path, url.queryParameters));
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
