part of 'eh_request.dart';

/// One interactive login. Verification and response cookies stay private
/// until both the profile and the jar have been committed.
final class AccountLogin {
  AccountLogin(this.client)
      : _user = userSetting,
        _settings = ehSetting,
        _origin = client.captureSession() {
    client._loginAttempt = _id;
  }

  final EHRequest client;
  final UserSetting _user;
  final EHSetting _settings;
  final SessionGuard _origin;
  final _id = Object();
  final _cookies = LoginCookies();
  SessionGuard? _committed;

  bool get current => identical(client._loginAttempt, _id) && identical(userSetting, _user) &&
      identical(ehSetting, _settings) && (_committed ?? _origin)();

  void cancel() {
    _cookies.values.clear();
    if (identical(client._loginAttempt, _id)) {
      client._loginAttempt = null;
    }
  }

  void _check() {
    if (!current || _committed != null) {
      throw PreferenceSaveFailure.sessionChanged;
    }
  }

  Map<String, dynamic> get _extra => {
        EHCookieManager.loginKey: _cookies,
        EHCookieManager.sessionGuardKey: () => current,
        RanklistHttpAdapter.externalDetailGuardExtraKey: () => current,
      };

  Future<Map<String, dynamic>> password(String name, String password) {
    _check();
    if (client._accountCookies == null) {
      return client.requestLogin(name, password, EHSpiderParser.loginPage2UserInfoOrErrorMsg);
    }
    return client._postLogin(name, password, EHSpiderParser.loginPage2UserInfoOrErrorMsg, _extra);
  }

  void importCookies(List<Cookie> cookies) {
    _check();
    _cookies.accept(List.of(cookies));
  }

  Future<Map<String, String?>?> verify(int member) async {
    _check();
    await client._getWithErrorHandler(EHConsts.EHome, options: Options(extra: _extra));
    _check();
    return client._forum(member, EHSpiderParser.profilePage2UserInfo, options: Options(extra: _extra));
  }

  Future<void> save({
    required String name,
    required int member,
    required String hash,
    String? avatar,
    String? nickname,
    bool useEx = false,
  }) {
    _check();
    final jar = List.of(_cookies.values);
    final manager = client._accountCookies;
    if (manager != null) {
      // A verification response can itself reject or rotate credentials.
      final ids = jar.where((c) => c.name == 'ipb_member_id');
      final keys = jar.where((c) => c.name == 'ipb_pass_hash');
      if (member <= 0 || ids.length != 1 || int.tryParse(ids.single.value) != member ||
          keys.length != 1 || hash.isEmpty || hash == '0' || keys.single.value != hash) {
        throw PreferenceSaveFailure.sessionChanged;
      }
    }
    if (useEx) {
      jar.removeWhere((c) => c.name == 'sp');
    }
    return _user.saveUserInfo(
      userName: name,
      ipbMemberId: member,
      ipbPassHash: hash,
      avatarImgUrl: avatar,
      nickName: nickname,
      commit: (value, write, publish) async {
        void apply() {
          manager?.publish(jar);
          if (useEx) {
            _settings.site.value = 'EX';
          }
          publish();
          _committed = client.captureSession();
        }

        if (manager == null) {
          await write();
          _check();
          apply();
          return;
        }
        await client._commitIdentity(() => current, () => {
          ConfigEnum.ehCookie: EHCookieManager.encode(jar),
          ConfigEnum.userSetting: value,
        }, (saved) {
          final profile = jsonDecode(saved[ConfigEnum.userSetting]!) as Map;
          _user.defaultFavoriteIndex.value = profile['defaultFavoriteIndex'];
          _user.defaultTagSetNo.value = profile['defaultTagSetNo'];
          apply();
        });
      },
    );
  }
}

extension _IdentityWrites on EHRequest {
  Future<void> _commitProfile(Cookie profile) {
    final session = captureSession();
    final manager = _cookieManager;
    final previous = manager.cookies.where((c) => c.name == 'sp');
    if (previous.length == 1 && previous.single.value == profile.value) {
      return Future.value();
    }
    late List<Cookie> next;
    return _commitIdentity(session, () {
      next = [...manager.cookies.where((c) => c.name != 'sp'), profile];
      return {ConfigEnum.ehCookie: EHCookieManager.encode(next)};
    }, (_) {
      _profileRevision++;
      manager.publish(next);
    });
  }

  Future<void> _commitLogout() {
    return _commitIdentity(captureSession(), () => {
      ConfigEnum.ehCookie: null,
      ConfigEnum.userSetting: null,
      ConfigEnum.EHSetting: null,
    }, (_) {
      _loginAttempt = null;
      _cookieManager.publish([Cookie('nw', '1'), Cookie('datatags', '1')]);
      // The site listener is synchronous. It must see the signed-out
      // user even on the first assignment of EH to a default EH site.
      userSetting.publishLogout();
      if (ehSetting.site.value != 'EH') {
        ehSetting.site.value = 'EH';
      }
    }, cleanup: true);
  }

  Future<void> _commitSite(String value, SessionGuard selected, void Function() publish) {
    final session = captureSession();
    final manager = _cookieManager;
    late List<Cookie> next;
    return _commitIdentity(() => session() && selected(), () {
      next = manager.cookies.where((c) => c.name != 'sp').toList();
      return {
        ConfigEnum.EHSetting: value,
        if (next.length != manager.cookies.length) ConfigEnum.ehCookie: EHCookieManager.encode(next),
      };
    }, (_) {
      manager.publish(next);
      publish();
    }, cleanup: jsonDecode(value)['site'] == 'EH');
  }

  // Join the jar queue before opening the short transaction. No network
  // or other queued operation may be awaited from inside the transaction.
  Future<void> _commitIdentity(SessionGuard current, Map<ConfigEnum, String?> Function() changes,
      void Function(Map<ConfigEnum, String?> saved) publish, {bool cleanup = false}) {
    final configs = _cookieManager.localConfigService;
    final db = appDb;
    final pages = _pages;
    final owner = imagePageSession;
    bool active() => identical(ehRequest, this) && imagePageSession == owner && identical(db, appDb) &&
        identical(configs, localConfigService) && configs.usesDatabase(db) && (pages == null || pages.active);
    bool valid() => current() && active();

    return configs.withConfigEdit(ConfigEnum.ehCookie, () async {
      if (!valid()) {
        throw PreferenceSaveFailure.sessionChanged;
      }
      pages?._select(owner);
      final scope = pages?._scope;
      final lease = await pages?._pending;
      if (pages?._lost == true || scope?.displaced == true) {
        throw PreferenceSaveFailure.sessionChanged;
      }
      final patch = changes();
      final saved = await ImagePageScope.changeIdentity(db, patch, valid,
          scope: scope, lease: lease, matches: cleanup && lease == null && scope?.hasObservation == false ? pages?._canCleanUp : pages?._sameLogin);
      // After COMMIT the caller can have closed. Publish the durable state
      // for this client, but never roll it back over a later local identity.
      if (!saved || !active()) {
        throw PreferenceSaveFailure.sessionChanged;
      }
      _imagePageOwner = Object();
      _publishingSite = true;
      try {
        publish(patch);
      } finally {
        _publishingSite = false;
      }
    });
  }
}
