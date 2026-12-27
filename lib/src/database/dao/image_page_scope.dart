import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../enum/config_enum.dart';
import '../database.dart';

/// Raw default-subkey values, for synchronous comparison with the live client.
/// A missing row is null. A failed read never calls the predicate.
typedef ImagePageIdentityCheck = bool Function(String? cookies, String? userSetting, String? ehSetting);

const _key = '@jh.imagePageScope';
const _owner = "config_key = '$_key' AND sub_config_key = ''";
const _owns = '$_owner AND value = ?';
const _uuid = '[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}';
final _ticket = RegExp('^v1:($_uuid):$_uuid\$');

/// A one-use observation made while restoring the primary client's cookies.
/// Keep only a random ticket, never the values compared during the claim.
final class ImagePageScope {
  ImagePageScope._(this._db, this._observed);

  /// After an explicit identity change, never adopt an existing partition.
  ImagePageScope.fresh(AppDb db) : this._(db, null);

  final AppDb _db;
  final String? _observed;
  bool _used = false;
  bool _displaced = false;
  bool get displaced => _displaced;
  bool get hasObservation => _observed != null;

  static Future<ImagePageScope?> observe(AppDb db, {required void Function(String? cookies) onCookies}) async {
    final snapshot = await _atomic(db, () async {
      final values = await _read(db, includeSettings: false);
      return (ticket: values[_key], cookies: values['eh_cookies']);
    }, readOnly: true);
    if (snapshot == null || (snapshot.ticket != null && !_ticket.hasMatch(snapshot.ticket!))) {
      return null;
    }
    try {
      onCookies(snapshot.cookies);
      return ImagePageScope._(db, snapshot.ticket);
    } catch (_) {
      return null;
    }
  }

  /// Share the returned future among requests of this one client generation.
  /// An intervening claim, a revoked ticket or an error consumes this attempt.
  Future<ImagePageLease?> claim(ImagePageIdentityCheck matches) async {
    if (_used) {
      return null;
    }
    _used = true;
    final db = _db;
    return _atomic<ImagePageLease?>(db, () async {
      final values = await _read(db);
      final old = values[_key];
      if (old != _observed) {
        _displaced = true;
        return null;
      }
      if (!_matches(values, matches)) {
        return null;
      }
      // Missing protection breaks continuity even if all values look identical.
      final intact = await _ensureTriggers(db);
      final salt = intact && old != null ? _ticket.firstMatch(old)!.group(1)! : const Uuid().v4();
      final ticket = 'v1:$salt:${const Uuid().v4()}';
      await _store(db, ticket, old);
      return ImagePageLease._(db, salt, ticket);
    });
  }

  // A displaced client can still use a private, process-only partition
  // while the actual account matches. Never observe or claim again here.
  Future<bool> matchesCurrent(ImagePageIdentityCheck matches, {bool requireObservation = false}) async =>
      await _atomic(_db, () async {
        final snapshot = await _read(_db);
        return (!requireObservation || snapshot[_key] == _observed) && _matches(snapshot, matches);
      }, readOnly: true) ?? false;

  // Site preferences describe an account but do not constitute a login.
  // Saving them must neither create nor invalidate a page lease.
  Future<bool> saveSiteSettings(String value, ImagePageLease? lease, ImagePageIdentityCheck matches, bool Function() current) async {
    return await _atomic(_db, () async {
      final before = await _read(_db);
      if (!current() || before[_key] != (lease?._value ?? _observed) || !_matches(before, matches)) {
        return false;
      }
      await _writeConfig(_db, ConfigEnum.siteSetting.key, value);
      if (!current()) {
        throw StateError('Site settings superseded');
      }
      return true;
    }) ?? false;
  }

