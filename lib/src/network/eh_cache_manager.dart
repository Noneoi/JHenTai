import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/service/log.dart';

import '../config/ui_config.dart';
import '../database/database.dart';
import 'online_reader_limits.dart';

/// Temporary image pages and reader thumbnail groups are published after parsing.
/// Keep only the latest miss per salted key. A hit never replaces a writer.
class ImagePageFetch {
  ImagePageFetch._(this._writers);

  final Map<String, ImagePageFetch> _writers;
  String? _key;
  DioCacheSnapshot? _hit;

  void _start(String key) {
    _key = key;
    _writers[key] = this;
  }

  bool get current => _key == null || identical(_writers[_key], this);

  void close() {
    if (_key != null && current) {
      _writers.remove(_key);
    }
  }
}

class EHCacheManager extends Interceptor {
  final CacheOptions _options;
  final SqliteCacheStore _store;

  static const allowedStatusCodes = [
    // OK
    200,
    // Non-Authoritative Information
    203,
    // Moved Permanently
    301,
    // No-Content
    304,
    // Found
    302,
    // Temporary Redirect
    307
  ];

  static const String realUriExtraKey = 'realUri';
  static const imagePageFetchKey = '@jh.imagePageFetch@';
  final _imageWriters = <String, ImagePageFetch>{};
  ImagePageFetch imagePageFetch() => ImagePageFetch._(_imageWriters);

  static const detailSessionKey = '@jh.detailSession@';
  static const imagePageGuardKey = '@jh.imagePageGuard@';
  static const imagePageReadKey = '@jh.imagePageRead@';
  static const detailGuardKey = '@jh.detailGuard@';
  static bool acceptsDetail(RequestOptions options) {
    if (options.cancelToken case final OnlineReaderToken reader) {
      if (reader.cleared || !reader.current() || (options.extra[imagePageFetchKey] as ImagePageFetch?)?.current == false) {
        return false;
      }
    }
    return (options.extra[detailGuardKey] as bool Function()?)?.call() ?? true;
  }

  // Only image pages supply this guard. The session salt also isolates an
  // already admitted SQLite operation if the account changes during the await.
  static bool _current(RequestOptions options) => (options.extra[imagePageGuardKey] as bool Function()?)?.call() ?? true;

  static bool isImagePage(String url) {
    final path = Uri.tryParse(url)?.path;
    return path != null && (path.startsWith('/s/') || path.startsWith('/mpv/'));
  }

  static bool requiresDetailSession(String url) {
    if (!UIConfig.isMacOS) {
      return false;
    }
    final uri = Uri.tryParse(url);
    return uri != null && uri.host == 'exhentai.org' && uri.path.startsWith('/g/');
  }

