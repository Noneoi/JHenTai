import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/service/log.dart';

import '../service/jh_service.dart';
import '../service/local_config_service.dart';

EHSetting ehSetting = EHSetting();

class EHSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  final RxString site = 'EH'.obs;
  RxBool redirect2Eh = true.obs;
  int _siteRevision = 0;
  int get siteRevision => _siteRevision;
  int _selection = 0;
  int get selection => _selection;
  Future<void> Function(String value, bool Function() current, void Function() publish)? commitSite;
  // Cookie login selects EX directly, without persisting the selection.
  // A restored or explicitly saved selection is never a login override.
  bool _loginSelection = false;
  bool get loginSelectedEx => _loginSelection && site.value == 'EX';

  EHSetting() {
    var previous = site.value;
    site.listen((selected) {
      if (selected != previous) {
        previous = selected;
        _siteRevision++;
        _loginSelection = selected == 'EX';
      }
    });
  }

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..add(userSetting);

  @override
  ConfigEnum get configEnum => ConfigEnum.EHSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    site.value = map['site'];
    _loginSelection = false;
    redirect2Eh.value = map['redirect2Eh'] ?? redirect2Eh.value;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'site': site.value,
      'redirect2Eh': redirect2Eh.value,
    });
  }

  @override
  Future<void> doInitBean() async {
    /// listen to logout
    ever(userSetting.ipbMemberId, (v) {
      if (!userSetting.hasLoggedIn()) {
        site.value = 'EH';
        if (!userSetting.siteAlreadyCleared) {
          clearBeanConfig();
        }
      }
    });
  }

  @override
  void doAfterBeanReady() {}

  Future<void> saveSite(String site) async {
    log.debug('saveSite:$site');
    void publish() {
      this.site.value = site;
      _loginSelection = false;
    }
    if (!Platform.isMacOS) {
      publish();
      await saveBeanConfig();
      return;
    }
    final next = ++_selection;
    final login = userSetting.loginSession;
    final revision = siteRevision;
    bool current() => next == _selection && login == userSetting.loginSession && revision == siteRevision;
    final configs = localConfigService;
    final commit = commitSite;
    // The redirect switch shares this row. Let a submitted preference
    // publish before taking the snapshot for the subsequent site choice.
    await configs.withConfigEdit(configEnum, () async {
      if (!current() || !identical(configs, localConfigService)) {
        throw PreferenceSaveFailure.sessionChanged;
      }
      final value = jsonEncode({'site': site, 'redirect2Eh': redirect2Eh.value});
      if (commit != null) {
        await commit(value, current, publish);
      } else {
        await configs.write(configKey: configEnum, value: value);
        if (current()) {
          publish();
        }
      }
    });
  }

  Future<void> saveRedirect2Eh(bool redirect2Eh) {
    log.debug('saveRedirect2Eh:$redirect2Eh');
    return savePreference({'redirect2Eh': redirect2Eh, if (loginSelectedEx) 'site': 'EX'}, () {
      _loginSelection = false;
      this.redirect2Eh.value = redirect2Eh;
    });
  }
}
