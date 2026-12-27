part of 'login_page_logic.dart';

extension _MacLogin on LoginPageLogic {
  bool _owns(AccountLogin login) => !isClosed && identical(login, _pendingLogin) && login.current;

  void _finishLogin(AccountLogin login, LoadingState result, {String? notice}) {
    if (isClosed || !identical(login, _pendingLogin)) {
      return;
    }
    final current = login.current;
    _pendingLogin = null;
    login.cancel();
    state.loginState = current ? result : LoadingState.idle;
    update([LoginPageLogic.loadingStateId]);
    if (current && notice != null) {
      toast(notice.tr);
    }
  }

  Future<void> _loginOnMac(LoginType type) async {
    if (_pendingLogin != null || isClosed) {
      return;
    }
    final name = state.userName;
    final password = state.password;
    final member = state.ipbMemberId;
    final hash = state.ipbPassHash;
    final access = state.igneous;
    final verify = state.cookieVerificationType;
    if (type == LoginType.password && (isEmptyOrNull(name) || isEmptyOrNull(password))) {
      toast('userNameOrPasswordMismatch'.tr);
      return;
    }
    if (type == LoginType.cookie && (isEmptyOrNull(member) || isEmptyOrNull(hash))) {
      toast('cookieIsBlack'.tr);
      return;
    }

    Get.focusScope?.unfocus();
    final login = _pendingLogin = AccountLogin(ehRequest);
    state.loginState = LoadingState.loading;
    update([LoginPageLogic.loadingStateId]);
    try {
      if (type == LoginType.password) {
        final result = await login.password(name!, password!);
        if (!_owns(login)) {
          _finishLogin(login, LoadingState.idle);
          return;
        }
        if (result['errorMsg'] case final String message) {
          _finishLogin(login, LoadingState.error);
          snack('loginFail'.tr, message.tr, isShort: true);
          return;
        }
        await _saveLogin(login, name, result['ipbMemberId'], result['ipbPassHash'], refresh: true);
        return;
      }
      if (type == LoginType.web) {
        await _openLoginBrowser(login);
        return;
      }

      final useEx = !const {null, '', 'null', 'mystery', 'deleted'}.contains(access);
      final cookies = [Cookie('ipb_member_id', member!), Cookie('ipb_pass_hash', hash!)];
      login.importCookies([...cookies, if (useEx) Cookie('igneous', access!)]);
      if (verify == CookieVerificationType.webview) {
        await _openLoginBrowser(login, cookies: cookies, useEx: useEx);
        return;
      }
      final id = int.parse(member);
      if (verify == CookieVerificationType.skip) {
        await _saveLogin(login, 'EHUser'.tr, id, hash, useEx: useEx);
        return;
      }
      final profile = await login.verify(id);
      if (profile == null) {
        if (_owns(login)) {
          snack('loginFail'.tr, 'invalidCookie'.tr);
        }
        _finishLogin(login, LoadingState.error);
        return;
      }
      await _saveLogin(login, profile['userName']!, id, hash, useEx: useEx,
          avatar: profile['avatarImgUrl'], nickname: profile['nickName']);
    } catch (error) {
      if (_owns(login)) {
        log.warning('Login request failed: ${error.runtimeType}');
        if (error is EHSiteException) {
          snack('loginFail'.tr, error.message);
        } else if (error is DioException) {
          snack('loginFail'.tr, error.errorMsg ?? '');
        } else {
          toast('loginFail'.tr);
        }
      }
      _finishLogin(login, LoadingState.error);
    }
  }

  Future<void> _saveLogin(AccountLogin login, String name, int member, String hash,
      {String? avatar, String? nickname, bool useEx = false, bool refresh = false, bool browser = false}) async {
    if (!_owns(login)) {
      _finishLogin(login, LoadingState.idle);
      return;
    }
    try {
      await login.save(name: name, member: member, hash: hash, avatar: avatar, nickname: nickname, useEx: useEx);
    } catch (error) {
      log.warning('Login was not saved: ${error.runtimeType}');
      _finishLogin(login, LoadingState.error, notice: error == PreferenceSaveFailure.sessionChanged ? 'favoriteSourceChanged' : 'saveFailed');
      return;
    }
    if (!_owns(login)) {
      _finishLogin(login, LoadingState.idle);
      return;
    }
    _finishLogin(login, LoadingState.success, notice: 'loginSuccess');
    if (refresh) {
      unawaited(_refreshLoginProfile(member));
    }
    if (browser) {
      untilRoute(currentRoute: Routes.webview,
          predicate: (route) => route.settings.name == Routes.settingAccount || route.settings.name == Routes.home);
    } else {
      backRoute(currentRoute: Routes.login);
    }
  }

  Future<void> _openLoginBrowser(AccountLogin login, {List<Cookie>? cookies, bool useEx = false}) async {
    if (cookies != null) {
      // Clear the verification browser only. The current application account
      // remains valid until the replacement is ready to commit.
      await WebViewCookieManager().clearCookies();
    }
    if (!_owns(login)) {
      _finishLogin(login, LoadingState.idle);
      return;
    }
    bool handling = false;
    Future<void> accept(String url, WebViewController controller) async {
      if (handling || !_owns(login) || (cookies != null && url != EHConsts.EForums)) {
        return;
      }
      handling = true;
      try {
        if (cookies == null) {
          final raw = (await controller.runJavaScriptReturningResult('document.cookie') as String).replaceAll('"', '');
          if (!CookieUtil.validateCookiesString(raw) || !_owns(login)) {
            return;
          }
          final parsed = CookieUtil.parse2Cookies(raw);
          login.importCookies(parsed);
          final member = int.parse(parsed.firstWhere((c) => c.name == 'ipb_member_id').value);
          final hash = parsed.firstWhere((c) => c.name == 'ipb_pass_hash').value;
          await _saveLogin(login, 'EHUser'.tr, member, hash, browser: true, refresh: true);
        } else {
          Future<String> text(String selector) async {
            final raw = await controller.runJavaScriptReturningResult("document.querySelector('$selector')?.innerText ?? \"\"") as String;
            try {
              return jsonDecode(raw) as String;
            } catch (_) {
              return raw;
            }
          }

          final guest = await text('#userlinksguest');
          if (guest.isNotEmpty && guest != 'null') {
            if (!_owns(login)) {
              return;
            }
            _finishLogin(login, LoadingState.error, notice: 'invalidCookie');
            backRoute(currentRoute: Routes.webview);
            return;
          }
          final name = await text('.home > b > a');
          if (name.isNotEmpty && name != 'null') {
            await _saveLogin(login, name, int.parse(cookies[0].value), cookies[1].value, useEx: useEx, browser: true);
          }
        }
      } catch (error) {
        log.warning('Login verification failed: ${error.runtimeType}');
        _finishLogin(login, LoadingState.error, notice: 'loginFail');
      } finally {
        handling = false;
      }
    }

    await toRoute(Routes.webview, arguments: {
      'title': 'login'.tr,
      'url': cookies == null ? EHConsts.ELogin : EHConsts.EForums,
      if (cookies == null) 'onPageStarted': accept,
      if (cookies != null) 'cookies': CookieUtil.parse2String(cookies),
      if (cookies != null) 'onPageFinished': accept,
    });
    _finishLogin(login, LoadingState.idle);
  }
}
