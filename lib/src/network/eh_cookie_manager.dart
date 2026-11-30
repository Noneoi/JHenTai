import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../enum/config_enum.dart';
import '../service/local_config_service.dart';
import '../setting/network_setting.dart';
import '../utils/cookie_util.dart';

class EHCookieManager extends Interceptor {
  static const anonymousRequestExtraKey = 'ehAnonymousRequest';
  static const preserveCookieJarExtraKey = 'ehPreserveCookieJar';
  final LocalConfigService localConfigService;
  final void Function() onAccountChanged;
  final void Function(bool accountChanged) onFavoriteSessionChanged;

  List<Cookie> cookies = [Cookie('nw', '1'), Cookie('datatags', '1')];

  EHCookieManager(this.localConfigService, {required this.onAccountChanged, required this.onFavoriteSessionChanged});

  (String?, String?) get _account => (
        cookies.where((cookie) => cookie.name == 'ipb_member_id').firstOrNull?.value,
        cookies.where((cookie) => cookie.name == 'ipb_pass_hash').firstOrNull?.value,
      );

  String? get _exAccess => cookies.where((cookie) => cookie.name == 'igneous').firstOrNull?.value;

  bool matchesAccount(int? memberId, String? passHash) {
    final (cookieId, cookieHash) = _account;
    return memberId != null && memberId > 0 &&
        passHash != null && passHash.isNotEmpty && passHash != '0' &&
        int.tryParse(cookieId ?? '') == memberId && passHash == cookieHash;
  }

  void _notifySessionChange((String?, String?) previousAccount, String? previousExAccess) {
    final changedAccount = _account != previousAccount;
    if (changedAccount) {
      onAccountChanged();
    }
    if (changedAccount || _exAccess != previousExAccess) {
      onFavoriteSessionChanged(changedAccount);
    }
  }

  Future<void> initCookies() async {
    String? string = await localConfigService.read(configKey: ConfigEnum.ehCookie);
    if (string != null) {
      List list = jsonDecode(string);
      cookies.addAll(list.cast<String>().map(Cookie.fromSetCookieValue).toList());
    }
  }

  Future<void> replaceCookies(List<Cookie> cookies) async {
    final previousAccount = _account;
    final previousExAccess = _exAccess;
    this.cookies.removeWhere((cookie) => cookies.any((c) => c.name == cookie.name));
    this.cookies.addAll(cookies);
    _notifySessionChange(previousAccount, previousExAccess);

    List<Cookie> storeCookies = List.from(this.cookies)..removeWhere((cookie) => cookie.name == 'nw' || cookie.name == 'datatags');
    await localConfigService.write(configKey: ConfigEnum.ehCookie, value: jsonEncode(storeCookies.map((cookie) => cookie.toString()).toList()));
  }

  Future<void> removeCookies(List<String> cookieNames) async {
    final previousAccount = _account;
    final previousExAccess = _exAccess;
    cookies.removeWhere((cookie) => cookieNames.any((name) => cookie.name == name));
    _notifySessionChange(previousAccount, previousExAccess);

    List<Cookie> storeCookies = List.from(cookies)..removeWhere((cookie) => cookie.name == 'nw' || cookie.name == 'datatags');
    await localConfigService.write(configKey: ConfigEnum.ehCookie, value: jsonEncode(storeCookies.map((cookie) => cookie.toString()).toList()));
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    try {
      if (options.extra[anonymousRequestExtraKey] == true) {
        options.headers.removeWhere((key, _) =>
            key.toLowerCase() == HttpHeaders.cookieHeader || key.toLowerCase() == HttpHeaders.authorizationHeader);
      } else if (networkSetting.allHostAndIPs.contains(options.uri.host)) {
        options.headers[HttpHeaders.cookieHeader] = CookieUtil.parse2String(cookies);
      }
      handler.next(options);
    } on Exception catch (e, stackTrace) {
      var err = DioException(requestOptions: options, error: e, stackTrace: stackTrace);
      handler.reject(err, true);
    }
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    try {
      if (response.requestOptions.extra[anonymousRequestExtraKey] != true && response.requestOptions.extra[preserveCookieJarExtraKey] != true) {
        _saveEHCookies(response);
      }
      handler.next(response);
    } on Exception catch (e, s) {
      final err = DioException(requestOptions: response.requestOptions, error: e, stackTrace: s);
      return handler.reject(err, true);
    }
  }

  Future<void> storeEHCookies(List<Cookie> cookies) async {
    /// https://github.com/Ehviewer-Overhauled/Ehviewer/issues/873
    cookies.removeWhere((cookie) => cookie.name == '__utmp');
    cookies.removeWhere((cookie) => cookie.name == 'igneous' && cookie.value == 'mystery');
    await replaceCookies(cookies);
  }

  Future<bool> removeAllCookies({required bool clearImmediately}) async {
    final deletion = localConfigService.delete(configKey: ConfigEnum.ehCookie);
    if (!clearImmediately) {
      await deletion;
    }
    final previousAccount = _account;
    final previousExAccess = _exAccess;
    cookies = [Cookie('nw', '1'), Cookie('datatags', '1')];
    _notifySessionChange(previousAccount, previousExAccess);
    return deletion;
  }

  Future<void> _saveEHCookies(Response response) async {
    List<String>? cookieStrs = response.headers[HttpHeaders.setCookieHeader];
    if (cookieStrs == null) {
      return;
    }

    if (networkSetting.allHostAndIPs.contains(response.requestOptions.uri.host)) {
      List<Cookie> cookies = cookieStrs.map(Cookie.fromSetCookieValue).map((cookie) => Cookie(cookie.name, cookie.value)).toList();
      await storeEHCookies(cookies);
    }
  }
}
