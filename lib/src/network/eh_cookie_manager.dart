import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals;

import '../enum/config_enum.dart';
import '../service/local_config_service.dart';
import '../setting/network_setting.dart';
import '../utils/cookie_util.dart';
import 'eh_cache_manager.dart' show CacheResponse, EHCacheManager;
import 'online_reader_limits.dart';

typedef SessionGuard = bool Function();

/// Cookies private to one login, including its verification requests.
/// Nothing here can update the live jar or a configuration row.
final class LoginCookies {
  final values = [Cookie('nw', '1'), Cookie('datatags', '1')];

  void accept(List<Cookie> incoming) {
    EHCookieManager.filter(incoming);
    values.removeWhere((old) => incoming.any((c) => c.name == old.name));
    values.addAll(incoming);
  }
}

class EHCookieManager extends Interceptor {
  static const anonymousRequestExtraKey = 'ehAnonymousRequest';
  static const preserveCookieJarExtraKey = 'ehPreserveCookieJar';
  static const sessionGuardKey = 'ehSessionGuard';
  static const loginKey = 'ehLogin';

  bool _current(RequestOptions options) => (options.extra[sessionGuardKey] as bool Function()?)?.call() ?? true;
  final LocalConfigService localConfigService;
  final void Function() onAccountChanged;
  final void Function(bool accountChanged) onFavoriteSessionChanged;
  final SessionGuard Function()? captureSession;
  final bool Function()? accountInvalid;
  // Profile numbers are local to the selected site. Changing sp within
  // that list does not change the account which owns the list.
  Object _accessRevision = Object();
  Object get accessRevision => _accessRevision;
  Future<bool> Function(String value, SessionGuard current, bool refreshKey, void Function() publish)? commitResponse;

  List<Cookie> cookies = [Cookie('nw', '1'), Cookie('datatags', '1')];

  EHCookieManager(this.localConfigService, {required this.onAccountChanged, required this.onFavoriteSessionChanged, this.captureSession, this.accountInvalid});

  (String?, String?) get _account => (
        cookies.where((cookie) => cookie.name == 'ipb_member_id').firstOrNull?.value,
        cookies.where((cookie) => cookie.name == 'ipb_pass_hash').firstOrNull?.value,
      );

  bool matchesAccount(int? memberId, String? passHash) {
    final (cookieId, cookieHash) = _account;
    return memberId != null && memberId > 0 &&
        passHash != null && passHash.isNotEmpty && passHash != '0' &&
        int.tryParse(cookieId ?? '') == memberId && passHash == cookieHash;
  }

  void _notifySessionChange(Set<String> changed) {
    final changedAccount = changed.contains('ipb_member_id') || changed.contains('ipb_pass_hash');
    if (changedAccount || changed.contains('igneous')) {
      _accessRevision = Object();
    }
    if (changedAccount) {
      onAccountChanged();
    }
    if (changedAccount || changed.contains('igneous') || changed.contains('sp')) {
      onFavoriteSessionChanged(changedAccount);
    }
  }

  static List<Cookie> decode(String? value) {
    if (value == null) {
      return [];
    }
    final raw = jsonDecode(value) as List;
    return raw.cast<String>().map(Cookie.fromSetCookieValue).toList();
  }

  Future<void> initCookies() async {
    String? string = await localConfigService.read(configKey: ConfigEnum.ehCookie);
    cookies.addAll(decode(string));
  }

  Set<String> _changes(List<Cookie> incoming) {
    // Requests send all values, including duplicates. Compare each name in
    // wire order before treating an entire passive update as redundant.
    List<String> values(List<Cookie> source, String name) => [for (final c in source) if (c.name == name) c.value];
    final names = {for (final cookie in incoming) cookie.name};
    return {for (final name in names) if (!listEquals(values(cookies, name), values(incoming, name))) name};
  }

  Future<void> replaceCookies(List<Cookie> incoming, {bool passive = false}) async {
    final changed = _changes(incoming);
    if (passive && changed.isEmpty) {
      return;
    }
    cookies.removeWhere((cookie) => incoming.any((c) => c.name == cookie.name));
    cookies.addAll(incoming);
    _notifySessionChange(changed);

    await _persistCookies();
  }

