import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart';
import 'package:get/get_rx/src/rx_types/rx_types.dart';
import 'package:get/get_rx/src/rx_workers/rx_workers.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:get/get_utils/src/platform/platform.dart';
import 'package:intl/intl.dart';
import 'package:j_downloader/j_downloader.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/network/eh_ip_provider.dart';
import 'package:jhentai/src/network/eh_timeout_translator.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/favorite_write_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/ranklist_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/proxy_util.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:path/path.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewCookieManager;
import '../service/jh_service.dart';
import '../service/local_config_service.dart';
import '../setting/network_setting.dart';
import 'eh_cache_manager.dart';
import 'eh_cookie_manager.dart';
import 'favorite_popup.dart';
import 'ranklist_cooldown_store.dart';
import 'ranklist_http_adapter.dart';
import 'ranklist_request_gate.dart';

EHRequest ehRequest = EHRequest();

class TagSuggestionRateLimit implements Exception {
  const TagSuggestionRateLimit(this.retryAfter);

  final DateTime? retryAfter;
}

class EHRequest with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  final _ranklistGate = RanklistRequestGate(timing: ranklistSetting.timing, cooldownStore: const RanklistCooldownStore());
  final _galleryMetadataGate = SiteRequestGate(
    defaultTiming: const (requestInterval: Duration(seconds: 1), fallbackCooldown: Duration(minutes: 5)),
    cooldownStore: const RanklistCooldownStore(null, ConfigEnum.galleryMetadataCooldown),
    siteWarning: _galleryMetadataLimitWarning,
    endpointName: 'gallery metadata',
  );
  final _favoriteGate = SiteRequestGate(
    defaultTiming: const (requestInterval: Duration(milliseconds: 250), fallbackCooldown: Duration(minutes: 5)),
    cooldownStore: const RanklistCooldownStore(null, ConfigEnum.favoriteCooldown),
    siteWarning: _favoriteSiteRateWarning,
    endpointName: 'favorites',
  );
  late final _searchResumeGates = {
    for (final site in SearchResumeSite.values)
      site: SiteRequestGate(
        defaultTiming: const (requestInterval: Duration.zero, fallbackCooldown: Duration(minutes: 5)),
        cooldownStore: RanklistCooldownStore(null, switch (site) {
          SearchResumeSite.eh => ConfigEnum.searchResumeEhCooldown,
          SearchResumeSite.ex => ConfigEnum.searchResumeExCooldown,
        }),
        siteWarning: _searchResumeRateWarning,
        endpointName: 'saved search',
      ),
  };
  final _searchResumeCooldownRestores = <SearchResumeSite, Future<void>>{};
  final _tagSuggestionCooldowns = <SearchResumeSite, DateTime>{};
  late final _favoriteCooldownRestore = _favoriteGate.restoreCooldown();
  late final favoriteWrites = FavoriteWriteService(this);
  final favoriteSessionRevision = 0.obs;

  static const galleryMetadataRequestLimit = 25;

  DateTime? get activeGalleryMetadataCooldownUntil => _galleryMetadataGate.activeCooldownUntil;

  final ranklistAccountRevision = 0.obs;

  DateTime? get ranklistCooldownUntil => RanklistSetting.isSupported ? _ranklistGate.cooldownUntil : null;

  Future<void> finishRanklistCooldownWrites() => _ranklistGate.finishCooldownWrites();

  Future<void> finishFavoriteCooldownWrites() => _favoriteGate.finishCooldownWrites();

  late final Dio _dio;
  late final EHCookieManager _cookieManager;
  late final EHCacheManager _cacheManager;
  late final EHIpProvider _ehIpProvider;
  late final String systemProxyAddress;

  List<Cookie> get cookies => List.unmodifiable(_cookieManager.cookies);

  FavoriteSession? get favoriteSession {
    if (!_cookieManager.matchesAccount(userSetting.ipbMemberId.value, userSetting.ipbPassHash.value)) {
      return null;
    }
    return (isEH: ehSetting.site.value == 'EH', revision: favoriteSessionRevision.value);
  }

  static const String domainFrontingExtraKey = 'JHDF';

  @override
  List<JHLifeCircleBean> get initDependencies =>
      super.initDependencies..addAll([networkSetting, ehSetting, if (RanklistSetting.isSupported) ranklistSetting]);

  @override
  Future<void> doInitBean() async {
    _dio = Dio(BaseOptions(
      connectTimeout: Duration(milliseconds: networkSetting.connectTimeout.value),
      receiveTimeout: Duration(milliseconds: networkSetting.receiveTimeout.value),
    ));

    systemProxyAddress = await getSystemProxyAddress();
    await _initProxy();
    await _galleryMetadataGate.restoreCooldown();
    if (RanklistSetting.isSupported) {
      await _ranklistGate.restoreCooldown();
    }
    _dio.httpClientAdapter = RanklistHttpAdapter(
      onResponseHeaders: RanklistSetting.isSupported ? _ranklistGate.observeResponseHeaders : null,
      onGalleryMetadataResponseHeaders: _galleryMetadataGate.observeResponseHeaders,
      onFavoriteResponseHeaders: _favoriteGate.observeResponseHeaders,
    );

    await _initCookieManager();

    _initCacheManager();

    _initDomainFronting();
    _initCertificateForAndroidWithOldVersion();

    _ehIpProvider = RoundRobinIpProvider(NetworkSetting.host2IPs);

    _initTimeOutTranslator();

    ever(ehSetting.site, (_) {
      _advanceFavoriteSession();
      _cookieManager.removeCookies(['sp']);
    });
    ever(userSetting.ipbMemberId, (_) => _advanceFavoriteSession());
    ever(userSetting.ipbPassHash, (_) => _advanceFavoriteSession());
    ever(networkSetting.connectTimeout, (_) {
      setConnectTimeout(networkSetting.connectTimeout.value);
    });
    ever(networkSetting.receiveTimeout, (_) {
      setReceiveTimeout(networkSetting.receiveTimeout.value);
    });
  }

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> _initProxy() async {
    SocksProxy.initProxy(
      onCreate: (client) => client.badCertificateCallback = (_, String host, __) {
        return networkSetting.allIPs.contains(host);
      },
      findProxy: await findProxySettingFunc(() => systemProxyAddress),
    );
  }

  Future<void> _initCookieManager() async {
    _cookieManager = EHCookieManager(
      localConfigService,
      onAccountChanged: () => ranklistAccountRevision.value++,
      onFavoriteSessionChanged: (accountChanged) {
        if (accountChanged || ehSetting.site.value != 'EH') {
          _advanceFavoriteSession();
        }
      },
    );
    await _cookieManager.initCookies();
    _dio.interceptors.add(_cookieManager);
  }

  void _advanceFavoriteSession() {
    favoriteWrites.resetSession();
    favoriteSessionRevision.value++;
  }

  void _initCacheManager() {
    _cacheManager = EHCacheManager(
      options: CacheOptions(
        policy: CachePolicy.disable,
        expire: networkSetting.pageCacheMaxAge.value,
        store: SqliteCacheStore(appDb: appDb),
      ),
    );
    _dio.interceptors.add(_cacheManager);
  }

  void _initDomainFronting() {
    /// domain fronting interceptor
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (RequestOptions options, RequestInterceptorHandler handler) {
        if (networkSetting.enableDomainFronting.isFalse) {
          handler.next(options);
          return;
        }

        String rawPath = options.path;
        String host = options.uri.host;
        if (!_ehIpProvider.supports(host)) {
          handler.next(options);
          return;
        }

        String ip = _ehIpProvider.nextIP(host);
        handler.next(options.copyWith(
          path: rawPath.replaceFirst(host, ip),
          headers: {...options.headers, 'host': host},
          extra: options.extra..[domainFrontingExtraKey] = {'host': host, 'ip': ip},
        ));
      },
      onError: (DioException e, ErrorInterceptorHandler handler) {
        if (!e.requestOptions.extra.containsKey(domainFrontingExtraKey)) {
          handler.next(e);
          return;
        }

        if (e.type == DioExceptionType.connectionTimeout || e.type == DioExceptionType.badResponse || e.type == DioExceptionType.connectionError) {
          String host = e.requestOptions.extra[domainFrontingExtraKey]['host'];
          String ip = e.requestOptions.extra[domainFrontingExtraKey]['ip'];
          _ehIpProvider.addUnavailableIp(host, ip);
          log.info('Add unavailable host-ip: $host-$ip');
        }

        handler.next(e);
      },
    ));
  }

  /// https://github.com/dart-lang/io/issues/83
  void _initCertificateForAndroidWithOldVersion() {
    if (GetPlatform.isAndroid) {
      const isrgRootX1 = '''-----BEGIN CERTIFICATE-----
MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw
TzELMAkGA1UEBhMCVVMxKTAnBgNVBAoTIEludGVybmV0IFNlY3VyaXR5IFJlc2Vh
cmNoIEdyb3VwMRUwEwYDVQQDEwxJU1JHIFJvb3QgWDEwHhcNMTUwNjA0MTEwNDM4
WhcNMzUwNjA0MTEwNDM4WjBPMQswCQYDVQQGEwJVUzEpMCcGA1UEChMgSW50ZXJu
ZXQgU2VjdXJpdHkgUmVzZWFyY2ggR3JvdXAxFTATBgNVBAMTDElTUkcgUm9vdCBY
MTCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAK3oJHP0FDfzm54rVygc
h77ct984kIxuPOZXoHj3dcKi/vVqbvYATyjb3miGbESTtrFj/RQSa78f0uoxmyF+
0TM8ukj13Xnfs7j/EvEhmkvBioZxaUpmZmyPfjxwv60pIgbz5MDmgK7iS4+3mX6U
A5/TR5d8mUgjU+g4rk8Kb4Mu0UlXjIB0ttov0DiNewNwIRt18jA8+o+u3dpjq+sW
T8KOEUt+zwvo/7V3LvSye0rgTBIlDHCNAymg4VMk7BPZ7hm/ELNKjD+Jo2FR3qyH
B5T0Y3HsLuJvW5iB4YlcNHlsdu87kGJ55tukmi8mxdAQ4Q7e2RCOFvu396j3x+UC
B5iPNgiV5+I3lg02dZ77DnKxHZu8A/lJBdiB3QW0KtZB6awBdpUKD9jf1b0SHzUv
KBds0pjBqAlkd25HN7rOrFleaJ1/ctaJxQZBKT5ZPt0m9STJEadao0xAH0ahmbWn
OlFuhjuefXKnEgV4We0+UXgVCwOPjdAvBbI+e0ocS3MFEvzG6uBQE3xDk3SzynTn
jh8BCNAw1FtxNrQHusEwMFxIt4I7mKZ9YIqioymCzLq9gwQbooMDQaHWBfEbwrbw
qHyGO0aoSCqI3Haadr8faqU9GY/rOPNk3sgrDQoo//fb4hVC1CLQJ13hef4Y53CI
rU7m2Ys6xt0nUW7/vGT1M0NPAgMBAAGjQjBAMA4GA1UdDwEB/wQEAwIBBjAPBgNV
HRMBAf8EBTADAQH/MB0GA1UdDgQWBBR5tFnme7bl5AFzgAiIyBpY9umbbjANBgkq
hkiG9w0BAQsFAAOCAgEAVR9YqbyyqFDQDLHYGmkgJykIrGF1XIpu+ILlaS/V9lZL
ubhzEFnTIZd+50xx+7LSYK05qAvqFyFWhfFQDlnrzuBZ6brJFe+GnY+EgPbk6ZGQ
3BebYhtF8GaV0nxvwuo77x/Py9auJ/GpsMiu/X1+mvoiBOv/2X/qkSsisRcOj/KK
NFtY2PwByVS5uCbMiogziUwthDyC3+6WVwW6LLv3xLfHTjuCvjHIInNzktHCgKQ5
ORAzI4JMPJ+GslWYHb4phowim57iaztXOoJwTdwJx4nLCgdNbOhdjsnvzqvHu7Ur
TkXWStAmzOVyyghqpZXjFaH3pO3JLF+l+/+sKAIuvtd7u+Nxe5AW0wdeRlN8NwdC
jNPElpzVmbUq4JUagEiuTDkHzsxHpFKVK7q4+63SM1N95R1NbdWhscdCb+ZAJzVc
oyi3B43njTOQ5yOf+1CceWxG1bQVs5ZufpsMljq4Ui0/1lvh+wjChP4kqKOJ2qxq
4RgqsahDYVvTH9w7jXbyLeiNdd8XM2w9U/t7y0Ff/9yi0GE44Za4rF2LN9d11TPA
mRGunUHBcnWEvgJBQl9nJEiU0Zsnvgc/ubhPgXRR4Xq37Z0j4r7g1SgEEzwxA57d
emyPxgcYxn/eR44/KJ4EBs+lVDR3veyJm+kXQ99b21/+jh5Xos1AnX5iItreGCc=
-----END CERTIFICATE-----
''';
      SecurityContext.defaultContext.setTrustedCertificatesBytes(Uint8List.fromList(isrgRootX1.codeUnits));
    }
  }

  void _initTimeOutTranslator() {
    _dio.interceptors.add(EHTimeoutTranslator());
  }

  Future<void> storeEHCookies(List<Cookie> cookies) {
    return _cookieManager.storeEHCookies(cookies);
  }

  Future<bool> removeAllCookies() {
    return _cookieManager.removeAllCookies(clearImmediately: UIConfig.isMacOS);
  }

  Future<void> removeCacheByUrl(String url) {
    return _cacheManager.removeCacheByUrl(url);
  }

  Future<void> removeCacheByGalleryUrlAndPage(String galleryUrl, int pageIndex) {
    Uri uri = Uri.parse(galleryUrl);
    uri = uri.replace(queryParameters: {'p': pageIndex.toString()});

    List<Future> futures = [];
    futures.add(removeCacheByUrlPrefix(uri.toString()));

    NetworkSetting.host2IPs[uri.host]?.forEach((ip) {
      futures.add(removeCacheByUrlPrefix(uri.replace(host: ip).toString()));
    });

    return Future.wait(futures);
  }

  Future<void> removeCacheByUrlPrefix(String url) {
    return _cacheManager.removeCacheByUrlPrefix(url);
  }

  Future<void> removeAllCache() {
    return _cacheManager.removeAllCache();
  }

  ProxyConfig? currentProxyConfig() {
    switch (networkSetting.proxyType.value) {
      case JProxyType.system:
        if (systemProxyAddress.trim().isEmpty) {
          return null;
        }
        return ProxyConfig(
          type: ProxyType.http,
          address: systemProxyAddress,
        );
      case JProxyType.http:
        return ProxyConfig(
          type: ProxyType.http,
          address: networkSetting.proxyAddress.value,
          username: networkSetting.proxyUsername.value,
          password: networkSetting.proxyPassword.value,
        );
      case JProxyType.socks5:
        return ProxyConfig(
          type: ProxyType.socks5,
          address: networkSetting.proxyAddress.value,
          username: networkSetting.proxyUsername.value,
          password: networkSetting.proxyPassword.value,
        );
      case JProxyType.socks4:
        return ProxyConfig(
          type: ProxyType.socks4,
          address: networkSetting.proxyAddress.value,
          username: networkSetting.proxyUsername.value,
          password: networkSetting.proxyPassword.value,
        );
      case JProxyType.direct:
        return ProxyConfig(
          type: ProxyType.direct,
          address: '',
        );
    }
  }

  void setConnectTimeout(int connectTimeout) {
    _dio.options.connectTimeout = Duration(milliseconds: connectTimeout);
  }

  void setReceiveTimeout(int receiveTimeout) {
    _dio.options.receiveTimeout = Duration(milliseconds: receiveTimeout);
  }

  Future<T> requestLogin<T>(String userName, String passWord, HtmlParser<T> parser) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EForums,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      queryParameters: {'act': 'Login', 'CODE': '01'},
      data: {
        'referer': 'https://forums.e-hentai.org/index.php?',
        'b': '',
        'bt': '',
        'UserName': userName,
        'PassWord': passWord,
        'CookieDate': 365,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<void> requestLogout() async {
    await removeAllCookies();
    await userSetting.clearBeanConfig();
    if (GetPlatform.isWindows || GetPlatform.isLinux) {
      Directory directory = Directory(join(pathService.getVisibleDir().path, EHConsts.desktopWebviewDirectoryName));
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } else {
      await WebViewCookieManager().clearCookies();
    }
  }

  Future<T> requestHomePage<T>({HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(EHConsts.EHome);
    return _parseResponse(response, parser);
  }

  Future<T> requestNews<T>(HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(EHConsts.ENews);
    return _parseResponse(response, parser);
  }

  Future<T> requestForum<T>(int ipbMemberId, HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(
      EHConsts.EForums,
      queryParameters: {
        'showuser': ipbMemberId,
      },
    );
    return _parseResponse(response, parser);
  }

  /// [url]: used for file search
  Future<T> requestGalleryPage<T>({
    String? url,
    String? prevGid,
    String? nextGid,
    DateTime? seek,
    SearchConfig? searchConfig,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _getWithErrorHandler(
      url ?? searchConfig!.toPath(),
      queryParameters: {
        if (prevGid != null) 'prev': prevGid,
        if (nextGid != null) 'next': nextGid,
        if (seek != null) 'seek': DateFormat('yyyy-MM-dd').format(seek),
        ...?searchConfig?.toQueryParameters(),
      },
    );
    return _parseResponse(response, parser);
  }

  DateTime? searchResumeCooldownUntil(SearchResumeSite site) => _searchResumeGates[site]!.activeCooldownUntil;

  Future<GalleryPageInfo> requestSearchResumePage({
    required SearchResumeSite site,
    required SearchConfig config,
    required GalleryPageRequest page,
    required bool Function() isCurrent,
    required bool allowAfterCooldown,
  }) async {
    final gate = _searchResumeGates[site]!;
    await _searchResumeCooldownRestores.putIfAbsent(site, gate.restoreCooldown);
    final token = CancelToken();
    void checkBeforeSend() {
      if (!isCurrent() && !token.isCancelled) {
        token.cancel();
      }
    }

    final response = await gate.request<String>(
      cancelToken: token,
      canStart: isCurrent,
      allowAfterCooldown: allowAfterCooldown,
      send: () => _dio.get<String>(
        site.indexUrl,
        queryParameters: {
          if (page.prevGid != null) 'prev': page.prevGid,
          if (page.nextGid != null) 'next': page.nextGid,
          if (page.seek != null) 'seek': DateFormat('yyyy-MM-dd').format(page.seek!),
          ...config.toQueryParameters(),
        },
        cancelToken: token,
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: false,
          validateStatus: (_) => true,
          extra: {
            EHCookieManager.preserveCookieJarExtraKey: true,
            RanklistHttpAdapter.searchResumeGuardExtraKey: (beforeSend: checkBeforeSend, observeHeaders: gate.observeResponseHeaders),
          },
        ),
      ),
    );
    checkBeforeSend();
    if (token.isCancelled) {
      throw token.cancelError!;
    }

    final positioned = !isFirstGalleryPageRequest(page);
    final status = response.statusCode;
    if (status != HttpStatus.ok) {
      if (positioned &&
          const {HttpStatus.badRequest, HttpStatus.notFound, HttpStatus.gone, HttpStatus.unprocessableEntity}.contains(status) &&
          EHSpiderParser.isExpiredSearchCursor(response.data, gone: status == HttpStatus.gone)) {
        throw const SearchCursorExpired();
      }
      throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
    }
    try {
      return await _parseResponse(response, EHSpiderParser.resumeSearchPage2GalleryPageInfo);
    } on SearchCursorExpired {
      if (positioned) {
        rethrow;
      }
      throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
    }
  }

  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _getWithErrorHandler(
      galleryUrl,
      queryParameters: {
        'p': thumbnailsPageIndex,

        /// show all comments
        'hc': preferenceSetting.showAllComments.isTrue ? 1 : 0,
      },
      cancelToken: cancelToken,
      options: useCacheIfAvailable ? CacheOptions.cacheOptions.toOptions() : CacheOptions.noCacheOptions.toOptions(),
    );
    return _parseResponse(response, parser);
  }

  /// Reads page zero of a previously cached detail page without reaching the site.
  Future<T?> readCachedDetailPage<T>({required String galleryUrl, required HtmlParser<T> parser}) async {
    final first = preferenceSetting.showAllComments.isTrue ? 1 : 0;
    for (final showComments in [first, 1 - first]) {
      try {
        final response = await EHCacheManager.readCachedGet(galleryUrl, {'p': 0, 'hc': showComments});
        if (response != null) {
          return await _parseResponse(response, parser);
        }
      } catch (_) {
        // Another variant may have a usable page.
      }
    }
    return null;
  }

  Future<T> requestGalleryMetadata<T>({
    required int gid,
    required String token,
    required HtmlParser<T> parser,
  }) =>
      requestGalleryMetadatas(list: [(gid: gid, token: token)], parser: parser);

  Future<T> requestGalleryMetadatas<T>({
    required List<({int gid, String token})> list,
    required HtmlParser<T> parser,
    CancelToken? cancelToken,
  }) async {
    if (list.isEmpty || list.length > galleryMetadataRequestLimit) {
      throw ArgumentError('gdata requires between 1 and $galleryMetadataRequestLimit galleries');
    }
    final token = cancelToken ?? CancelToken();
    final gids = [for (final gallery in list) [gallery.gid, gallery.token]];
    await _galleryMetadataGate.restoreCooldown();
    final Response<String> response;
    try {
      response = await _galleryMetadataGate.request<String>(
        cancelToken: token,
        allowAfterCooldown: true,
        send: () => _dio.post<String>(
          EHConsts.EHApi,
          cancelToken: token,
          options: Options(
            contentType: Headers.jsonContentType,
            responseType: ResponseType.plain,
            followRedirects: false,
            extra: {
              EHCookieManager.anonymousRequestExtraKey: true,
              RanklistHttpAdapter.galleryMetadataRequestExtraKey: true,
            },
          ),
          data: {'method': 'gdata', 'gidlist': gids, 'namespace': 1},
        ),
      );
    } on DioException catch (error) {
      throw _convertExceptionIfGalleryDeleted(error);
    }
    _emitEHExceptionIfFailed(response);
    final result = await _parseResponse(response, parser);
    if (token.isCancelled) {
      throw token.cancelError!;
    }
    return result;
  }

  Future<T> requestRanklistPage<T>({
    required RanklistType ranklistType,
    required int pageNo,
    required HtmlParser<T> parser,
    CancelToken? cancelToken,
    bool allowAfterCooldown = false,
    void Function(bool waiting, DateTime? until)? onWaitChanged,
    bool Function()? canStart,
  }) async {
    final parameters = {'tl': ranklistType.siteParameter, 'p': pageNo};
    if (!RanklistSetting.isSupported) {
      final response = await _getWithErrorHandler(EHConsts.ERanklist, queryParameters: parameters, cancelToken: cancelToken);
      return _parseResponse(response, parser);
    }

    final token = cancelToken ?? CancelToken();
    final account = ranklistAccountRevision.value;
    final Response<String> response;
    try {
      response = await _ranklistGate.request<String>(
        cancelToken: token,
        allowAfterCooldown: allowAfterCooldown,
        onWaitChanged: onWaitChanged,
        canStart: () => account == ranklistAccountRevision.value && (canStart?.call() ?? true),
        send: () => _dio.get<String>(
          EHConsts.ERanklist,
          queryParameters: parameters,
          cancelToken: token,
          options: Options(responseType: ResponseType.plain, followRedirects: false, extra: {RanklistHttpAdapter.requestExtraKey: true}),
        ),
      );
    } on DioException catch (error) {
      throw _convertExceptionIfGalleryDeleted(error);
    }
    void checkAccount() {
      if (account != ranklistAccountRevision.value && !token.isCancelled) {
        token.cancel();
      }
      if (token.isCancelled) {
        throw token.cancelError!;
      }
    }

    checkAccount();
    _emitEHExceptionIfFailed(response, checkFatalError: false);
    final result = await _parseResponse(response, parser);
    checkAccount();
    return result;
  }

  Future<T> requestSubmitRating<T>(int gid, String token, int apiuid, String apikey, int rating, HtmlParser<T> parser) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      data: {
        'apikey': apikey,
        'apiuid': apiuid,
        'gid': gid,
        'method': "rategallery",
        'rating': rating,
        'token': token,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestPopupPage<T>(int gid, String token, String act, HtmlParser<T> parser) async {
    /// eg: ?gid=2165080&t=725f6a7a58&act=addfav
    Response response = await _getWithErrorHandler(
      EHConsts.EPopup,
      queryParameters: {
        'gid': gid,
        't': token,
        'act': act,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestFavoritePage<T>(HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(EHConsts.EFavorite);

    return _parseResponse(response, parser);
  }

  Future<T> requestChangeFavoriteSortOrder<T>(FavoriteSortOrder sortOrder, {HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(
      EHConsts.EFavorite,
      queryParameters: {
        'inline_set': sortOrder == FavoriteSortOrder.publishedTime ? 'fs_p' : 'fs_f',
      },
    );

    return _parseResponse(response, parser);
  }

  /// favcat: the favorite tag index
  Future<T> requestAddFavorite<T>(int gid, String token, int favcat, String note, {HtmlParser<T>? parser}) async {
    /// eg: ?gid=2165080&t=725f6a7a58&act=addfav
    Response response = await _postWithErrorHandler(
      EHConsts.EPopup,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      queryParameters: _favoriteParameters(gid, token),
      data: _favoriteForm(favcat, note, editing: false),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestRemoveFavorite<T>(int gid, String token, {HtmlParser<T>? parser}) async {
    /// eg: ?gid=2165080&t=725f6a7a58&act=addfav
    Response response = await _postWithErrorHandler(
      EHConsts.EPopup,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      queryParameters: _favoriteParameters(gid, token),
      data: _favoriteForm(null, '', editing: true),
    );
    return _parseResponse(response, parser);
  }

  static Map<String, dynamic> _favoriteParameters(int gid, String token) => {'gid': gid, 't': token, 'act': 'addfav'};

  static Map<String, dynamic> _favoriteForm(int? category, String note, {required bool editing}) => {
        'favcat': category ?? 'favdel',
        'favnote': note,
        'apply': editing ? 'Apply Changes' : 'Add to Favorites',
        'update': 1,
      };

  Uri _favoriteUri(FavoriteSession session, String path) => Uri.parse(session.isEH ? EHConsts.EHIndex : EHConsts.EXIndex).replace(path: path);

  Uri _favoritePopupUri(FavoriteSession session, GalleryUrl gallery) {
    if (gallery.isEH != session.isEH) {
      throw const FavoriteRequestFailure(FavoriteWriteIssue.sourceMismatch);
    }
    if (gallery.gid <= 0 || !GalleryUrl.isValidToken(gallery.token)) {
      throw const FavoriteRequestFailure(FavoriteWriteIssue.invalidGallery);
    }
    return _favoriteUri(session, '/gallerypopups.php').replace(queryParameters: {
      for (final entry in _favoriteParameters(gallery.gid, gallery.token).entries) entry.key: entry.value.toString(),
    });
  }

  Future<FavoritePopupValue> readFavoritePopup(FavoriteSession session, GalleryUrl gallery, {CancelToken? cancelToken}) async {
    final uri = _favoritePopupUri(session, gallery);
    final response = await _requestManagedFavorite(session, uri, cancelToken: cancelToken);
    return parseFavoriteForm(validateFavoriteResponse(response, isEH: session.isEH), uri, response.data ?? '');
  }

  Future<void> submitFavoritePopup(
    FavoriteSession session,
    GalleryUrl gallery,
    FavoritePopupValue target, {
    required bool editing,
    required void Function() onSubmitted,
    CancelToken? cancelToken,
    bool Function()? canStart,
  }) async {
    final response = await _requestManagedFavorite(
      session,
      _favoritePopupUri(session, gallery),
      form: _favoriteForm(target.category, target.note, editing: editing),
      onSubmitted: onSubmitted,
      cancelToken: cancelToken,
      canStart: canStart,
    );
    validateFavoriteResponse(response, isEH: session.isEH, isSubmission: true);
  }

  Future<FavoriteStats> readFavoriteStats(FavoriteSession session) async {
    // The automatic counts refresh must leave resumption to a popup action.
    final response = await _requestManagedFavorite(session, _favoriteUri(session, '/favorites.php'), allowAfterCooldown: false);
    return parseFavoriteStats(validateFavoriteResponse(response, isEH: session.isEH));
  }

  Future<Response<String>> _requestManagedFavorite(
    FavoriteSession session,
    Uri uri, {
    Map<String, dynamic>? form,
    void Function()? onSubmitted,
    CancelToken? cancelToken,
    bool Function()? canStart,
    bool allowAfterCooldown = true,
  }) async {
    final isWrite = form != null;
    // Cancellation can prevent submission. Once a POST has started, let the
    // captured request settle and verify it without the caller's cancel token.
    final token = isWrite ? CancelToken() : cancelToken ?? CancelToken();
    bool canSend() => favoriteSession == session && cancelToken?.isCancelled != true && canStart?.call() != false;
    final watcher = isWrite ? null : ever(favoriteSessionRevision, (_) {
      if (favoriteSession != session && !token.isCancelled) {
        token.cancel();
      }
    });
    try {
      await _favoriteCooldownRestore;
      final response = await _favoriteGate.request<String>(
        cancelToken: token,
        canStart: canSend,
        allowAfterCooldown: allowAfterCooldown,
        send: () => _dio.requestUri<String>(
          uri,
          data: form,
          cancelToken: token,
          options: Options(
            method: isWrite ? 'POST' : 'GET',
            contentType: isWrite ? Headers.formUrlEncodedContentType : null,
            responseType: ResponseType.plain,
            responseDecoder: (bytes, _, __) => utf8.decode(bytes),
            followRedirects: false,
            persistentConnection: !isWrite,
            validateStatus: (_) => true,
            headers: {HttpHeaders.cacheControlHeader: 'no-cache, no-store', HttpHeaders.pragmaHeader: 'no-cache'},
            extra: {
              ...const CacheOptions(policy: CachePolicy.disable, expire: Duration.zero).toExtra(),
              EHCookieManager.preserveCookieJarExtraKey: true,
              RanklistHttpAdapter.favoriteSendGuardExtraKey: () {
                if (!canSend() && !token.isCancelled) {
                  token.cancel();
                }
                if (!token.isCancelled) {
                  onSubmitted?.call();
                }
              },
            },
          ),
        ),
      );
      if (favoriteSession != session) {
        throw const FavoriteRequestFailure(FavoriteWriteIssue.sessionChanged);
      }
      return response;
    } on SiteRequestCooldown catch (error) {
      throw FavoriteRequestFailure(FavoriteWriteIssue.rateLimited, retryAfter: error.until);
    } on DioException catch (error) {
      if (favoriteSession != session) {
        throw const FavoriteRequestFailure(FavoriteWriteIssue.sessionChanged);
      }
      throw FavoriteRequestFailure(error.type == DioExceptionType.cancel ? FavoriteWriteIssue.cancelled : FavoriteWriteIssue.connection);
    } finally {
      watcher?.dispose();
      if (isWrite && !token.isCancelled) {
        token.cancel();
      }
    }
  }

  Future<T> requestImagePage<T>(
    String href, {
    String? reloadKey,
    CancelToken? cancelToken,
    bool useCacheIfAvailable = true,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _getWithErrorHandler(
      href,
      queryParameters: {
        if (reloadKey != null) 'nl': reloadKey,
      },
      cancelToken: cancelToken,
      options: useCacheIfAvailable ? CacheOptions.cacheOptionsIgnoreParams.toOptions() : CacheOptions.noCacheOptionsIgnoreParams.toOptions(),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestTorrentPage<T>(int gid, String token, HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(
      EHConsts.ETorrent,
      queryParameters: {
        'gid': gid,
        't': token,
      },
      options: CacheOptions.cacheOptions.toOptions(),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestSettingPage<T>(HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(EHConsts.EUconfig);
    return _parseResponse(response, parser);
  }

  Future<T> createProfile<T>({HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EUconfig,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {
        'profile_action': 'create',
        'profile_name': 'JHenTai',
        'profile_set': '616',
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestMyTagsPage<T>({int tagSetNo = 1, required HtmlParser<T> parser}) async {
    Response response = await _getWithErrorHandler(
      EHConsts.EMyTags,
      queryParameters: {'tagset': tagSetNo},
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestStatPage<T>({required int gid, required String token, required HtmlParser<T> parser}) async {
    Response response = await _getWithErrorHandler(
      '${EHConsts.EStat}?gid=$gid&t=$token',
      options: CacheOptions.cacheOptions.toOptions(),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestAddWatchedTag<T>({
    required String tag,
    String? tagColor,
    required int tagWeight,
    required bool watch,
    required bool hidden,
    int tagSetNo = 1,
    HtmlParser<T>? parser,
  }) async {
    Map<String, dynamic> data = {
      'usertag_action': "add",
      'tagname_new': tag,
      'tagcolor_new': tagColor ?? "",
      'usertag_target': 0,
      'tagweight_new': tagWeight,
    };

    if (hidden) {
      data['taghide_new'] = 'on';
    }
    if (watch) {
      data['tagwatch_new'] = 'on';
    }

    Response response;
    try {
      response = await _postWithErrorHandler(
        EHConsts.EMyTags,
        options: Options(contentType: Headers.formUrlEncodedContentType),
        queryParameters: {'tagset': tagSetNo},
        data: data,
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 302) {
        response = e.response!;
      } else {
        rethrow;
      }
    }

    return _parseResponse(response, parser);
  }

  Future<T> requestDeleteWatchedTag<T>({required int watchedTagId, int tagSetNo = 1, HtmlParser<T>? parser}) async {
    Response response;
    try {
      response = await _postWithErrorHandler(
        EHConsts.EMyTags,
        options: Options(contentType: Headers.formUrlEncodedContentType),
        queryParameters: {'tagset': tagSetNo},
        data: {
          'usertag_action': 'mass',
          'tagname_new': '',
          'tagcolor_new': '',
          'usertag_target': 0,
          'tagweight_new': 10,
          'modify_usertags[]': watchedTagId,
        },
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 302) {
        rethrow;
      }
      response = e.response!;
    }

    return _parseResponse(response, parser);
  }

  Future<T> requestUpdateTagSet<T>({
    required int tagSetNo,
    required bool enable,
    required String? color,
    HtmlParser<T>? parser,
  }) async {
    Response response;
    try {
      response = await _postWithErrorHandler(
        EHConsts.EMyTags,
        options: Options(contentType: Headers.formUrlEncodedContentType),
        queryParameters: {'tagset': tagSetNo},
        data: {
          'tagset_action': 'update',
          'tagset_name': '',
          if (enable) 'tagset_enable': 'on',
          'tagset_color': color ?? '',
        },
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 302) {
        rethrow;
      }
      response = e.response!;
    }

    return _parseResponse(response, parser);
  }

  Future<T> requestUpdateWatchedTag<T>({
    required int apiuid,
    required String apikey,
    required int tagId,
    required String? tagColor,
    required int tagWeight,
    required bool watch,
    required bool hidden,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EHApi,
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'method': "setusertag",
        'apiuid': apiuid,
        'apikey': apikey,
        'tagcolor': tagColor ?? "",
        'taghide': hidden ? 1 : 0,
        'tagwatch': watch ? 1 : 0,
        'tagid': tagId,
        'tagweight': tagWeight.toString(),
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> download<T>({
    required String url,
    required String path,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
    bool appendMode = false,
    bool preserveHeaderCase = true,
    int? receiveTimeout,
    String? range,
    bool deleteOnError = true,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _dio.download(
      url,
      path,
      onReceiveProgress: onReceiveProgress,
      shouldAppendFile: appendMode,
      cancelToken: cancelToken,
      deleteOnError: deleteOnError,
      options: Options(
        preserveHeaderCase: preserveHeaderCase,
        headers: range == null ? null : {'Range': range},
        receiveTimeout: Duration(milliseconds: receiveTimeout ?? 0),
      ),
    );

    if (parser == null) {
      return response as T;
    }
    return parser(response.headers, response.data);
  }

  Future<T> voteTag<T>(int gid, String token, int apiuid, String apikey, String tag, bool isVotingUp, {HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      data: {
        'apikey': apikey,
        'apiuid': apiuid,
        'gid': gid,
        'method': "taggallery",
        'token': token,
        'vote': isVotingUp ? 1 : -1,
        'tags': tag,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> voteComment<T>(int gid, String token, int apiuid, String apikey, int commentId, bool isVotingUp, {HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      data: {
        'apikey': apikey,
        'apiuid': apiuid,
        'gid': gid,
        'method': "votecomment",
        'token': token,
        'comment_vote': isVotingUp ? 1 : -1,
        'comment_id': commentId,
      },
    );
    return _parseResponse(response, parser);
  }

  DateTime? tagSuggestionRetryAfter(SearchResumeSite site) {
    final until = _tagSuggestionCooldowns[site];
    return until != null && until.isAfter(DateTime.now()) ? until : null;
  }

  Future<T> requestTagSuggestion<T>(
    String keyword,
    HtmlParser<T> parser, {
    SearchResumeSite? searchSite,
    bool allowRedirects = true,
  }) async {
    final until = searchSite == null ? null : tagSuggestionRetryAfter(searchSite);
    if (until != null) {
      throw TagSuggestionRateLimit(until);
    }
    DateTime? announcedRetry;
    final options = searchSite == null
        ? null
        : Options(
            responseType: ResponseType.plain,
            followRedirects: allowRedirects,
            extra: {
              if (!allowRedirects) EHCookieManager.preserveCookieJarExtraKey: true,
              RanklistHttpAdapter.tagSuggestionHeadersExtraKey: (int _, List<String>? values) {
                announcedRetry = _rememberTagSuggestionRetryAfter(searchSite, values);
                return null;
              },
            },
          );
    Response response = await _postWithErrorHandler(
      switch (searchSite) {
        SearchResumeSite.eh => EHConsts.EHApi,
        SearchResumeSite.ex => EHConsts.EXApi,
        null => EHConsts.EApi,
      },
      cancelToken: options == null ? null : CancelToken(),
      options: options,
      observeResponse: searchSite == null
          ? null
          : (response) {
              if (!response.extra.containsKey(RanklistHttpAdapter.headerObservationKey)) {
                announcedRetry = _rememberTagSuggestionRetryAfter(searchSite, response.headers[HttpHeaders.retryAfterHeader]);
              }
              if (response.statusCode == HttpStatus.tooManyRequests || announcedRetry != null) {
                throw TagSuggestionRateLimit(tagSuggestionRetryAfter(searchSite));
              }
            },
      data: {
        'method': "tagsuggest",
        'text': keyword,
      },
    );
    return _parseResponse(response, parser);
  }

  DateTime? _rememberTagSuggestionRetryAfter(SearchResumeSite site, List<String>? values) {
    final now = DateTime.now().toUtc();
    final retry = retryAfterDeadline(values, now);
    if (retry != null && retry.isAfter(_tagSuggestionCooldowns[site] ?? now)) {
      _tagSuggestionCooldowns[site] = retry;
    }
    return retry;
  }

  Future<T> requestSendComment<T>({
    required String galleryUrl,
    required String content,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      galleryUrl,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {
        'commenttext_new': content,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestUpdateComment<T>({
    required String galleryUrl,
    required String content,
    required int commentId,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      galleryUrl,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {
        'edit_comment': commentId,
        'commenttext_edit': content,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestLookup<T>({
    required String imagePath,
    required String imageName,
    required HtmlParser<T> parser,
  }) async {
    try {
      await _postWithErrorHandler(
        EHConsts.ELookup,
        data: {
          'sfile': MultipartFile.fromFileSync(
            imagePath,
            filename: imageName,
            contentType: MediaType.parse('application/octet-stream'),
          ),
          'f_sfile': "File Search",
          'fs_similar': 'on',
          'fs_exp': 'on',
        },
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 302) {
        rethrow;
      }

      return _parseResponse(e.response!, parser);
    }

    throw EHSiteException(message: 'Look up response error', type: EHSiteExceptionType.internalError);
  }

  Future<T> requestUnlockArchive<T>({
    required String url,
    required bool isOriginal,
    CancelToken? cancelToken,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      url,
      data: {
        'dltype': isOriginal ? 'org' : 'res',
        'dlcheck': isOriginal ? 'Download Original Archive' : 'Download Resample Archive',
      },
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
      ),
      cancelToken: cancelToken,
    );

    return _parseResponse(response, parser);
  }

  Future<T> requestCancelArchive<T>({required String url, CancelToken? cancelToken, HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      url,
      cancelToken: cancelToken,
      data: {'invalidate_sessions': 1},
    );

    return _parseResponse(response, parser);
  }

  Future<T> requestHHDownload<T>({
    required String url,
    required String resolution,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      url,
      data: {'hathdl_xres': resolution},
    );

    return _parseResponse(response, parser);
  }

  Future<T> requestExchangePage<T>({HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(EHConsts.EExchange);

    return _parseResponse(response, parser);
  }

  Future<T> requestHathPage<T>({HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(EHConsts.EHathPerks);

    return _parseResponse(response, parser);
  }

  Future<T> requestResetImageLimit<T>({HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EHome,
      data: {
        'reset_imagelimit': 'Reset Limit',
      },
    );

    return _parseResponse(response, parser);
  }

  Future<T> get<T>({
    required String url,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Options? options,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _getWithErrorHandler(
      url,
      cancelToken: cancelToken,
      queryParameters: queryParameters,
      options: options,
    );

    return _parseResponse(response, parser);
  }

  Future<T> post<T>({
    required String url,
    data,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Options? options,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      url,
      data: data,
      cancelToken: cancelToken,
      queryParameters: queryParameters,
      options: options,
    );

    return _parseResponse(response, parser);
  }

  Future<Response> head<T>({required String url, CancelToken? cancelToken, Options? options}) {
    return _dio.head(
      url,
      cancelToken: cancelToken,
      options: options,
    );
  }

  Future<T> _parseResponse<T>(Response response, HtmlParser<T>? parser) async {
    if (parser == null) {
      return response as T;
    }
    return isolateService.run((list) => parser(list[0], list[1]), [response.headers, response.data]);
  }

  Future<Response> _getWithErrorHandler<T>(
    String url, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) async {
    Response response;

    try {
      response = await _dio.get(
        url,
        queryParameters: queryParameters,
        options: options,
        cancelToken: cancelToken,
        onReceiveProgress: onReceiveProgress,
      );
    } on DioException catch (e) {
      throw _convertExceptionIfGalleryDeleted(e);
    }

    try {
      _emitEHExceptionIfFailed(response);
    } on EHSiteException catch (_) {
      removeCacheByUrl(response.requestOptions.uri.toString());
      rethrow;
    }

    return response;
  }

  Future<Response> _postWithErrorHandler<T>(
    String url, {
    data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
    ProgressCallback? onReceiveProgress,
    void Function(Response)? observeResponse,
  }) async {
    Response response;
    try {
      response = await _dio.post(
        url,
        data: data,
        queryParameters: queryParameters,
        options: options,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        onReceiveProgress: onReceiveProgress,
      );
    } on DioException catch (e) {
      if (e.response case final failed?) {
        observeResponse?.call(failed);
      }
      throw _convertExceptionIfGalleryDeleted(e);
    }

    observeResponse?.call(response);
    _emitEHExceptionIfFailed(response);

    return response;
  }

  Exception _convertExceptionIfGalleryDeleted(DioException e) {
    if (e.response?.statusCode == 404 && networkSetting.allHostAndIPs.contains(e.requestOptions.uri.host)) {
      String? errMessage = EHSpiderParser.a404Page2GalleryDeletedHint(e.response!.headers, e.response!.data);
      if (!isEmptyOrNull(errMessage)) {
        return EHSiteException(
          type: EHSiteExceptionType.galleryDeleted,
          message: errMessage!,
          shouldPauseAllDownloadTasks: false,
        );
      }
    }
    if (e.response?.statusCode == 403 && networkSetting.allHostAndIPs.contains(e.requestOptions.uri.host)) {
      return EHSiteException(
        type: EHSiteExceptionType.cloudflare,
        message: 'cloudflare403'.tr,
        shouldPauseAllDownloadTasks: false,
      );
    }

    return e;
  }

  void _emitEHExceptionIfFailed(Response response, {bool checkFatalError = true}) {
    if (!networkSetting.allHostAndIPs.contains(response.requestOptions.uri.host)) {
      return;
    }

    if (response.data is String) {
      String data = response.data.toString();

      if (data.isEmpty) {
        throw EHSiteException(type: EHSiteExceptionType.blankBody, message: 'sadPanda'.tr, referLink: 'sadPandaReferLink'.tr);
      }

      if (data.startsWith('Your IP address')) {
        throw EHSiteException(type: EHSiteExceptionType.banned, message: response.data);
      }
      if (data.startsWith('This IP address')) {
        throw EHSiteException(type: EHSiteExceptionType.banned, message: response.data);
      }

      if (data.startsWith('You have exceeded your image')) {
        throw EHSiteException(type: EHSiteExceptionType.exceedLimit, message: 'exceedImageLimits'.tr);
      }

      if (checkFatalError && data.contains('Page load has been aborted due to a fatal error')) {
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
      }
    }
  }
}

final _galleryMetadataLimit = RegExp(r'\b(rate limit|too many requests|exceeded your image)\b', caseSensitive: false);

String? _galleryMetadataLimitWarning(Object? data) {
  if (data is! String) {
    return null;
  }
  final body = data.trimLeft();
  if (body.startsWith('{') || body.startsWith('[')) {
    // Gallery titles and tags are server data. Only a top-level API error can
    // represent a rate limit for the request.
    if (!body.contains('"error"')) {
      return null;
    }
    try {
      final decoded = jsonDecode(body);
      final message = decoded is Map ? decoded['error'] : null;
      return message is String ? _galleryMetadataLimitWarningText(message) : null;
    } on FormatException {
      return null;
    }
  }
  return _galleryMetadataLimitWarningText(body);
}

String? _galleryMetadataLimitWarningText(String text) =>
    siteRateLimitWarning(text) ??
    (_galleryMetadataLimit.hasMatch(text) || text.startsWith('Your IP address') || text.startsWith('This IP address') ? text : null);

String? _favoriteSiteRateWarning(Object? data) {
  if (data is! String) {
    return null;
  }
  final text = data.trimLeft();
  if (text.startsWith('Your IP address') || text.startsWith('This IP address') || text.startsWith('You have exceeded your image')) {
    return text;
  }
  return siteRateLimitWarning(text, extraExcludedElements: 'textarea, select, .nosel');
}

String? _searchResumeRateWarning(Object? data) {
  if (data is! String) {
    return null;
  }
  final text = data.trimLeft();
  return siteRateLimitWarning(text, extraExcludedElements: '.itg.gld, textarea, select') ??
      (text.startsWith('Your IP address') || text.startsWith('This IP address') ? text : null);
}