  EHCacheManager({required CacheOptions options})
      : assert(options.store != null),
        _options = options,
        _store = options.store!;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) async {
    final token = options.cancelToken;
    final read = options.extra[imagePageReadKey] as ImagePageRead?;
    final fetch = options.extra[imagePageFetchKey] as ImagePageFetch?;
    Response? hit;
    try {
      final cacheOptions = _getCacheOptions(options);
      options.extra[realUriExtraKey] = _computeCachedUrl(options, cacheOptions);
      if (token?.isCancelled != true && read?.cleared != true && !_shouldSkipRequest(options, cacheOptions)) {
        final store = _getCacheStore(cacheOptions);
        final entry = await store.get(CacheOptions.defaultCacheKeyBuilder(options));
        if (token?.isCancelled != true && read?.cleared != true && _current(options) && acceptsDetail(options) && entry != null && entry.data.url == options.uri.toString()) {
          if (entry.data.expired()) {
            await store.deleteExpired(entry);
          } else {
            final cached = entry.data.toResponse(options);
            if (token is OnlineReaderToken && OnlineReaderLimits.warning(cached.data) != null) {
              // A stale warning is neither a page nor a new site restriction.
              await store.deleteExpired(entry);
            } else {
              hit = cached;
              log.trace('Page cache hit');
              if (fetch != null) {
                fetch._hit = entry;
              } else {
                await store.renew(entry, DateTime.now().add(cacheOptions.expire));
              }
            }
          }
        }
      }
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) {
        return handler.reject(e, true);
      }
      log.warning('cache lookup failed: ${e.runtimeType}');
    }
    if (token?.cancelError case final error?) {
      return handler.reject(error, true);
    }
    if (!_current(options) || !acceptsDetail(options)) {
      return handler.reject(DioException.requestCancelled(requestOptions: options, reason: 'Page session changed'), true);
    }
    if (hit != null && read?.cleared != true) {
      if (read != null) {
        hit.extra[imagePageReadKey] = true;
      }
      return handler.resolve(hit, true);
    }
    if (token is OnlineReaderToken && !token.canSend) {
      token.cacheMiss = ReaderCacheMiss.absent;
      return handler.reject(DioException.requestCancelled(requestOptions: options, reason: 'Reader request paused'), true);
    }
    if (fetch != null && read?.cleared != true) {
      fetch._start(CacheOptions.defaultCacheKeyBuilder(options));
    }
    handler.next(options);
  }

  Future<void> finishImagePage(Response response, {required bool parsed}) async {
    final options = response.requestOptions;
    final fetch = options.extra[imagePageFetchKey] as ImagePageFetch;
    if (!fetch.current || !_current(options) || !acceptsDetail(options) || options.cancelToken?.isCancelled == true ||
        (options.extra[imagePageReadKey] as ImagePageRead?)?.cleared == true) {
      return;
    }
    try {
      final cacheOptions = _getCacheOptions(options);
      if (fetch._hit case final hit?) {
        if (parsed) {
          await _store.renew(hit, DateTime.now().add(cacheOptions.expire));
        } else {
          final removed = await _store.deleteExpired(hit);
          if (options.cancelToken case final OnlineReaderToken reader) {
            reader.cacheMiss = removed == 0 ? ReaderCacheMiss.snapshotChanged : ReaderCacheMiss.absent;
          }
        }
      } else if (parsed && response.redirects.isEmpty && !_shouldSkipResponse(response, cacheOptions)) {
        await _saveResponse(response, cacheOptions);
      }
    } catch (error) {
      log.warning('Image page cache update failed: ${error.runtimeType}');
    }
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) async {
    final token = response.requestOptions.cancelToken;
    try {
      final cacheOptions = _getCacheOptions(response.requestOptions);
      // A live reply can itself change access. Keep its cookie but do not
      // publish the previous session's page under the resulting account.
      if (!response.requestOptions.extra.containsKey(imagePageFetchKey) && token?.isCancelled != true &&
          _current(response.requestOptions) && !_shouldSkipResponse(response, cacheOptions) && acceptsDetail(response.requestOptions)) {
        await _saveResponse(response, cacheOptions);
      }
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) {
        return handler.reject(e, true);
      }
      log.warning('cache save failed: ${e.runtimeType}');
    }
    if (token?.cancelError case final error?) {
      return handler.reject(error, true);
    }
    if (!_current(response.requestOptions)) {
      return handler.reject(DioException.requestCancelled(requestOptions: response.requestOptions, reason: 'Image page session changed'), true);
    }
    handler.next(response);
  }

  Future<void> removeCacheByUrl(String url, {String? detailSession}) {
    final cacheKey = CacheOptions.defaultCacheKeyBuilder(RequestOptions(extra: {realUriExtraKey: url, detailSessionKey: detailSession}));
    return _store.delete(cacheKey, url: url);
  }

  static Future<Response?> readCachedGet(String url, Map<String, dynamic> queryParameters, {String? detailSession}) async {
    if (detailSession == null && (requiresDetailSession(url) || isImagePage(url))) {
      return null;
    }
    final options = RequestOptions(path: url, queryParameters: queryParameters, responseType: ResponseType.json);
    final uri = options.uri.toString();
    options.extra[realUriExtraKey] = uri;
    options.extra[detailSessionKey] = detailSession;
    try {
      final row = await DioCacheDao.selectByCacheKey(CacheOptions.defaultCacheKeyBuilder(options));
      if (row == null || row.url != uri || row.expired()) {
        return null;
      }
      return row.toResponse(options);
    } catch (e) {
      log.warning('cache read failed: ${e.runtimeType}');
      return null;
    }
  }

  Future<void> removeCacheByUrlPrefix(String url) {
    return _store.deleteWithUrlPrefix(url);
  }

  Future<void> removeAllCache() {
    return _store.cleanAll();
  }

  CacheOptions _getCacheOptions(RequestOptions request) {
    return CacheOptions.fromExtra(request) ?? _options;
  }

  SqliteCacheStore _getCacheStore(CacheOptions options) {
    return options.store ?? _store;
  }

  String _computeCachedUrl(RequestOptions options, CacheOptions cacheOptions) {
    return cacheOptions.ignoreParams ? withoutQuery(options.uri) : options.uri.toString();
  }

  static String withoutQuery(Uri raw) => Uri(
        scheme: raw.scheme,
        userInfo: raw.userInfo,
        host: raw.host,
        port: raw.port,
        path: raw.path,
        query: null,
        fragment: raw.fragment.isEmpty ? null : raw.fragment,
      ).toString();

  bool _shouldSkipRequest(RequestOptions requestOptions, CacheOptions cacheOptions) =>
      requestOptions.method.toUpperCase() == 'POST' || cacheOptions.policy != CachePolicy.cache;

  bool _shouldSkipResponse(Response response, CacheOptions cacheOptions) {
    if (response.extra[CacheResponse.extraKey] != null || (response.requestOptions.extra[imagePageReadKey] as ImagePageRead?)?.cleared == true) {
      return true;
    }

    if (response.requestOptions.method.toUpperCase() == 'POST') {
      return true;
    }

    if (cacheOptions.policy == CachePolicy.disable) {
      return true;
    }

    if (!allowedStatusCodes.contains(response.statusCode)) {
      return true;
    }

    return false;
  }

  Future<void> _saveResponse(Response response, CacheOptions cacheOptions) async {
    final cacheResponse = CacheResponse.fromResponse(response, cacheOptions);

    final store = _getCacheStore(cacheOptions);
    final options = response.requestOptions;
    if (options.extra.containsKey(detailGuardKey) || options.extra.containsKey(imagePageFetchKey)) {
      // A detail can share a URL with a replacement session. If identity
      // changes during the insert, roll back this write instead of deleting
      // the replacement's page by URL. Never hold the transaction over I/O
      // outside this database.
      void checkOwner() {
        if (options.cancelToken?.cancelError case final cancelled?) {
          throw cancelled;
        }
        if (!acceptsDetail(options) || !_current(options) ||
            (options.extra[imagePageFetchKey] as ImagePageFetch?)?.current == false ||
            (options.extra[imagePageReadKey] as ImagePageRead?)?.cleared == true) {
          throw DioException.requestCancelled(requestOptions: options, reason: 'Detail session changed');
        }
      }

      await store.appDb.transaction(() async {
        checkOwner();
        await store.upsertCache(cacheResponse);
        checkOwner();
      });
    } else {
      await store.upsertCache(cacheResponse);
    }

    response.extra[CacheResponse.extraKey] = cacheResponse.cacheKey;
  }
}

