import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show BooleanExpressionOperators, Value, Variable, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/dao/image_page_scope.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:sqlite3/sqlite3.dart' show OpenMode, sqlite3;

const _owner = '@jh.imagePageScope';
const _cookies = '["fixture=one","session=old","access=first"]';
const _user = '{"fixture":"one","session":"old"}';
const _site = '{"site":"EH"}';

bool _anonymous(String? jar, String? user, String? site) => jar == null && user == null && site == null;
bool _member(String? jar, String? user, String? site) => jar == _cookies && user == _user && site == _site;

Future<ImagePageScope> _observe(AppDb db) async => (await ImagePageScope.observe(db, onCookies: (_) {}))!;
Future<ImagePageLease> _claim(AppDb db, [ImagePageIdentityCheck check = _anonymous]) async => (await (await _observe(db)).claim(check))!;

// Use the very same cache key on both connections to exercise the lease,
// independent of the network layer's URL and salt key builder.
Future<int> _save(ImagePageLease lease, int content) {
  final db = lease.database;
  return db.customUpdate('''
    INSERT OR REPLACE INTO dio_cache (cacheKey, url, expireDate, content, headers)
    SELECT 'sample', 'fixture', 2000000000, ?, x'7b7d' WHERE EXISTS (${ImagePageLease.ownerSql})
  ''', variables: [Variable(Uint8List.fromList([content])), lease.binding], updates: {db.dioCache});
}

Future<({int? content})?> _lookup(ImagePageLease lease) async {
  final row = await lease.database.customSelect('''
    SELECT c.* FROM (${ImagePageLease.ownerSql}) AS owner
    LEFT JOIN dio_cache AS c ON c.cacheKey = 'sample'
  ''', variables: [lease.binding]).getSingleOrNull();
  return row == null ? null : (content: row.readNullable<Uint8List>('content')?.single,);
}

Future<void> _login(LocalConfigService store) async {
  await store.write(configKey: ConfigEnum.ehCookie, value: _cookies);
  await store.write(configKey: ConfigEnum.userSetting, value: _user);
  await store.write(configKey: ConfigEnum.EHSetting, value: _site);
}

Future<void> _logout(LocalConfigService store) async {
  await store.delete(configKey: ConfigEnum.ehCookie);
  await store.delete(configKey: ConfigEnum.userSetting);
  await store.delete(configKey: ConfigEnum.EHSetting);
}

