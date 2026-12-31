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
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/database/dao/image_page_scope.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/ranklist_type.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_image_page_url.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/network/eh_ip_provider.dart';
import 'package:jhentai/src/network/eh_timeout_translator.dart';
import 'package:jhentai/src/service/favorite_write_service.dart';
import 'package:jhentai/src/service/gallery_favorite_totals.dart';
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
import 'package:uuid/uuid.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewCookieManager;
import '../service/jh_service.dart';
import '../service/local_config_service.dart';
import '../setting/network_setting.dart';
import 'eh_cache_manager.dart';
import 'eh_cookie_manager.dart';
import 'favorite_popup.dart';
import 'online_reader_limits.dart';
import 'ranklist_cooldown_store.dart';
import 'ranklist_http_adapter.dart';
import 'ranklist_request_gate.dart';

part 'image_page_session.dart';
part 'account_login.dart';

// Only the original application client can observe a cold start. A
// replacement cannot become that client by reusing the same settings.
final _application = EHRequest._application();
EHRequest _client = _application;
EHRequest get ehRequest => _client;
set ehRequest(EHRequest value) {
  if (identical(_client, _application) && !identical(value, _client)) {
    _application._startup = false;
    _application._pages?.retire();
  }
  _client = value;
}

class TagSuggestionRateLimit implements Exception {
  const TagSuggestionRateLimit(this.retryAfter);

  final DateTime? retryAfter;
}