  // A deliberate login or site selection always revokes the old ticket.
  // Run the comparison in the same top-level transaction as both writes.
  static Future<bool> changeIdentity(AppDb db, Map<ConfigEnum, String?> changes, bool Function() current,
      {ImagePageScope? scope, ImagePageLease? lease, ImagePageIdentityCheck? matches}) async {
    if (changes.isEmpty || !const {ConfigEnum.userSetting, ConfigEnum.EHSetting, ConfigEnum.ehCookie}.containsAll(changes.keys)) {
      return false;
    }
    final saved = await _atomic(db, () async {
      if (scope != null) {
        final before = await _read(db);
        if (!identical(scope._db, db) || before[_key] != (lease?._value ?? scope._observed) || !_matches(before, matches!)) {
          return false;
        }
        final account = changes[ConfigEnum.userSetting];
        if (account != null) {
          // A login may have waited behind other edits. Preserve the latest
          // choices only when replacing the very same member.
          final prior = before[ConfigEnum.userSetting.key];
          final old = prior == null ? null : jsonDecode(prior) as Map;
          final next = jsonDecode(account) as Map;
          for (final field in ['defaultFavoriteIndex', 'defaultTagSetNo']) {
            next[field] = old != null && old['ipbMemberId'] == next['ipbMemberId'] ? old[field] as int? : null;
          }
          changes[ConfigEnum.userSetting] = jsonEncode(next);
        }
        final site = changes[ConfigEnum.EHSetting];
        final previous = before[ConfigEnum.EHSetting.key];
        if (site != null && previous != null &&
            (jsonDecode(previous)['redirect2Eh'] ?? true) != jsonDecode(site)['redirect2Eh']) {
          return false;
        }
      }
      if (!current()) {
        return false;
      }
      // These writes are provisional until COMMIT. Do not mark a rolled
      // back edit as an incomplete application login.
      for (final change in changes.entries) {
        if (change.value case final value?) {
          await _writeConfig(db, change.key.key, value);
        } else {
          await db.customUpdate("DELETE FROM main.local_config WHERE config_key = ? AND sub_config_key = ''",
              variables: [Variable(change.key.key)], updates: {db.localConfig}, updateKind: UpdateKind.delete);
        }
      }
      final logout = changes.containsKey(ConfigEnum.userSetting) && changes[ConfigEnum.userSetting] == null;
      if (logout) {
        await db.customUpdate("DELETE FROM main.local_config WHERE config_key = ? AND sub_config_key = ''",
            variables: [Variable(ConfigEnum.siteSetting.key)], updates: {db.localConfig}, updateKind: UpdateKind.delete);
      }
      final after = await _read(db, includeTicket: false, includeSiteSettings: logout);
      if (logout && after.containsKey(ConfigEnum.siteSetting.key)) {
        throw StateError('Site settings could not be cleared');
      }
      if (!current() || changes.entries.any((e) => after[e.key.key] != e.value)) {
        throw StateError('Superseded identity write');
      }
      return true;
    });
    if (saved == null) {
      throw StateError('Identity write failed');
    }
    return saved;
  }

  // A missing ticket is also a snapshot, never a reason to fall back to
  // writing a whole, possibly obsolete account. A false result means that
  // the caller has been superseded. A storage failure is reported separately.
  Future<bool> savePreference(String key, Map<String, Object?> changes, Map<String, Object?> expected,
      ImagePageIdentityCheck matches, ImagePageLease? lease) async {
    final ticket = lease?._value ?? _observed;
    final patch = Map.of(changes);
    final allowed = switch (key) {
      'userSetting' => const {'userName', 'avatarImgUrl', 'nickName', 'defaultFavoriteIndex', 'defaultTagSetNo'},
      // Saving the redirect switch also commits the EX site selected
      // during login. This must never preserve a page ticket.
      'EHSetting' when ticket == null && patch['site'] == 'EX' && patch['redirect2Eh'] is bool => const {'redirect2Eh', 'site'},
      'EHSetting' => const {'redirect2Eh'},
      _ => const <String>{},
    };
    if (patch.isEmpty || !allowed.containsAll(patch.keys) || (lease != null && !identical(lease.database, _db))) {
      return false;
    }
    final db = _db;
    final saved = await _atomic(db, () async {
      final before = await _read(db);
      if (before[_key] != ticket || !_matches(before, matches)) {
        return false;
      }
      final previous = before[key];
      final fields = previous != null
          ? jsonDecode(previous) as Map<String, dynamic>
          : key == 'EHSetting'
              ? <String, dynamic>{'site': 'EH'}
              : <String, dynamic>{'ipbMemberId': null, 'ipbPassHash': null};
      // Another client may have edited this setting even when neither
      // process has opened an image. Merge unrelated edits, reject conflicts.
      if (key == 'EHSetting') {
        fields['redirect2Eh'] ??= true;
      }
      if (previous != null && expected.entries.any((e) => fields[e.key] != e.value && fields[e.key] != patch[e.key])) {
        return false;
      }
      final value = jsonEncode(fields..addAll(patch));
      await _writeConfig(db, key, value);
      final after = await _read(db);
      if (after[_key] != null || after[key] != value || !_matches(after, matches)) {
        throw StateError('Image page preference changed identity');
      }
      if (ticket != null) {
        await _store(db, ticket, null);
      }
      return true;
    });
    if (saved == null) {
      // _atomic has already rolled back. Do not expose SQL or its parameters.
      throw StateError('Could not commit account preference');
    }
    return saved;
  }