Future<int> _triggerCount(AppDb db) async {
  final row = await db.customSelect("SELECT count(*) AS n FROM sqlite_master WHERE type='trigger' AND tbl_name='local_config'").getSingle();
  return row.read<int>('n');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File file;
  late AppDb db;
  late Set<AppDb> connections;

  AppDb open({bool readOnly = false}) {
    final executor = readOnly ? NativeDatabase.opened(sqlite3.open(file.path, mode: OpenMode.readOnly)) : NativeDatabase(file);
    final connection = AppDb.forTesting(executor);
    connections.add(connection);
    return connection;
  }

  Future<void> close(AppDb connection) async {
    await connection.close();
    connections.remove(connection);
  }

  setUp(() async {
    final oldLog = log;
    final warn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    root = await Directory.systemTemp.createTemp('image-page-scope-');
    file = File('${root.path}/test.sqlite');
    connections = {};
    addTearDown(() async {
      for (final connection in connections) {
        await connection.close();
      }
      log = oldLog;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warn;
      await root.delete(recursive: true);
    });
    log = _Quiet();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = open();
  });

  for (final signedIn in [false, true]) {
    test('a committed partition survives two reopenings without an exit hook (member=$signedIn)', () async {
      if (signedIn) {
        await _login(LocalConfigService(db));
      }
      final check = signedIn ? _member : _anonymous;
      String? previous;
      for (var i = 0; i < 3; i++) {
        final restored = <String?>[];
        final start = (await ImagePageScope.observe(db, onCookies: restored.add))!;
        expect(restored, [signedIn ? _cookies : null]);
        expect(await _triggerCount(db), i == 0 ? 0 : 3);
        final lease = (await start.claim(check))!;
        expect(identical(lease.database, db), isTrue);
        expect(await start.claim(check), isNull);
        expect(await ImagePageScope.fresh(db).claim(check), isNull);
        expect(await lease.isCurrent(), isTrue);
        if (i == 0) {
          expect(await _lookup(lease), (content: null,));
          expect(await _save(lease, 7), 1);
          previous = lease.salt;
        } else {
          expect(lease.salt, previous);
        }
        expect(await _lookup(lease), (content: 7,));
        final rows = await db.select(db.localConfig).get();
        expect(rows.length, signedIn ? 4 : 1);
        final marker = rows.singleWhere((r) => r.configKey == _owner);
        expect(marker.subConfigKey, isEmpty);
        expect(marker.value, matches(RegExp(r'^v1:[a-f0-9-]{36}:[a-f0-9-]{36}$')));
        expect(marker.value, isNot(contains('fixture')));
        await close(db);
        if (i < 2) {
          db = open();
        }
      }
    });
  }

  for (final mode in ['delete', 'wal']) {
    test('one cold observer wins and the previous owner loses all page operations ($mode)', () async {
      expect((await db.customSelect('PRAGMA journal_mode=$mode').getSingle()).data.values.single, mode);
      final a = await _claim(db);
      expect(await _save(a, 1), 1);
      final peer = open();
      final first = await _observe(peer);
      final stale = await _observe(db);
      final b = (await first.claim(_anonymous))!;
      expect(b.salt, a.salt);
      expect(await stale.claim(_anonymous), isNull);
      expect(await stale.claim(_anonymous), isNull);
      expect(await _save(b, 2), 1);
      expect(await _lookup(a), isNull);
      expect(await _save(a, 9), 0);
      final update = db.update(db.dioCache)..where((r) => r.cacheKey.equals('sample') & a.guard);
      expect(await update.write(DioCacheCompanion(expireDate: Value(DateTime.utc(2042)))), 0);
      expect(await (db.delete(db.dioCache)..where((r) => r.cacheKey.equals('sample') & a.guard)).go(), 0);
      expect(await a.revoke(), isFalse);
      var writes = 0;
      Future<void> lateWrite() async {
        writes++;
        await _login(LocalConfigService(db));
      }

      expect(await a.writeIfCurrent(lateWrite), isFalse);
      expect(await a.writeIfCurrent(lateWrite, preserveIf: _anonymous), isFalse);
      expect(writes, 0);
      expect(await _lookup(b), (content: 2,));
      expect((await peer.select(peer.dioCache).getSingle()).expireDate.millisecondsSinceEpoch, 2000000000000);
      final renew = peer.update(peer.dioCache)..where((r) => r.cacheKey.equals('sample') & b.guard);
      expect(await renew.write(DioCacheCompanion(expireDate: Value(DateTime.utc(2042)))), 1);
      expect(await (peer.delete(peer.dioCache)..where((r) => r.cacheKey.equals('sample') & b.guard)).go(), 1);
      expect(await _lookup(b), (content: null,));
      expect(await b.revoke(), isTrue);
      expect(await b.revoke(), isFalse);
      expect(await _save(b, 4), 0);
      expect((await ImagePageScope.fresh(db).claim(_anonymous))!.salt, isNot(a.salt));
    });
  }

  test('two connections racing from the same observation cannot both take over', () async {
    final original = await _claim(db);
    final first = await _observe(db);
    final second = await _observe(open());
    final results = await Future.wait([first.claim(_anonymous), second.claim(_anonymous)]);
    final winner = results.whereType<ImagePageLease>().single;
    expect(winner.salt, original.salt);
    expect(await original.isCurrent(), isFalse);
    expect(await winner.isCurrent(), isTrue);
    expect(await first.claim(_anonymous), isNull);
    expect(await second.claim(_anonymous), isNull);
  });

  test('an empty observation cannot take a newly created lease, even after a failed attempt', () async {
    final empty = await _observe(db);
    final first = await _claim(open());
    expect(await empty.claim(_anonymous), isNull);
    expect(await first.revoke(), isTrue);
    expect(await empty.claim(_anonymous), isNull);
    final shared = await _observe(db);
    final claims = await Future.wait([shared.claim(_anonymous), shared.claim(_anonymous)]);
    expect(claims.whereType<ImagePageLease>(), hasLength(1));
  });

  test('a delayed first use cannot adopt a new session with identical final configuration', () async {
    final original = await _claim(db);
    final waiting = await _observe(db);
    final other = open();
    final legacy = LocalConfigService(other);
    await _login(legacy);
    await _logout(legacy);
    final replacement = await _claim(other);
    expect(replacement.salt, isNot(original.salt));
    expect(await waiting.claim(_anonymous), isNull);
    expect(await replacement.isCurrent(), isTrue);
  });

  // Exercise the installed version's unmodified write/delete calls from a
  // separate connection. No new lease API is invoked by that writer.
  for (final change in ['member', 'password', 'logout', 'relogin', 'access', 'site', 'anonymous round trip']) {
    test('an unmodified configuration writer revokes the ticket on $change', () async {
      final anonymous = change == 'anonymous round trip';
      if (!anonymous) {
        await _login(LocalConfigService(db));
      }
      final check = anonymous ? _anonymous : _member;
      final lease = await _claim(db, check);
      final observed = await _observe(db);
      final legacy = LocalConfigService(open());
      switch (change) {
        case 'member':
        case 'password':
          final old = change == 'member' ? 'one' : 'old';
          await legacy.write(configKey: ConfigEnum.ehCookie, value: _cookies.replaceFirst(old, 'new'));
          await legacy.write(configKey: ConfigEnum.userSetting, value: _user.replaceFirst(old, 'new'));
        case 'logout':
          await _logout(legacy);
        case 'relogin':
          await _logout(legacy);
          await _login(legacy);
        case 'access':
          await legacy.write(configKey: ConfigEnum.ehCookie, value: _cookies.replaceFirst('first', 'second'));
        case 'site':
          await legacy.write(configKey: ConfigEnum.EHSetting, value: '{"site":"EX"}');
          await legacy.write(configKey: ConfigEnum.EHSetting, value: _site);
        case 'anonymous round trip':
          await _login(legacy);
          await _logout(legacy);
      }
      expect(await lease.isCurrent(), isFalse);
      expect(await observed.claim((_, __, ___) => true), isNull);
      expect(await _save(lease, 9), 0);
      expect(await _triggerCount(db), 3);
    });
  }

  test('progress, unrelated subkeys and rollback preserve a lease, a same-value replacement revokes it', () async {
    await _login(LocalConfigService(db));
    final a = await _claim(db, _member);
    final other = open();
    final writer = LocalConfigService(other);
    await writer.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: '42', value: '7');
    await writer.write(configKey: ConfigEnum.ehCookie, subConfigKey: 'other', value: 'sample');
    await expectLater(other.transaction<void>(() async {
      await _logout(writer);
      throw StateError('rollback');
    }), throwsStateError);
    expect(await a.isCurrent(), isTrue);
    await writer.write(configKey: ConfigEnum.userSetting, value: _user);
    expect(await a.isCurrent(), isFalse);
    expect(await writer.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: '42'), '7');
    expect(await writer.read(configKey: ConfigEnum.ehCookie, subConfigKey: 'other'), 'sample');
  });

  test('both sides of an update and an old settings import revoke an anonymous or member lease', () async {
    final other = open();
    final writer = LocalConfigService(other);
    final a = await _claim(db);
    await writer.importLegacyValues({ConfigEnum.EHSetting: {'': _site}}, onlyIfMissing: true);
    expect(await a.isCurrent(), isFalse);
    final b = await _claim(db, (jar, user, site) => jar == null && user == null && site == _site);
    await other.customStatement("UPDATE local_config SET sub_config_key = 'moved' WHERE config_key = 'EHSetting'");
    expect(await b.isCurrent(), isFalse);
    final c = await _claim(db);
    await other.customStatement("UPDATE local_config SET sub_config_key = '' WHERE config_key = 'EHSetting'");
    expect(await c.isCurrent(), isFalse);
  });

  test('only a verified harmless edit can retain the same ticket within its transaction', () async {
    final store = LocalConfigService(db);
    await _login(store);
    final lease = await _claim(db, _member);
    const profile = '{"fixture":"one","session":"old","label":"new"}';
    bool same(String? jar, String? user, String? site) => jar == _cookies && (user == _user || user == profile) && site == _site;
    Future<void> edit() => store.write(configKey: ConfigEnum.userSetting, value: profile);
    expect(await lease.writeIfCurrent(edit, preserveIf: _anonymous), isFalse);
    expect(await store.read(configKey: ConfigEnum.userSetting), _user);
    expect(await lease.writeIfCurrent(edit, preserveIf: same), isTrue);
    expect(await store.read(configKey: ConfigEnum.userSetting), profile);
    expect(await lease.isCurrent(), isTrue);
    expect(await lease.writeIfCurrent(() => store.write(configKey: ConfigEnum.ehCookie, value: 'changed'), preserveIf: same), isTrue);
    expect(await lease.isCurrent(), isFalse);
    expect(await lease.writeIfCurrent(edit, preserveIf: same), isFalse);
    expect(await store.read(configKey: ConfigEnum.ehCookie), 'changed');
  });

  test('a failed authorized write rolls back configuration and revocation together', () async {
    final lease = await _claim(db);
    expect(await lease.writeIfCurrent(() async {
      await _login(LocalConfigService(db));
      throw StateError('not committed');
    }), isFalse);
    expect(await lease.isCurrent(), isTrue);
    expect(await LocalConfigService(db).read(configKey: ConfigEnum.userSetting), isNull);
    expect(await lease.writeIfCurrent(() => _login(LocalConfigService(db))), isTrue);
    expect(await lease.isCurrent(), isFalse);
    expect((await _claim(db, _member)).salt, isNot(lease.salt));
  });

  test('a missing trigger breaks continuity even if the original ticket survives a legacy write', () async {
    final first = await _claim(db);
    await db.customStatement('DROP TRIGGER jh_image_page_scope_INSERT');
    await LocalConfigService(open()).write(configKey: ConfigEnum.EHSetting, value: _site);
    final next = await _claim(db, (jar, user, site) => jar == null && user == null && site == _site);
    expect(next.salt, isNot(first.salt));
    expect(await first.isCurrent(), isFalse);
    expect(await _triggerCount(db), 3);
    await LocalConfigService(db).write(configKey: ConfigEnum.EHSetting, value: _site);
    expect(await next.isCurrent(), isFalse);
  });

  for (final name in ['jh_image_page_scope_INSERT', 'jh_image_page_scope_other']) {
    test('leaves a conflicting object $name intact without authorizing a lease', () async {
      await db.customStatement('CREATE TRIGGER $name AFTER INSERT ON local_config BEGIN SELECT 1; END');
      expect(await (await _observe(db)).claim(_anonymous), isNull);
      expect(await _triggerCount(db), 1);
      expect(await db.select(db.localConfig).get(), isEmpty);
      await _login(LocalConfigService(db));
      expect(await LocalConfigService(db).read(configKey: ConfigEnum.userSetting), _user);
      await db.customStatement('DROP TRIGGER $name');
    });
  }

  test('unknown versions, malformed tickets and corrupt values are not anonymous', () async {
    final a = await _claim(db);
    await db.customStatement('PRAGMA user_version = 77');
    expect(await (await _observe(db)).claim(_anonymous), isNull);
    expect((await db.customSelect('PRAGMA user_version').getSingle()).data.values.single, 77);
    await db.customStatement('PRAGMA user_version = 29');
    expect(await a.isCurrent(), isTrue);
    for (final raw in ['v2:unknown', 'v1:broken']) {
      await db.customStatement('UPDATE local_config SET value=? WHERE config_key=?', [raw, _owner]);
      expect(await ImagePageScope.observe(db, onCookies: (_) {}), isNull);
      expect(await ImagePageScope.fresh(db).claim(_anonymous), isNull);
      expect((await db.select(db.localConfig).getSingle()).value, raw);
    }
    await db.customStatement("INSERT INTO local_config VALUES ('eh_cookies', '', x'0102', '0')");
    var called = false;
    expect(await ImagePageScope.observe(db, onCookies: (_) => called = true), isNull);
    expect(await ImagePageScope.fresh(db).claim((_, __, ___) => called = true), isNull);
    expect(called, isFalse);
  });

  test('incomplete login, rejected decoding and failed comparisons do not grant ownership', () async {
    final store = LocalConfigService(db);
    await store.write(configKey: ConfigEnum.ehCookie, value: _cookies);
    final start = await _observe(db);
    expect(await start.claim(_member), isNull);
    await _login(store);
    expect(await start.claim(_member), isNull);
    expect(await ImagePageScope.observe(db, onCookies: (_) => throw const FormatException()), isNull);
    expect(await (await _observe(db)).claim((_, __, ___) => throw const FormatException()), isNull);
    expect(await _triggerCount(db), 0);
    expect((await db.select(db.localConfig).get()).length, 3);
  });

  test('an outer writer cannot publish a nested lease or have its transaction rolled back', () async {
    final a = await _claim(db);
    final start = await _observe(db);
    final store = LocalConfigService(db);
    await db.transaction(() async {
      await store.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: '42', value: '1');
      expect(await ImagePageScope.observe(db, onCookies: (_) {}), isNull);
      expect(await start.claim(_anonymous), isNull);
      expect(await a.revoke(), isFalse);
      expect(await a.writeIfCurrent(() => _login(store)), isFalse);
      await store.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: '43', value: '2');
    });
    expect(await start.claim(_anonymous), isNull);
    expect(await a.isCurrent(), isTrue);
    expect(await store.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: '42'), '1');
    expect(await store.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: '43'), '2');
  });

  test('read-only and busy writers fail without stealing the lease or blocking later settings', () async {
    final a = await _claim(db);
    final readOnly = open(readOnly: true);
    expect(await (await _observe(readOnly)).claim(_anonymous), isNull);
    final other = open();
    final start = await _observe(other);
    await db.transaction(() async {
      await db.customStatement('UPDATE local_config SET value=value WHERE 0');
      expect(await start.claim(_anonymous), isNull);
    });
    expect(await start.claim(_anonymous), isNull);
    expect(await a.isCurrent(), isTrue);
    await _login(LocalConfigService(other));
    expect(await a.isCurrent(), isFalse);
  });

  test('a deferred commit failure never reports success or leaves a transaction open', () async {
    final lease = await _claim(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    await db.customStatement('CREATE TABLE parent (id INTEGER PRIMARY KEY)');
    await db.customStatement('CREATE TABLE child (id INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED)');
    var reachedCommit = false;
    expect(await lease.writeIfCurrent(() async {
      await _login(LocalConfigService(db));
      await db.customStatement('INSERT INTO child VALUES (1)');
      reachedCommit = true;
    }), isFalse);
    expect(reachedCommit, isTrue);
    expect(await lease.isCurrent(), isTrue);
    expect(await db.customSelect('SELECT * FROM child').get(), isEmpty);
    expect(await LocalConfigService(db).read(configKey: ConfigEnum.ehCookie), isNull);
    expect(await lease.revoke(), isTrue);
  });

  test('baseline schema opens after a handoff and after removal of only the optional objects', () async {
    final store = LocalConfigService(db);
    await _login(store);
    final columns = await db.customSelect('PRAGMA table_info(local_config)').get();
    final a = await _claim(db, _member);
    expect(await _save(a, 7), 1);
    await close(db);
    db = open();
    final old = LocalConfigService(db);
    expect(await old.read(configKey: ConfigEnum.ehCookie), _cookies);
    expect(await old.read(configKey: ConfigEnum.userSetting), _user);
    expect(await old.read(configKey: ConfigEnum.EHSetting), _site);
    expect((await db.customSelect('PRAGMA user_version').getSingle()).data.values.single, 29);
    expect((await db.customSelect('PRAGMA table_info(local_config)').get()).map((r) => r.data), columns.map((r) => r.data));
    await db.transaction(() async {
      await db.customStatement('DELETE FROM local_config WHERE config_key=? AND sub_config_key=?', [_owner, '']);
      for (final event in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.customStatement('DROP TRIGGER jh_image_page_scope_$event');
      }
    });
    await close(db);
    db = open();
    expect(await _triggerCount(db), 0);
    expect((await db.select(db.localConfig).get()).length, 3);
    expect((await db.select(db.dioCache).getSingle()).content.single, 7);
    expect((await db.customSelect('PRAGMA integrity_check').getSingle()).data.values.single, 'ok');
    expect((await _claim(db, _member)).salt, isNot(a.salt));
  });
}

class _Quiet extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