enum CachePolicy {
  /// not use and not save cache
  disable,

  /// not use but save cache
  noCache,

  /// use and save cache
  cache,
}

class CacheOptions {
  final CachePolicy policy;

  final Duration expire;

  final SqliteCacheStore? store;

  final bool ignoreParams;

  static const _extraKey = '@cache_options@';

  static get noCacheOptions => CacheOptions(policy: CachePolicy.noCache, expire: networkSetting.pageCacheMaxAge.value);

  static get noCacheOptionsIgnoreParams => CacheOptions(policy: CachePolicy.noCache, expire: networkSetting.pageCacheMaxAge.value, ignoreParams: true);

  static get cacheOptions => CacheOptions(policy: CachePolicy.cache, expire: networkSetting.pageCacheMaxAge.value);

  static get cacheOptionsIgnoreParams => CacheOptions(policy: CachePolicy.cache, expire: networkSetting.pageCacheMaxAge.value, ignoreParams: true);

  const CacheOptions({this.policy = CachePolicy.cache, required this.expire, this.store, this.ignoreParams = false});

  static CacheOptions? fromExtra(RequestOptions request) {
    return request.extra[_extraKey];
  }

  static String defaultCacheKeyBuilder(RequestOptions request) {
    final url = request.extra[EHCacheManager.realUriExtraKey] as String;
    final session = request.extra[EHCacheManager.detailSessionKey];
    return md5.convert(utf8.encode(session == null ? url : '$session\x00$url')).toString();
  }

  Map<String, dynamic> toExtra() {
    return {_extraKey: this};
  }

  Options toOptions() {
    return Options(extra: toExtra());
  }

  CacheOptions copyWith({CachePolicy? policy, Duration? expire, SqliteCacheStore? store}) {
    return CacheOptions(policy: policy ?? this.policy, expire: expire ?? this.expire, store: store ?? this.store);
  }
}

typedef PageLifetime = ({DateTime fetchedAt, DateTime expiresAt});

extension CacheResponse on DioCacheData {
  // Private metadata in the serialized header map, never an HTTP header. A
  // sliding cache hit updates expireDate, but not the original observation.
  static const lifetimeKey = '@jh.pageLifetime@';

  static const extraKey = '@cache_key@';

