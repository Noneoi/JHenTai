import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/log.dart';

import '../service/jh_service.dart';
import '../service/local_config_service.dart';
import '../utils/toast_util.dart';

UserSetting userSetting = UserSetting();

extension AccountPreferences on JHLifeCircleBeanWithConfigStorage {
  Future<void> savePreference(Map<String, Object?> changes, void Function() apply) {
    final save = localConfigService.preservePagePreferences;
    if (save == null) {
      apply();
      return saveBeanConfig();
    }
    final result = save(configEnum, changes, apply);
    // The settings switch and the "remember" actions do not await the
    // write. Observe failures without hiding them from callers that do.
    unawaited(result.catchError((Object error) {
      final cancelled = error == PreferenceSaveFailure.sessionChanged;
      log.warning(cancelled ? 'Account preference superseded' : 'Account preference was not saved');
      if (Get.context?.mounted == true) {
        final profile = !cancelled && changes.containsKey('nickName');
        toast((cancelled ? 'favoriteSourceChanged' : 'saveFailed').tr, isShort: !profile, detail: profile ? 'loginProfileNotSaved'.tr : null);
      }
    }));
    return result;
  }
}

class UserSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  // Explicit login can save exactly the previous values without notifying Rx.
  Object _loginSession = Object();
  Object get loginSession => _loginSession;

  // saveBeanConfig takes its serialized snapshot synchronously. Keep the
  // proposed account private, including while the database is waiting.
  String? _savingLogin;

  RxnString userName = RxnString();
  RxnInt ipbMemberId = RxnInt();
  RxnString ipbPassHash = RxnString();
  RxnString avatarImgUrl = RxnString();
  RxnString nickName = RxnString();
  RxnInt defaultFavoriteIndex = RxnInt();
  RxnInt defaultTagSetNo = RxnInt();

  bool hasLoggedIn() => ipbMemberId.value != null;

  @override
  ConfigEnum get configEnum => ConfigEnum.userSetting;

  @override
  void applyBeanConfig(String configString) {
    _loginSession = Object();
    Map map = jsonDecode(configString);

    userName = RxnString(map['userName']);
    ipbMemberId = RxnInt(map['ipbMemberId']);
    ipbPassHash = RxnString(map['ipbPassHash']);
    avatarImgUrl = RxnString(map['avatarImgUrl']);
    nickName = RxnString(map['nickName']);
    defaultFavoriteIndex = RxnInt(map['defaultFavoriteIndex']);
    defaultTagSetNo = RxnInt(map['defaultTagSetNo']);
  }

  @override
  String toConfigString() {
    return _savingLogin ?? jsonEncode({
      'userName': userName.value,
      'ipbMemberId': ipbMemberId.value,
      'ipbPassHash': ipbPassHash.value,
      'avatarImgUrl': avatarImgUrl.value,
      'nickName': nickName.value,
      'defaultFavoriteIndex': defaultFavoriteIndex.value,
      'defaultTagSetNo': defaultTagSetNo.value,
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {}

  Future<void> saveUserInfo({
    required String userName,
    required int ipbMemberId,
    required String ipbPassHash,
    String? avatarImgUrl,
    String? nickName,
    Future<void> Function(String value, Future<void> Function() write, void Function() publish)? commit,
  }) async {
    log.debug('Save user information');
    void publish() {
      _loginSession = Object();
      this.userName.value = userName;
      this.ipbPassHash.value = ipbPassHash;
      this.ipbMemberId.value = ipbMemberId;
      this.avatarImgUrl.value = avatarImgUrl;
      this.nickName.value = nickName;
    }

    if (!Platform.isMacOS) {
      publish();
      await saveBeanConfig();
      return;
    }
    final value = jsonEncode({
      'userName': userName,
      'ipbMemberId': ipbMemberId,
      'ipbPassHash': ipbPassHash,
      'avatarImgUrl': avatarImgUrl,
      'nickName': nickName,
      'defaultFavoriteIndex': defaultFavoriteIndex.value,
      'defaultTagSetNo': defaultTagSetNo.value,
    });
    Future<void> write() {
      _savingLogin = value;
      try {
        return saveBeanConfig();
      } finally {
        _savingLogin = null;
      }
    }

    if (commit != null) {
      await commit(value, write, publish);
      return;
    }
    final attempt = _loginSession = Object();
    await write();
    if (identical(_loginSession, attempt)) {
      publish();
    }
  }

  Future<void> saveUserNameAndAvatarAndNickName({
    required String userName,
    String? avatarImgUrl,
    required String nickName,
  }) {
    log.debug('Update account profile');
    return savePreference({'userName': userName, 'avatarImgUrl': avatarImgUrl, 'nickName': nickName}, () {
      this.userName.value = userName;
      this.avatarImgUrl.value = avatarImgUrl;
      this.nickName.value = nickName;
    });
  }

  Future<void> saveDefaultFavoriteIndex(int? index) {
    log.debug('saveDefaultFavoriteIndex: $index');
    return savePreference({'defaultFavoriteIndex': index}, () => defaultFavoriteIndex.value = index);
  }

  Future<void> saveDefaultTagSetNo(int? number) {
    log.debug('saveDefaultTagSet: $number');
    return savePreference({'defaultTagSetNo': number}, () => defaultTagSetNo.value = number);
  }

  @override
  Future<bool> clearBeanConfig() async {
    _loginSession = Object();
    final success = await super.clearBeanConfig();
    _clearProfile();
    return success;
  }

  bool _publishedLogout = false;
  bool get siteAlreadyCleared => _publishedLogout;

  // The client has already cleared the account and site settings atomically.
  void publishLogout() {
    _loginSession = Object();
    _publishedLogout = true;
    try {
      _clearProfile();
    } finally {
      _publishedLogout = false;
    }
  }

  void _clearProfile() {
    ipbMemberId.value = null;
    userName.value = null;
    ipbPassHash.value = null;
    avatarImgUrl.value = null;
    nickName.value = null;
    defaultFavoriteIndex.value = null;
    defaultTagSetNo.value = null;
  }
}