class EHRequest with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  EHRequest();
  EHRequest._application() : _startup = Platform.isMacOS;

  bool _startup = false;
  _ImagePageSession? _pages;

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
  // A paused reader may use the normal cache path only on a client that
  // enforces the send guard at the transport boundary.
  bool supportsReaderCacheOnly({String? detailUrl}) {
    if (detailUrl != null && Uri.tryParse(detailUrl)?.host == 'exhentai.org' && !EHCacheManager.requiresDetailSession(detailUrl)) {
      return false;
    }
    return _accountCookies != null && _dio.httpClientAdapter is RanklistHttpAdapter;
  }

  final _readerLimits = <String, OnlineReaderLimits>{};
  OnlineReaderLimits readerLimits(String? galleryUrl) {
    final host = Uri.tryParse(galleryUrl ?? '')?.host ?? '';
    return _readerLimits.putIfAbsent(host, () => OnlineReaderLimits(sites: _readerLimits));
  }

  final _tagSuggestionCooldowns = <SearchResumeSite, DateTime>{};
  late final _favoriteCooldownRestore = _favoriteGate.restoreCooldown();
  late final favoriteTotals = GalleryFavoriteTotals();
  late final favoriteWrites = FavoriteWriteService(this);
  final favoriteSessionRevision = 0.obs;

  // A reader may outlive this client. Retain only a stamp, never the
  // client, its cookies or the pass hash. A repeated login is a new session.
  Object _imagePageOwner = Object();
  Object get imagePageSession => (
        _imagePageOwner,
        userSetting.loginSession,
        ranklistAccountRevision.value,
        favoriteSessionRevision.value,
        userSetting.ipbMemberId.value,
        ehSetting.site.value,
        ehSetting.siteRevision,
      );

  // A menu or an in-flight setting belongs to the committed selection.
  // A failed attempt to switch sites must not retire that selection.
  Object get siteSession => (this, userSetting, userSetting.loginSession, userSetting.ipbMemberId.value,
      ehSetting, ehSetting.siteRevision, _accountCookies?.accessRevision);

  // A local profile choice changes the input of uconfig.php without
  // invalidating the menu that submitted it or the next queued choice.
  int _profileRevision = 0;
  Object get settingsReadSession => (siteSession, _profileRevision);

  bool get accountInvalid => _pages != null && userSetting.hasLoggedIn() && !matchesCurrentAccount;

  SessionGuard captureSession() {
    final owner = imagePageSession;
    final selection = ehSetting.selection;
    return () => identical(ehRequest, this) && imagePageSession == owner && ehSetting.selection == selection;
  }

  // Image pages can contain a private original URL even on EH. Separate
  // anonymous clients too, without putting login data into the disk key.
  ({Object owner, String salt})? _imagePageCache;
  String _imagePageSalt(Object owner) {
    if (_imagePageCache?.owner != owner) {
      _imagePageCache = (owner: owner, salt: const Uuid().v4());
    }
    return _imagePageCache!.salt;
  }

  // Only the salted key reaches SQLite. A new client, login or change in EX
  // access cannot reuse older URL-only rows, even for the same member ID.
  String? _exDetailSession;
  String? get _verifiedDetailSession => userSetting.hasLoggedIn() && matchesCurrentAccount ? (_exDetailSession ??= const Uuid().v4()) : null;

  // Only a verified EX response can vouch for a thumbnail. Keep the proof
  // on the actual image object, never on a GID, URL, or serialized history.
  final _exCovers = Expando<({String session, String address, String url})>();

  bool ownsExCover(GalleryUrl gallery, GalleryImage cover) {
    final source = _exCovers[cover];
    return source != null && source.address == gallery.url && source.url == cover.url && source.session == _verifiedDetailSession;
  }

  String? _coverSession(String url) => url == EHConsts.EXIndex || url.startsWith('${EHConsts.EXIndex}/') ? _verifiedDetailSession : null;

  void _identifyCovers(Object? result, Response response, String? session, {String? detailAddress}) {
    if (session == null || session != _verifiedDetailSession || response.redirects.isNotEmpty) {
      return;
    }
    // A cache hit is only attributable if its key included this session.
    if (response.statusCode != HttpStatus.ok && response.requestOptions.extra[EHCacheManager.detailSessionKey] != session) {
      return;
    }
    if (result is GalleryPageInfo) {
      for (final gallery in result.galleries) {
        if (!gallery.galleryUrl.isEH) {
          _exCovers[gallery.cover] = (session: session, address: gallery.galleryUrl.url, url: gallery.cover.url);
        }
      }
    } else if (result case (galleryDetails: final GalleryDetail detail, apikey: _) when detail.galleryUrl.url == detailAddress) {
      _exCovers[detail.cover] = (session: session, address: detail.galleryUrl.url, url: detail.cover.url);
    }
  }

  static const galleryMetadataRequestLimit = 25;

  DateTime? get activeGalleryMetadataCooldownUntil => _galleryMetadataGate.activeCooldownUntil;

  final ranklistAccountRevision = 0.obs;

  DateTime? get ranklistCooldownUntil => RanklistSetting.isSupported ? _ranklistGate.cooldownUntil : null;

  DateTime? get ranklistSiteDeadline => _ranklistGate.activeSiteDeadline;
  bool get canRecheckRanklist => _ranklistGate.canRecheckNetwork;

  Future<void> finishRanklistCooldownWrites() => _ranklistGate.finishCooldownWrites();

  Future<void> finishFavoriteCooldownWrites() => _favoriteGate.finishCooldownWrites();

  late final Dio _dio;
  EHCookieManager? _accountCookies;
  EHCookieManager get _cookieManager => _accountCookies!;
  Object? _loginAttempt;
  bool _publishingSite = false;
  late final EHCacheManager _cacheManager;
  late final EHIpProvider _ehIpProvider;
  late final String systemProxyAddress;

  List<Cookie> get cookies => List.unmodifiable(_cookieManager.cookies);

  bool get matchesCurrentAccount => _cookieManager.matchesAccount(userSetting.ipbMemberId.value, userSetting.ipbPassHash.value);

  FavoriteSession? get favoriteSession {
    if (!matchesCurrentAccount) {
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
      if (!identical(ehRequest, this)) {
        return;
      }
      _advanceFavoriteSession();
      if (!_publishingSite) {
        _cookieManager.removeCookies(['sp']);
      }
    });
    everAll([userSetting.ipbMemberId, userSetting.ipbPassHash], (_) {
      _exDetailSession = null;
      _advanceFavoriteSession();
    });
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
    _accountCookies = EHCookieManager(
      localConfigService,
      captureSession: captureSession,
      accountInvalid: () => accountInvalid,
      onAccountChanged: () => ranklistAccountRevision.value++,
      onFavoriteSessionChanged: (accountChanged) {
        _exDetailSession = null;
        // An EX access change also matters for an EX book opened from EH.
        _imagePageOwner = Object();
        if (accountChanged || ehSetting.site.value != 'EH') {
          _advanceFavoriteSession();
        }
      },
    );
    if (_startup && identical(ehRequest, this)) {
      _startup = false;
      _pages = await _ImagePageSession.restore(this);
    }
    if (_pages == null) {
      await _cookieManager.initCookies();
    }
    if (Platform.isMacOS && identical(this, ehRequest)) {
      ehSetting.commitSite = _commitSite;
    }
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
    if (_pages != null && cookies.length == 1 && cookies.single.name == 'sp') {
      return _commitProfile(cookies.single);
    }
    // An explicit login can reuse both values. Passive Set-Cookie handling
    // goes directly through the interceptor and does not take this path.
    if (cookies.any((c) => c.name == 'ipb_member_id' || c.name == 'ipb_pass_hash')) {
      _imagePageOwner = Object();
    }
    return _cookieManager.storeEHCookies(cookies);
  }

  Future<bool> removeAllCookies() {
    _imagePageOwner = Object();
    return _cookieManager.removeAllCookies(clearImmediately: UIConfig.isMacOS);
  }

  Future<void> removeCacheByUrl(String url) {
    if (UIConfig.isMacOS) {
      favoriteTotals.invalidate(url);
    }
    if (EHCacheManager.isImagePage(url)) {
      // Like the image request, ignore the manual reload query parameter.
      final address = EHCacheManager.withoutQuery(Uri.parse(url));
      if (_pages != null && _pages!.active && _ImagePageSession.canonical(address)) {
        // Explicit clear includes this address even before its first lookup.
        return DioCacheDao.deleteImagePage(address);
      }
      final cache = _imagePageCache;
      return Future.wait([
        _cacheManager.removeCacheByUrl(address),
        if (cache != null && cache.owner == imagePageSession) _cacheManager.removeCacheByUrl(address, detailSession: cache.salt),
      ]);
    }
    return _cacheManager.removeCacheByUrl(url, detailSession: EHCacheManager.requiresDetailSession(url) ? _exDetailSession : null);
  }

  Future<void> removeCacheByGalleryUrlAndPage(String galleryUrl, int pageIndex) {
    Uri uri = Uri.parse(galleryUrl);
    uri = uri.replace(queryParameters: {'p': pageIndex.toString()});

    List<Future> futures = [];
    // The hc parameter follows p. Include its separator so p=1 cannot
    // clear p=10 or retire a pending read of that different page.
    futures.add(removeCacheByUrlPrefix('$uri&'));

    NetworkSetting.host2IPs[uri.host]?.forEach((ip) {
      futures.add(removeCacheByUrlPrefix('${uri.replace(host: ip)}&'));
    });

    return Future.wait(futures);
  }

  Future<void> removeCacheByUrlPrefix(String url) {
    if (UIConfig.isMacOS) {
      favoriteTotals.invalidate(url);
    }
    return _cacheManager.removeCacheByUrlPrefix(url);
  }

  Future<void> removeAllCache() {
    if (UIConfig.isMacOS) {
      favoriteTotals.clear();
    }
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
    _imagePageOwner = Object();
    return _postLogin(userName, passWord, parser, {EHCookieManager.loginKey: true});
  }

  Future<T> _postLogin<T>(String userName, String passWord, HtmlParser<T> parser, Map<String, dynamic> extra) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EForums,
      options: Options(contentType: Headers.formUrlEncodedContentType, extra: extra),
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
    if (_pages != null) {
      await _commitLogout();
    } else {
      await removeAllCookies();
      await userSetting.clearBeanConfig();
    }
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
    return _forum(ipbMemberId, parser);
  }

  Future<T> _forum<T>(int ipbMemberId, HtmlParser<T> parser, {Options? options}) async {
    Response response = await _getWithErrorHandler(
      EHConsts.EForums,
      options: options,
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
    final address = url ?? searchConfig!.toPath();
    final session = _coverSession(address);
    Response response = await _getWithErrorHandler(
      address,
      queryParameters: {
        if (prevGid != null) 'prev': prevGid,
        if (nextGid != null) 'next': nextGid,
        if (seek != null) 'seek': DateFormat('yyyy-MM-dd').format(seek),
        ...?searchConfig?.toQueryParameters(),
      },
    );
    final result = await _parseResponse(response, parser);
    _identifyCovers(result, response, session);
    return result;
  }

  DateTime? searchResumeCooldownUntil(SearchResumeSite site) => _searchResumeGates[site]!.activeCooldownUntil;

  Future<GalleryPageInfo> requestSearchResumePage({
    required SearchResumeSite site,
    required SearchConfig config,
    required GalleryPageRequest page,
    required bool Function() isCurrent,
    required bool allowAfterCooldown,
  }) async {
    final session = _coverSession(site.indexUrl);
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
      final result = await _parseResponse(response, EHSpiderParser.resumeSearchPage2GalleryPageInfo);
      _identifyCovers(result, response, session);
      return result;
    } on SearchCursorExpired {
      if (positioned) {
        rethrow;
      }
      throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
    }
  }

  String detailPageAddress(String url, int page) => RequestOptions(path: url, queryParameters: _detailPageQuery(page)).uri.toString();

  Map<String, int> _detailPageQuery(int page) => {'p': page, 'hc': preferenceSetting.showAllComments.isTrue ? 1 : 0};

  /// Outside apps can only request a GET on the canonical site. Never follow
  /// a redirect, persist the supplied address, or change the account cookies.
  Future<T> requestExternalDetailPage<T>({
    required GalleryUrl gallery,
    required HtmlParser<T> parser,
    int thumbnailsPageIndex = 0,
    CancelToken? cancelToken,
    bool Function()? canSend,
  }) async {
    // favoriteSession validates the actual cookie pair as well as the
    // configured login. Never let an EX GET cross a session change.
    final session = gallery.isEH ? null : favoriteSession;
    final coverSession = _coverSession(gallery.url);
    bool sameSession() => gallery.isEH || (session != null && session == favoriteSession);
    void checkSession() {
      if (!sameSession()) {
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'needLoginToOperate'.tr);
      }
    }

    checkSession();
    final response = await _dio.get<String>(
      gallery.url,
      queryParameters: _detailPageQuery(thumbnailsPageIndex),
      cancelToken: cancelToken ?? CancelToken(),
      options: Options(
        followRedirects: false,
        validateStatus: (status) => status == HttpStatus.ok,
        extra: {
          EHCookieManager.preserveCookieJarExtraKey: true,
          RanklistHttpAdapter.externalDetailGuardExtraKey: () => sameSession() && (canSend?.call() ?? true),
        },
      ),
    );
    // Stamp the response before invoking the asynchronous parser. Only the
    // controller that accepts it can publish it through favoriteTotals.opened.
    final received = DateTime.now();
    final expires = received.add(networkSetting.pageCacheMaxAge.value);
    checkSession();
    _emitEHExceptionIfFailed(response);
    final result = await _parseResponse(response, parser);
    checkSession();
    if (result case (galleryDetails: final GalleryDetail detail, apikey: _) when thumbnailsPageIndex == 0) {
      _identifyCovers(result, response, coverSession, detailAddress: gallery.url);
      favoriteTotals.identify(detail, gallery.url, (fetchedAt: received, expiresAt: expires));
    }
    return result;
  }

  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    final Options options = useCacheIfAvailable ? CacheOptions.cacheOptions.toOptions() : CacheOptions.noCacheOptions.toOptions();
    final current = captureSession();
    options.extra![EHCacheManager.detailGuardKey] = current;
    final restricted = EHCacheManager.requiresDetailSession(galleryUrl);
    final session = restricted ? _verifiedDetailSession : null;
    void checkSession() {
      if (restricted && (session == null || session != _verifiedDetailSession)) {
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'needLoginToOperate'.tr);
      }
    }

    checkSession();
    if (session != null) {
      options.extra![EHCacheManager.detailSessionKey] = session;
    }
    final coverSession = thumbnailsPageIndex == 0 ? _coverSession(galleryUrl) : null;
    final trackAge = UIConfig.isMacOS && thumbnailsPageIndex == 0;
    if (trackAge) {
      options.extra![CacheResponse.lifetimeKey] = true;
    }
    final validate = cancelToken is OnlineReaderToken ? cancelToken.cacheGroup : null;
    final fetch = validate == null ? null : _cacheManager.imagePageFetch();
    if (fetch != null) {
      options.extra![EHCacheManager.imagePageFetchKey] = fetch;
    }
    late final Response response;
    late final T result;
    try {
      try {
        response = await _getWithErrorHandler(
          galleryUrl,
          queryParameters: _detailPageQuery(thumbnailsPageIndex),
          cancelToken: cancelToken,
          options: options,
        );
      } on DioException {
        if (cancelToken?.isCancelled != true && !current()) {
          throw _sessionChanged();
        }
        rethrow;
      }
      checkSession();
      final parsing = response.extra[EHCacheManager.detailGuardKey] as SessionGuard? ?? current;
      if (!parsing()) {
        throw _sessionChanged();
      }
      var valid = false;
      try {
        result = await _parseResponse(response, parser);
        valid = validate != null && result is DetailPageInfo && validate(result);
      } finally {
        if (fetch != null) {
          await _cacheManager.finishImagePage(response, parsed: valid);
        }
      }
      if (!parsing() || fetch?.current == false) {
        throw _sessionChanged();
      }
      checkSession();
    } finally {
      fetch?.close();
    }
    _identifyCovers(result, response, coverSession, detailAddress: galleryUrl);
    if (result case (galleryDetails: final GalleryDetail detail, apikey: _) when trackAge) {
      if (response.extra[CacheResponse.lifetimeKey] case final PageLifetime lifetime) {
        favoriteTotals.identify(detail, galleryUrl, lifetime);
      }
    }
    return result;
  }

  /// Reads page zero of a previously cached detail page without reaching the site.
  Future<T?> readCachedDetailPage<T>({required String galleryUrl, required HtmlParser<T> parser}) async {
    final restricted = EHCacheManager.requiresDetailSession(galleryUrl);
    final session = restricted ? _verifiedDetailSession : null;
    if (restricted && session == null) {
      return null;
    }
    final first = preferenceSetting.showAllComments.isTrue ? 1 : 0;
    for (final showComments in [first, 1 - first]) {
      try {
        final response = await EHCacheManager.readCachedGet(galleryUrl, {'p': 0, 'hc': showComments}, detailSession: session);
        if (response != null && (!restricted || session == _verifiedDetailSession)) {
          final result = await _parseResponse(response, parser);
          return restricted && session != _verifiedDetailSession ? null : result;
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
    bool recheckNetwork = false,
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
    late T verified;
    Future<void> validate(Response<String> response) async {
      _emitEHExceptionIfFailed(response);
      verified = await _parseResponse(response, parser);
      final page = verified;
      if (page is! RanklistPageInfo || page.pageCount <= 0 || page.galleries.isEmpty) {
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
      }
    }

    final Response<String> response;
    try {
      response = await _ranklistGate.request<String>(
        cancelToken: token,
        allowAfterCooldown: allowAfterCooldown,
        validateNetworkRecheck: recheckNetwork ? validate : null,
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
    if (recheckNetwork) {
      return verified;
    }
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

  // A live download must be able to retry a session change. Only a real
  // cancellation should silently end the attempt.
  EHSiteException _sessionChanged() =>
      EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'favoriteSourceChanged'.tr, shouldPauseAllDownloadTasks: false);

  Future<T> requestImagePage<T>(
    String href, {
    String? reloadKey,
    CancelToken? cancelToken,
    bool useCacheIfAvailable = true,
    required HtmlParser<T> parser,
  }) async {
    final owner = imagePageSession;
    bool current() => identical(ehRequest, this) && imagePageSession == owner;
    void checkSession() {
      if (cancelToken?.cancelError case final cancelled?) {
        throw cancelled;
      }
      if (!current()) {
        throw _sessionChanged();
      }
    }

    checkSession();
    if (accountInvalid) {
      throw _sessionChanged();
    }
    final pages = _pages;
    final trusted = parser == EHSpiderParser.imagePage2GalleryImage || parser == EHSpiderParser.imagePage2LinkTarget;
    final tracked = pages != null && trusted && _ImagePageSession.canonical(href) && ehSetting.site.value == 'EH';
    final read = ImagePageRead(tracked ? href : EHCacheManager.withoutQuery(Uri.parse(href)));
    ImagePageFetch? fetch;
    try {
      if (tracked) {
        final lease = await pages.acquire(owner);
        checkSession();
        if (lease != null) {
          return await pages.load<T>(lease, href, parser, owner, cancelToken, reloadKey, useCacheIfAvailable, read);
        }
      }
      // Even a temporary page must not refill an address cleared during
      // the claim or the network fetch.
      final Options options = useCacheIfAvailable ? CacheOptions.cacheOptionsIgnoreParams.toOptions() : CacheOptions.noCacheOptionsIgnoreParams.toOptions();
      fetch = _cacheManager.imagePageFetch();
      options.extra!.addAll({
        EHCacheManager.detailSessionKey: _imagePageSalt(owner),
        EHCacheManager.imagePageGuardKey: current,
        EHCacheManager.imagePageReadKey: read,
        EHCacheManager.imagePageFetchKey: fetch,
        EHCookieManager.sessionGuardKey: current,
        RanklistHttpAdapter.externalDetailGuardExtraKey: current,
      });
      final response = await _getWithErrorHandler(
        href,
        queryParameters: {if (reloadKey != null) 'nl': reloadKey},
        cancelToken: cancelToken ?? CancelToken(),
        options: options,
      );
      checkSession();
      final T result;
      try {
        result = await _parseResponse(response, parser);
      } catch (_) {
        await _cacheManager.finishImagePage(response, parsed: false);
        rethrow;
      }
      checkSession();
      await _cacheManager.finishImagePage(response, parsed: true);
      checkSession();
      if ((read.cleared && response.extra[EHCacheManager.imagePageReadKey] == true) ||
          (cancelToken is OnlineReaderToken && !fetch.current)) {
        throw _sessionChanged();
      }
      return result;
    } on EHParseException catch (error, stack) {
      checkSession();
      if (fetch == null || pages == null || !_ImagePageSession.canonical(href)) {
        rethrow;
      }
      Error.throwWithStackTrace(ImagePageParseException(error), stack);
    } catch (_) {
      checkSession();
      rethrow;
    } finally {
      fetch?.close();
      read.close();
    }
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

  Future<bool> saveSiteSettings(String value, bool Function() current) async {
    final pages = _pages;
    if (pages == null) {
      if (!current()) {
        return false;
      }
      await localConfigService.write(configKey: ConfigEnum.siteSetting, value: value);
      return current();
    }
    final owner = imagePageSession;
    bool valid() => pages.active && current() && owner == imagePageSession && !accountInvalid;
    // Serialize with identity changes and first claims. Only the site
    // preferences row is written, never the jar or a new cache ticket.
    return pages.configs.withConfigEdit(ConfigEnum.ehCookie, () async {
      if (!valid()) {
        return false;
      }
      pages._select(owner);
      final scope = pages._scope;
      final lease = await pages._pending;
      bool canSave() => valid() && !pages._lost && !scope.displaced && identical(scope, pages._scope);
      return canSave() && await scope.saveSiteSettings(value, lease, pages._sameLogin, canSave);
    });
  }

  Future<T> requestSettingPage<T>(HtmlParser<T> parser) async {
    final session = settingsReadSession;
    bool current() => identical(ehRequest, this) && session == settingsReadSession && !accountInvalid;
    if (Platform.isMacOS && !current()) {
      throw _sessionChanged();
    }
    final response = await _getWithErrorHandler(EHConsts.EUconfig, options: Platform.isMacOS ? Options(extra: {
      EHCookieManager.sessionGuardKey: current,
      RanklistHttpAdapter.externalDetailGuardExtraKey: current,
    }) : null);
    if (Platform.isMacOS && !current()) {
      throw _sessionChanged();
    }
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

  // This revision follows login, logout, site and cookie changes, even
  // when the same account signs back in. No credentials enter the snapshot.
  Object get archiveSession => (this, favoriteSessionRevision.value, userSetting.ipbMemberId.value, ehSetting.siteRevision);

  String? get archiveAccount => userSetting.hasLoggedIn() && matchesCurrentAccount ? '${ehSetting.site.value}/${userSetting.ipbMemberId.value}' : null;

  Options archiveOptions({String? contentType, bool requireAccount = false}) {
    final expected = archiveSession;
    return Options(contentType: contentType, extra: {
      EHCookieManager.sessionGuardKey: () => archiveSession == expected && (!requireAccount || archiveAccount != null),
    });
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
      options: archiveOptions(contentType: Headers.formUrlEncodedContentType, requireAccount: true),
      cancelToken: cancelToken,
    );

    return _parseResponse(response, parser);
  }

  Future<T> requestCancelArchive<T>({required String url, CancelToken? cancelToken, HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      url,
      cancelToken: cancelToken,
      data: {'invalidate_sessions': 1},
      options: archiveOptions(requireAccount: true),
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

    final delivery = (response.extra[EHCacheManager.detailGuardKey] ?? response.requestOptions.extra[EHCacheManager.detailGuardKey]) as SessionGuard?;
    if (delivery != null && !delivery()) {
      throw _sessionChanged();
    }
    try {
      _emitEHExceptionIfFailed(response);
    } on EHSiteException catch (_) {
      final extra = response.requestOptions.extra;
      if (extra.containsKey(EHCacheManager.imagePageFetchKey)) {
        await _cacheManager.finishImagePage(response, parsed: false);
        rethrow;
      }
      if (extra.containsKey(_ImagePageSession.guarded) || (extra[EHCacheManager.imagePageReadKey] as ImagePageRead?)?.cleared == true) {
        // This reply hasn't been published. An older success still belongs
        // to its own snapshot and must not be removed by this failed fetch.
        rethrow;
      }
      if (extra.containsKey(EHCacheManager.imagePageGuardKey)) {
        // Use the key admitted for this response, even after domain fronting
        // or a session switch. Never evict the replacement session's row.
        try {
          await _cacheManager.removeCacheByUrl(extra[EHCacheManager.realUriExtraKey] as String, detailSession: extra[EHCacheManager.detailSessionKey] as String);
        } catch (error) {
          log.warning('Image page cache cleanup failed: ${error.runtimeType}');
        }
      } else {
        removeCacheByUrl(response.requestOptions.uri.toString());
      }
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
