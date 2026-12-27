import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:retry/retry.dart';

import '../model/profile.dart';
import '../service/jh_service.dart';
import '../service/local_config_service.dart';
import '../service/log.dart';
import 'eh_setting.dart';

SiteSetting siteSetting = SiteSetting();

typedef SitePreferences = ({
  bool preferJapaneseTitle,
  List<Profile> profiles,
  FrontPageDisplayType frontPageDisplayType,
  bool isLargeThumbnail,
  int thumbnailRows,
});

// The settings listener and the profile list can outlive the selection
// that started a request, including while retry is sleeping.
Future<SitePreferences?> fetchSitePreferences(EHRequest client, bool Function() current) async {
  final result = await retry<SitePreferences?>(
    () async => current() ? client.requestSettingPage(EHSpiderParser.settingPage2SiteSetting) : null,
    retryIf: (error) => current() && error is DioException && !CancelToken.isCancel(error),
    maxAttempts: 3,
  );
  return current() ? result : null;
}

class SiteSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  static RxBool preferJapaneseTitle = true.obs;

  static Rx<FrontPageDisplayType> frontPageDisplayType = FrontPageDisplayType.compact.obs;

  static RxBool isLargeThumbnail = false.obs;
  static RxInt thumbnailRows = 4.obs;
  static RxInt thumbnailsCountPerPage = 40.obs;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([userSetting, ehSetting]);

  @override
  ConfigEnum get configEnum => ConfigEnum.siteSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    preferJapaneseTitle.value = map['preferJapaneseTitle'] ?? true;
    frontPageDisplayType.value = FrontPageDisplayType.values[map['frontPageDisplayType']];
    isLargeThumbnail.value = map['isLargeThumbnail'];
    thumbnailRows.value = map['thumbnailRows'];
    thumbnailsCountPerPage.value = map['thumbnailsCountPerPage'];
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'preferJapaneseTitle': preferJapaneseTitle.value,
      'frontPageDisplayType': frontPageDisplayType.value.index,
      'isLargeThumbnail': isLargeThumbnail.value,
      'thumbnailRows': thumbnailRows.value,
      'thumbnailsCountPerPage': thumbnailsCountPerPage.value,
    });
  }

  @override
  Future<void> doInitBean() async {
    /// listen to login and logout
    ever(userSetting.ipbMemberId, (v) {
      if (userSetting.hasLoggedIn()) {
        fetchDataFromEH();
      } else {
        preferJapaneseTitle.value = true;
        frontPageDisplayType.value = FrontPageDisplayType.compact;
        isLargeThumbnail.value = false;
        thumbnailRows.value = 4;
        thumbnailsCountPerPage.value = 40;
        if (!userSetting.siteAlreadyCleared) {
          super.clearBeanConfig().catchError((Object error) {
            log.warning('Could not clear site settings: ${error.runtimeType}');
            return false;
          });
        }
      }
    });

    ever(ehSetting.site, (_) {
      _refreshSettings(switching: Platform.isMacOS);
    });
  }

  @override
  Future<void> doAfterBeanReady() => fetchDataFromEH();

  Object? _refresh;

  // Only the menu opened by this site selection can take the listener's
  // in-flight read. The listener owns retries, independent of the widget.
  Future<SitePreferences?>? Function(CancelToken)? _switchRead;

  Future<SitePreferences?>? takeSwitchRead([CancelToken? menu]) {
    final take = _switchRead;
    _switchRead = null;
    return take?.call(menu ?? CancelToken());
  }

  Future<SitePreferences?> _readForSwitch(EHRequest client, bool Function() current, bool Function() sameSite) async {
    // A later explicit refresh supersedes this listener's write. An
    // already joined menu can still use the reply on the same site.
    final selected = client.captureSession();
    CancelToken? joined;
    final request = fetchSitePreferences(client, () => joined?.isCancelled == false ? sameSite() : current());
    Future<SitePreferences?>? take(CancelToken menu) {
      if (!current() || !selected() || !localConfigService.identityReady) {
        return null;
      }
      joined = menu;
      return request;
    }

    _switchRead = take;
    try {
      return await request;
    } finally {
      if (identical(_switchRead, take)) {
        _switchRead = null;
      }
    }
  }

  Future<void> fetchDataFromEH() => _refreshSettings(switching: false);

  Future<void> _refreshSettings({required bool switching}) async {
    final client = ehRequest;
    if (!userSetting.hasLoggedIn() || client.accountInvalid) {
      return;
    }
    final session = client.settingsReadSession;
    final refresh = _refresh = Object();
    bool sameSite() => identical(client, ehRequest) && userSetting.hasLoggedIn() &&
        !client.accountInvalid && session == client.settingsReadSession;
    bool current() => identical(_refresh, refresh) && sameSite();
    try {
      final settings = switching ? await _readForSwitch(client, current, sameSite) : await fetchSitePreferences(client, current);
      if (settings == null || !current()) {
        return;
      }
      final value = jsonEncode({
        'preferJapaneseTitle': settings.preferJapaneseTitle,
        'frontPageDisplayType': settings.frontPageDisplayType.index,
        'isLargeThumbnail': settings.isLargeThumbnail,
        'thumbnailRows': settings.thumbnailRows,
        'thumbnailsCountPerPage': settings.thumbnailRows * (settings.isLargeThumbnail ? 5 : 10),
      });
      if (Platform.isMacOS) {
        final saved = await client.saveSiteSettings(value, current);
        if (!current()) {
          return;
        }
        if (!saved) {
          log.warning('Site settings were not saved for the current session');
          return;
        }
        applyBeanConfig(value);
      } else {
        applyBeanConfig(value);
        await saveBeanConfig();
      }
    } catch (error) {
      if (current()) {
        log.warning('Could not refresh site settings: ${error.runtimeType}');
      }
    }
  }
}

enum FrontPageDisplayType {
  minimal,
  minimalPlus,
  compact,
  extended,
  thumbnail,
}