  Future<void> removeCookies(List<String> cookieNames) async {
    final removed = {for (final c in cookies) if (cookieNames.contains(c.name)) c.name};
    cookies.removeWhere((cookie) => removed.contains(cookie.name));
    _notifySessionChange(removed);

    await _persistCookies();
  }

  static Iterable<Cookie> persistentCookies(List<Cookie> source) => source.where((cookie) => cookie.name != 'nw' && cookie.name != 'datatags');

  static String encode(List<Cookie> source) => jsonEncode([for (final cookie in persistentCookies(source)) cookie.toString()]);

  void publish(List<Cookie> next) {
    final removed = cookies.where((old) => !next.any((c) => c.name == old.name));
    final changed = {..._changes(next), for (final c in removed) c.name};
    cookies = List.of(next);
    _notifySessionChange(changed);
  }

  // Keep the in-memory change synchronous. Order whole-jar writes with
  // login and logout even if the previous write is still awaiting SQLite.
  Future<void> _persistCookies() {
    final saved = encode(cookies);
    return localConfigService.withConfigEdit(ConfigEnum.ehCookie, () async {
      await localConfigService.write(configKey: ConfigEnum.ehCookie, value: saved);
    });
  }

  // A live response from a displaced process must not replace the jar of
  // its successor. Rebuild from the latest jar inside the existing queue.
  Future<void> saveResponse(List<Cookie> incoming, SessionGuard valid, void Function() accepted) {
    filter(incoming);
    if (incoming.isEmpty || _changes(incoming).isEmpty) {
      return Future.value();
    }
    return localConfigService.withConfigEdit(ConfigEnum.ehCookie, () async {
      if (!valid()) {
        throw StateError('Cookie session changed');
      }
      final changed = _changes(incoming);
      if (changed.isEmpty) {
        return;
      }
      final before = List.of(cookies);
      // Do not reorder credentials repeated verbatim alongside an sk
      // rotation. _changes compares every value of each name in wire order.
      final edits = incoming.where((c) => changed.contains(c.name)).toList();
      final next = [...cookies.where((c) => !changed.contains(c.name)), ...edits];
      bool current() => valid() && listEquals(before, cookies);
      final refreshKey = edits.length == 1 && edits.single.name == 'sk' && edits.single.value.isNotEmpty;
      void publish() {
        // A cancellation after COMMIT can stop delivery, but the same
        // client's next edit must start from the committed jar.
        if (!listEquals(before, cookies)) {
          throw StateError('Cookie jar replaced');
        }
        final deliver = valid();
        cookies = next;
        _notifySessionChange(changed);
        if (!deliver) {
          throw StateError('Cookie response superseded');
        }
        accepted();
      }

      if (!await commitResponse!(encode(next), current, refreshKey, publish)) {
        throw StateError('Cookie update declined');
      }
    });
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    try {
      final anonymous = options.extra[anonymousRequestExtraKey] == true;
      final attach = !anonymous && networkSetting.allHostAndIPs.contains(options.uri.host);
      if (attach && captureSession != null && options.extra[preserveCookieJarExtraKey] != true && !options.extra.containsKey(EHCacheManager.detailGuardKey)) {
        options.extra.putIfAbsent(sessionGuardKey, captureSession!);
      }
      // Check immediately before adding credentials, after any queued work.
      final invalid = attach && options.extra[loginKey] is! LoginCookies && accountInvalid?.call() == true;
      if (invalid || !_current(options) || !EHCacheManager.acceptsDetail(options)) {
        handler.reject(DioException.requestCancelled(requestOptions: options, reason: 'Account changed'));
        return;
      }
      if (anonymous) {
        options.headers.removeWhere((key, _) =>
            key.toLowerCase() == HttpHeaders.cookieHeader || key.toLowerCase() == HttpHeaders.authorizationHeader);
      } else if (attach) {
        final login = options.extra[loginKey];
        options.headers[HttpHeaders.cookieHeader] = CookieUtil.parse2String(login is LoginCookies ? login.values : cookies);
      }
      handler.next(options);
    } on Exception catch (e, stackTrace) {
      var err = DioException(requestOptions: options, error: e, stackTrace: stackTrace);
      handler.reject(err, true);
    }
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) async {
    try {
      final options = response.requestOptions;
      if (options.cancelToken?.cancelError case final error?) {
        return handler.reject(error, true);
      }
      if (!EHCacheManager.acceptsDetail(options)) {
        return handler.reject(DioException.requestCancelled(requestOptions: options, reason: 'Detail session changed'), true);
      }
      // A live reply can both announce a restriction and rotate access.
      // Observe it under its admitted identity before publishing its cookies.
      final live = response.extra[CacheResponse.extraKey] == null && _current(options);
      final token = options.cancelToken;
      final refused = live && token is OnlineReaderToken && token.observeWarning(response.data);
      if (live &&
          options.extra[anonymousRequestExtraKey] != true &&
          options.extra[preserveCookieJarExtraKey] != true &&
          response.headers[HttpHeaders.setCookieHeader] != null &&
          networkSetting.allHostAndIPs.contains(options.uri.host)) {
        final incoming = _responseCookies(response);
        if (options.extra[loginKey] case final LoginCookies login) {
          login.accept(incoming);
          return handler.next(response);
        }
        final passive = options.extra[loginKey] != true;
        // A valid Set-Cookie may itself rotate the generation. Distinguish
        // that from a second change while persisting the accepted response.
        var accepted = captureSession?.call();
        if (commitResponse != null && passive) {
          final started = accepted!;
          await saveResponse(incoming, () => started() && options.cancelToken?.isCancelled != true, () => accepted = captureSession!());
        } else {
          final pending = storeEHCookies(incoming, passive: passive);
          accepted = captureSession?.call();
          await pending;
        }
        if (accepted != null && options.extra.containsKey(EHCacheManager.detailGuardKey)) {
          if (!accepted!()) {
            return handler.reject(DioException.requestCancelled(requestOptions: options, reason: 'Detail session changed'), true);
          }
          // Only this response's own authorized update can advance its
          // delivery guard. The cache write still uses the original guard.
          response.extra[EHCacheManager.detailGuardKey] = accepted;
        }
      }
      if (refused) {
        return handler.reject(DioException(requestOptions: options, message: token.limits.message), true);
      }
      handler.next(response);
    } catch (e, s) {
      if (response.requestOptions.cancelToken?.cancelError case final error?) {
        return handler.reject(error, true);
      }
      // Neither a parser exception nor a database error may expose cookies.
      return handler.reject(DioException(requestOptions: response.requestOptions, error: e.runtimeType, stackTrace: s), true);
    }
  }