  // Never grant a lease from a cookie response. An ordinary sk refresh
  // can retain an existing verified lease only in this same transaction.
  Future<bool> replaceCookies(String value, ImagePageIdentityCheck matches, bool Function() current,
      {ImagePageLease? lease, bool retain = false}) async {
    final db = _db;
    final ticket = lease?._value ?? _observed;
    return await _atomic(db, () async {
      final before = await _read(db);
      if (before[_key] != ticket || !_matches(before, matches) || !current()) {
        return false;
      }
      // Keep the ordinary response on Drift's cookie INSERT path. The
      // enclosing transaction owns rollback and verifies the persisted row.
      await db.into(db.localConfig).insert(
        LocalConfigData(configKey: 'eh_cookies', subConfigKey: '', value: value, utime: DateTime.now().toString()),
        mode: InsertMode.insertOrReplace,
      );
      final after = await _read(db);
      if (!current() || after['eh_cookies'] != value || after['userSetting'] != before['userSetting'] ||
          after['EHSetting'] != before['EHSetting'] || after[_key] != null) {
        throw StateError('Cookie session changed');
      }
      if (retain && ticket != null) {
        await _store(db, ticket, null);
      }
      return true;
    }) ?? false;
  }
}

Future<void> _writeConfig(AppDb db, String key, String value) async {
  final affected = await db.customUpdate(
    "INSERT OR REPLACE INTO main.local_config (config_key, sub_config_key, value, utime) VALUES (?, '', ?, ?)",
    variables: [Variable(key), Variable(value), Variable(DateTime.now().toString())],
    updates: {db.localConfig},
    updateKind: UpdateKind.insert,
  );
  if (affected != 1) {
    throw StateError('Configuration write failed');
  }
}

/// The salt identifies the partition. Only the full ticket authorizes access.
final class ImagePageLease {
  ImagePageLease._(this.database, this.salt, this._value);

  final AppDb database;
  final String salt;
  final String _value;

  /// Embed in a LEFT JOIN for lookup or WHERE EXISTS for a conditional insert.
  /// Bind [binding] at this query's single placeholder, on [database] only.
  static const ownerSql = 'SELECT 1 FROM main.local_config WHERE $_owns';
  Variable<String> get binding => Variable(_value);

  /// Combine with the cache row's own snapshot predicate on renew or delete.
  Expression<bool> get guard => existsQuery(database.select(database.localConfig)
    ..where((row) => row.configKey.equals(_key) & row.subConfigKey.equals('') & row.value.equals(_value)));

  Future<bool> isCurrent() async => await checkOwnership() ?? false;