  // Credentials and challenges belong to the live exchange. Older page
  // records can still contain these fields, so filter in both directions.
  static const _sensitiveHeaders = {
    'set-cookie', 'set-cookie2', 'cookie', 'cookie2',
    'authorization', 'proxy-authorization',
    'www-authenticate', 'proxy-authenticate',
    'authentication-info', 'proxy-authentication-info',
  };

  static DioCacheData fromResponse(Response response, CacheOptions options) {
    final now = DateTime.now();
    final expiresAt = now.add(options.expire);
    final recordTime = response.requestOptions.extra[lifetimeKey] == true;
    if (recordTime) {
      response.extra[lifetimeKey] = (fetchedAt: now, expiresAt: expiresAt);
    }
    final headers = {
      for (final entry in response.headers.map.entries)
        if (!_sensitiveHeaders.contains(entry.key.trim().toLowerCase())) entry.key: entry.value,
      if (recordTime) lifetimeKey: [now.microsecondsSinceEpoch, expiresAt.microsecondsSinceEpoch],
    };
    return DioCacheData(
      content: _serializeContent(response.requestOptions.responseType, response.data),
      expireDate: expiresAt,
      headers: utf8.encode(jsonEncode(headers)),
      cacheKey: CacheOptions.defaultCacheKeyBuilder(response.requestOptions),
      url: response.requestOptions.extra[EHCacheManager.realUriExtraKey] ?? response.requestOptions.uri.toString(),
    );
  }

  Response toResponse(RequestOptions options) {
    final stored = jsonDecode(utf8.decode(headers)) as Map<String, dynamic>;
    final extra = <String, dynamic>{extraKey: cacheKey};
    if (stored.remove(lifetimeKey) case [final int start, final int end] when start > 0 && end > start && end <= 8640000000000000000) {
      extra[lifetimeKey] = (fetchedAt: DateTime.fromMicrosecondsSinceEpoch(start), expiresAt: DateTime.fromMicrosecondsSinceEpoch(end));
    }
    final httpHeaders = Headers();
    stored.forEach((name, values) {
      final key = name.trim();
      final strings = List<String>.from(values as List);
      if (!_sensitiveHeaders.contains(key.toLowerCase())) {
        httpHeaders.map[key] = strings;
      }
    });
    return Response(
      data: _deserializeContent(options.responseType, content),
      extra: extra,
      headers: httpHeaders,
      statusCode: 304,
      requestOptions: options,
    );
  }

  bool expired() {
    return DateTime.now().isAfter(expireDate);
  }

  static Uint8List _serializeContent(ResponseType type, dynamic content) {
    if (content == null) {
      return Uint8List(0);
    }

    switch (type) {
      case ResponseType.bytes:
        return content;
      case ResponseType.plain:
        return utf8.encode(content);
      case ResponseType.json:
        return utf8.encode(jsonEncode(content));
      default:
        throw UnsupportedError('Response type not supported : $type.');
    }
  }

  static dynamic _deserializeContent(ResponseType type, List<int>? content) {
    switch (type) {
      case ResponseType.bytes:
        return content;
      case ResponseType.plain:
        return (content != null) ? utf8.decode(content) : null;
      case ResponseType.json:
        return (content != null) ? jsonDecode(utf8.decode(content)) : null;
      default:
        throw UnsupportedError('Response type not supported : $type.');
    }
  }
}

class SqliteCacheStore {
  final AppDb appDb;

  SqliteCacheStore({required this.appDb}) {
    cleanExpired();
  }

  Future<void> cleanExpired() async {
    try {
      await DioCacheDao.deleteCacheByDate(DateTime.now());
    } catch (e) {
      log.warning('cache cleanup failed: ${e.runtimeType}');
    }
  }

  Future<void> cleanAll() {
    return DioCacheDao.deleteAllCache();
  }

  Future<void> delete(String key, {String? url}) {
    return DioCacheDao.deleteByCacheKey(key, url: url);
  }

  Future<void> deleteWithUrlPrefix(String urlPrefix) {
    return DioCacheDao.deleteCacheWithUrlPrefix(urlPrefix);
  }

  Future<DioCacheSnapshot?> get(String key) => DioCacheDao.readSnapshot(key);

  Future<void> upsertCache(DioCacheData response) => DioCacheDao.upsertCache(response);

  Future<void> renew(DioCacheSnapshot entry, DateTime expiresAt) => DioCacheDao.renew(entry, expiresAt);

  Future<int> deleteExpired(DioCacheSnapshot entry) => DioCacheDao.deleteExpired(entry);
}
