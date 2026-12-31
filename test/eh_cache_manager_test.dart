import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/network/eh_cache_manager.dart';
import 'package:jhentai/src/network/online_reader_limits.dart';
import 'package:jhentai/src/service/log.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const url = 'https://example.invalid/g/42/0123456789/';
  const age = Duration(hours: 1);
  final key = CacheOptions.defaultCacheKeyBuilder(RequestOptions(extra: {EHCacheManager.realUriExtraKey: url}));
  late Dio client;
  late _Adapter adapter;
  late _Store store;
  late EHCacheManager manager;

  setUp(() async {
    final previousDb = appDb;
    final previousLog = log;
    final warn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    log = _QuietLog();
    final db = appDb = AppDb.forTesting(NativeDatabase.memory());
    store = _Store(appDb: db);
    manager = EHCacheManager(options: CacheOptions(expire: age, store: store));
    adapter = _Adapter();
    client = Dio()
      ..httpClientAdapter = adapter
      ..interceptors.add(manager);
    addTearDown(() async {
      client.close(force: true);
      await db.close();
      appDb = previousDb;
      log = previousLog;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warn;
    });
    await store.ready;
  });

  Future<DioCacheData?> row() => DioCacheDao.selectByCacheKey(key);

  Future<void> seed({String headers = '{}', String body = '"cached"', bool expired = false}) async {
    await DioCacheDao.upsertCache(DioCacheData(
      cacheKey: key,
      url: url,
      headers: utf8.encode(headers),
      content: utf8.encode(body),
      expireDate: DateTime.now().add(Duration(minutes: expired ? -2 : 2)),
    ));
  }

  test('a session hit only renews expiry, preserving the observed lifetime and hiding cookies', () async {
    final options = Options(extra: {EHCacheManager.detailSessionKey: 'one', CacheResponse.lifetimeKey: true});
    final first = await client.get(url, options: options);
    final lifetime = first.extra[CacheResponse.lifetimeKey] as PageLifetime;
    final sessionKey = first.extra[CacheResponse.extraKey] as String;
    final saved = (await DioCacheDao.selectByCacheKey(sessionKey))!;
    final shortened = saved.copyWith(expireDate: saved.expireDate.subtract(const Duration(minutes: 30)));
    await DioCacheDao.upsertCache(shortened);
    await appDb.customStatement('''CREATE TRIGGER protect_payload BEFORE UPDATE OF content, headers, url ON dio_cache
        BEGIN SELECT RAISE(ABORT, 'unexpected payload write'); END''');
    final hit = await client.get(url, options: options);
    expect((hit.statusCode, hit.data), (304, 'network'));
    expect(hit.extra[CacheResponse.lifetimeKey], lifetime);
    expect(hit.headers[CacheResponse.lifetimeKey], isNull);
    expect(hit.headers['set-cookie'], isNull);
    expect(hit.headers.value('x-source'), 'test');
    final renewed = (await DioCacheDao.selectByCacheKey(sessionKey))!;
    expect(renewed.expireDate.isAfter(shortened.expireDate), isTrue);
    expect(renewed.copyWith(expireDate: saved.expireDate), saved);
    expect(await EHCacheManager.readCachedGet(url, {}, detailSession: 'two'), isNull);
    await manager.removeCacheByUrl(url);
    expect((await EHCacheManager.readCachedGet(url, {}, detailSession: 'one'))?.data, 'network');
    await manager.removeCacheByUrl(url, detailSession: 'one');
    expect(await DioCacheDao.selectByCacheKey(sessionKey), isNull);
    expect(adapter.requests, ['GET']);
  });

  test('malformed headers and content are misses, never renewed or replayed', () async {
    for (final (headers, body) in [('[]', '1'), ('{', '1'), ('{"x":[1]}', '1'), ('{}', '{'), ('{}', '')]) {
      await seed(headers: headers, body: body);
      expect(await EHCacheManager.readCachedGet(url, {}), isNull);
      expect((await client.get(url)).statusCode, 200);
    }
    final saved = (await row())!;
    await DioCacheDao.upsertCache(saved.copyWith(content: Uint8List.fromList([255])));
    expect((await client.get(url)).data, 'network');
    expect((await client.get(url)).statusCode, 304);
    expect(adapter.requests, hasLength(6));
  });

  test('clearing between lookup and renewal never brings the row back', () async {
    await seed();
    store.afterRead = manager.removeAllCache;
    expect((await client.get(url)).data, 'cached');
    expect(await row(), isNull);
    expect(adapter.requests, isEmpty);
  });

  test('clear and refill can reuse both the rowid and the expiry of an earlier read', () async {
    await seed();
    final snapshot = (await store.get(key))!;
    final replacement = snapshot.data.copyWith(content: utf8.encode('"refill"'));
    store.afterRead = () async {
      await manager.removeAllCache();
      await DioCacheDao.upsertCache(replacement);
    };
    expect((await client.get(url)).data, 'cached');
    final current = (await DioCacheDao.readSnapshot(key))!;
    expect(current.rowId, snapshot.rowId);
    expect(current.data, replacement);
    expect(adapter.requests, isEmpty);
  });

  test('a stale expiry cannot delete a same-second refill after a URL clear', () async {
    await seed(expired: true);
    final snapshot = (await store.get(key))!;
    await manager.removeCacheByUrl(url);
    final replacement = snapshot.data.copyWith(content: utf8.encode('"refill"'));
    await DioCacheDao.upsertCache(replacement);
    expect((await store.get(key))!.rowId, snapshot.rowId);
    expect(await DioCacheDao.deleteExpired(snapshot), 0);
    expect(await row(), replacement);
  });

  test('stale expiry cleanup cannot delete a renewed entry with the same rowid', () async {
    await seed(expired: true);
    final snapshot = (await store.get(key))!;
    final renewed = snapshot.data.expireDate.add(age);
    expect(await DioCacheDao.renew(snapshot, renewed), 1);
    expect(await DioCacheDao.deleteExpired(snapshot), 0);
    expect((await row())!.expireDate, renewed);
  });

  for (final expired in [false, true]) {
    test('a replacement survives late maintenance of a snapshot (expired: $expired)', () async {
      await seed(expired: expired);
      final original = (await row())!;
      final replacement = original.copyWith(
        expireDate: expired ? original.expireDate.add(const Duration(days: 1)) : original.expireDate,
        content: utf8.encode('"new"'),
        headers: utf8.encode('{"x":["new"]}'),
      );
      store.afterRead = () => DioCacheDao.upsertCache(replacement);
      adapter.status = 201; // Pass through without caching a third response.
      final result = await client.get(url);
      expect(result.data, expired ? 'network' : 'cached');
      expect(adapter.requests, expired ? ['GET'] : <String>[]);
      expect(await row(), replacement);
    });
  }

  test('failed renewal keeps the hit, failed expiry cleanup still forwards once', () async {
    await seed();
    await appDb.customStatement("CREATE TRIGGER deny_touch BEFORE UPDATE ON dio_cache BEGIN SELECT RAISE(ABORT, 'busy'); END");
    expect((await client.get(url)).data, 'cached');
    expect(adapter.requests, isEmpty);
    await appDb.customStatement('DROP TRIGGER deny_touch');
    await seed(expired: true);
    await appDb.customStatement("CREATE TRIGGER deny_delete BEFORE DELETE ON dio_cache BEGIN SELECT RAISE(ABORT, 'busy'); END");
    expect((await client.get(url)).data, 'network');
    expect(adapter.requests, ['GET']);
  });

  test('read and write errors do not strand a request or repeat a POST', () async {
    store.afterRead = () async => throw StateError('read failed');
    store.failSave = true;
    expect((await client.get(url)).data, 'network');
    expect((await client.post(url)).data, 'network');
    expect(adapter.requests, ['GET', 'POST']);
    expect(await row(), isNull);
  });

  test('invalid network JSON remains a single failed request', () async {
    await seed(body: '{');
    adapter.body = '{';
    await expectLater(client.get(url), throwsA(isA<DioException>()));
    expect(adapter.requests, ['GET']);
  });

  test('POST and disabled cache bypass a hit, noCache refreshes it once', () async {
    await seed();
    final original = await row();
    expect((await client.post(url)).data, 'network');
    expect((await client.get(url, options: const CacheOptions(policy: CachePolicy.disable, expire: age).toOptions())).data, 'network');
    expect(await row(), original);
    await client.get(url, options: const CacheOptions(policy: CachePolicy.noCache, expire: age).toOptions());
    expect((await client.get(url)).data, 'network');
    expect(adapter.requests, ['POST', 'GET', 'GET']);
  });

  test('a cancellation error from the store is propagated without sending the request', () async {
    final token = CancelToken()..cancel('stop');
    store.afterRead = () async => throw token.cancelError!;
    await expectLater(client.get(url), throwsA(same(token.cancelError)));
    final probe = OnlineReaderToken(OnlineReaderLimits(), () => true, () => true, cacheOnly: true);
    await expectLater(client.get(url, cancelToken: probe), throwsA(same(token.cancelError)));
    expect(probe.cacheMiss, isNull);
    expect(adapter.requests, isEmpty);
  });

  test('cancellation during a read never falls through to the adapter or renews the hit', () async {
    await seed();
    final before = await row();
    final token = CancelToken();
    store.afterRead = () async => token.cancel('cancel during read');
    await expectLater(client.get(url, cancelToken: token), throwsA(isA<DioException>().having((e) => e.type, 'type', DioExceptionType.cancel)));
    expect(await row(), before);
    expect(adapter.requests, isEmpty);
  });
}

class _Store extends SqliteCacheStore {
  _Store({required super.appDb});

  late final Future<void> ready;
  Future<void> Function()? afterRead;
  bool failSave = false;

  @override
  Future<void> cleanExpired() => ready = super.cleanExpired();

  @override
  Future<DioCacheSnapshot?> get(String key) async {
    final result = await super.get(key);
    await afterRead?.call();
    return result;
  }

  @override
  Future<void> upsertCache(DioCacheData response) async {
    if (failSave) {
      throw StateError('write failed');
    }
    await super.upsertCache(response);
  }
}

class _Adapter implements HttpClientAdapter {
  final requests = <String>[];
  int status = 200;
  String body = '"network"';

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options.method);
    return ResponseBody.fromString(body, status, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
      'x-source': ['test'],
      'set-cookie': ['test=one'],
    });
  }

  @override
  void close({bool force = false}) {}
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void trace(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}
}