  // A failed lookup cannot authorize a read, but it does not establish
  // that another client has displaced this generation.
  Future<bool?> checkOwnership() async {
    try {
      return await database.customSelect(ownerSql, variables: [binding]).getSingleOrNull() != null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> revoke() async {
    final removed = await _atomic(database, () => database.customUpdate('DELETE FROM main.local_config WHERE $_owns', variables: [binding]));
    return removed == 1;
  }

  /// Only for a short, same-database write on behalf of this response.
  /// An identity write revokes the ticket. For a single known harmless edit,
  /// [preserveIf] must confirm the same identity both before and after the edit.
  /// Never use that exception for a login, a site change or a batch of writes.
  Future<bool> writeIfCurrent(Future<void> Function() write, {ImagePageIdentityCheck? preserveIf}) async {
    final db = database;
    final committed = await _atomic(db, () async {
      if (preserveIf != null) {
        final before = await _read(db);
        if (before[_key] != _value || !_matches(before, preserveIf)) {
          return false;
        }
      } else if (!await isCurrent()) {
        return false;
      }
      await write();
      if (preserveIf != null) {
        final after = await _read(db);
        if (after[_key] == null && _matches(after, preserveIf)) {
          await _store(db, _value, null);
        }
      }
      return true;
    });
    return committed ?? false;
  }
}

// Drift's nested transaction may only release a savepoint. A lease must not
// escape an outer rollback. Own the connection while using SQLite's top-level
// BEGIN, which fails inside another transaction. Never roll back a failed BEGIN.
Future<T?> _atomic<T>(AppDb db, Future<T> Function() action, {bool readOnly = false}) async {
  try {
    return await db.exclusively(() async {
      await db.customStatement(readOnly ? 'BEGIN' : 'BEGIN IMMEDIATE');
      try {
        final result = await action();
        await db.customStatement('COMMIT');
        return result;
      } catch (_) {
        await db.customStatement('ROLLBACK');
        rethrow;
      }
    });
  } catch (_) {
    // Optional cache access must not expose configuration data in diagnostics.
    return null;
  }
}

bool _matches(Map<String, String> values, ImagePageIdentityCheck matches) =>
    matches(values['eh_cookies'], values['userSetting'], values['EHSetting']);

Future<Map<String, String>> _read(AppDb db, {bool includeSettings = true, bool includeTicket = true, bool includeSiteSettings = false}) async {
  final keys = [
    if (includeTicket) "'$_key'",
    if (includeSiteSettings) "'siteSetting'",
    "'eh_cookies'",
    if (includeSettings) "'userSetting', 'EHSetting'",
  ].join(', ');
  final rows = await db.customSelect("SELECT config_key, value FROM main.local_config WHERE sub_config_key = '' AND config_key IN ($keys)").get();
  // Drift's read<String> would stringify a corrupt blob as a list of bytes.
  final values = {for (final row in rows) row.data['config_key'] as String: row.data['value'] as String};
  if (values.length != rows.length) {
    throw StateError('Ambiguous image page configuration');
  }
  return values;
}

Future<void> _store(AppDb db, String ticket, String? previous) async {
  final args = [Variable(ticket), Variable(DateTime.now().toString())];
  final changed = previous == null
      ? await db.customUpdate("INSERT OR IGNORE INTO main.local_config (config_key, sub_config_key, value, utime) VALUES ('$_key', '', ?, ?)", variables: args)
      : await db.customUpdate('UPDATE main.local_config SET value = ?, utime = ? WHERE $_owns', variables: [...args, Variable(previous)]);
  if (changed != 1 || await db.customSelect(ImagePageLease.ownerSql, variables: [Variable(ticket)]).getSingleOrNull() == null) {
    throw StateError('Image page lease was not saved');
  }
}

const _prefix = 'jh_image_page_scope_';
const _keys = "('eh_cookies', 'userSetting', 'EHSetting')";
const _before = "OLD.sub_config_key = '' AND OLD.config_key IN $_keys";
const _after = "NEW.sub_config_key = '' AND NEW.config_key IN $_keys";

// Older clients issue INSERT OR REPLACE. Its INSERT must independently
// invalidate the ticket, including when the replacement has the same value.
final _triggers = {
  for (final (event, condition) in [('INSERT', _after), ('DELETE', _before), ('UPDATE', '($_before) OR ($_after)')])
    '$_prefix$event': 'CREATE TRIGGER $_prefix$event AFTER $event ON local_config WHEN $condition BEGIN DELETE FROM local_config WHERE $_owner; END',
};

Future<bool> _ensureTriggers(AppDb db) async {
  final version = await db.customSelect('PRAGMA main.user_version').getSingle();
  if (version.read<int>('user_version') != db.schemaVersion) {
    throw StateError('Unexpected database version');
  }
  const primaryKey = {'config_key': 1, 'sub_config_key': 2, 'value': 0, 'utime': 0};
  final columns = await db.customSelect('PRAGMA main.table_info(local_config)').get();
  if (columns.length != primaryKey.length ||
      columns.any((c) => c.data['type'] != 'TEXT' || c.data['notnull'] != 1 || c.data['pk'] != primaryKey[c.data['name']])) {
    throw StateError('Unexpected local configuration schema');
  }
  // An unrelated trigger on this table could suppress the revocation DELETE.
  final objects = await db.customSelect('''
    SELECT name, sql FROM main.sqlite_master
      WHERE lower(name) GLOB '$_prefix*' OR (type = 'trigger' AND lower(tbl_name) = 'local_config')
    UNION ALL SELECT name, NULL FROM sqlite_temp_master
      WHERE lower(name) GLOB '$_prefix*' OR lower(tbl_name) = 'local_config'
  ''').get();
  final missing = Map.of(_triggers);
  for (final object in objects) {
    final expected = missing.remove(object.read<String>('name'));
    if (expected == null || object.readNullable<String>('sql') != expected) {
      throw StateError('Conflicting image page trigger');
    }
  }
  for (final statement in missing.values) {
    await db.customStatement(statement);
  }
  return missing.isEmpty;
}