  static void filter(List<Cookie> cookies) {
    /// https://github.com/Ehviewer-Overhauled/Ehviewer/issues/873
    cookies.removeWhere((cookie) => cookie.name == '__utmp');
    cookies.removeWhere((cookie) => cookie.name == 'igneous' && cookie.value == 'mystery');
  }

  Future<void> storeEHCookies(List<Cookie> cookies, {bool passive = false}) async {
    filter(cookies);
    if (cookies.isNotEmpty) {
      await replaceCookies(cookies, passive: passive);
    }
  }

  Future<bool> removeAllCookies({required bool clearImmediately}) async {
    final deletion = localConfigService.withConfigEdit(ConfigEnum.ehCookie, () => localConfigService.delete(configKey: ConfigEnum.ehCookie));
    if (!clearImmediately) {
      await deletion;
    }
    final removed = {for (final c in cookies) c.name};
    cookies = [Cookie('nw', '1'), Cookie('datatags', '1')];
    _notifySessionChange(removed);
    return deletion;
  }

  List<Cookie> _responseCookies(Response response) {
    final incoming = <Cookie>[];
    for (final header in response.headers[HttpHeaders.setCookieHeader]!) {
      try {
        final cookie = Cookie.fromSetCookieValue(header);
        incoming.add(Cookie(cookie.name, cookie.value));
      } on HttpException {
        continue;
      } on FormatException {
        continue;
      }
    }
    return incoming;
  }
}
