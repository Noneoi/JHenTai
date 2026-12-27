import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:retry/retry.dart';

import '../exception/eh_site_exception.dart';
import '../network/favorite_popup.dart';
import '../service/jh_service.dart';
import '../utils/eh_spider_parser.dart';

FavoriteSetting favoriteSetting = FavoriteSetting();

class FavoriteSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  static List<String> _defaultNames() => List.generate(10, (index) => 'Favorite $index');
  static List<int> _unknownCounts() => List.filled(10, -1);

  RxList<String> favoriteTagNames = _defaultNames().obs;
  List<int> favoriteCounts = _unknownCounts();
  FavoriteSession? _managedSession;
  int _managedStatsVersion = 0;

  int get managedStatsVersion => _managedStatsVersion;

  bool get inited => favoriteTagNames[0] != 'Favorite 0' || favoriteCounts[0] != -1;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([userSetting, if (UIConfig.isMacOS) ehRequest]);

  @override
  ConfigEnum get configEnum => ConfigEnum.favoriteSetting;

  @override
  void applyBeanConfig(String configString) {
    // The legacy disk record has no account or site. Mac counts come from
    // the active session and are reset synchronously when it changes.
    if (UIConfig.isMacOS) {
      return;
    }
    Map map = jsonDecode(configString);

    favoriteTagNames.value = (jsonDecode(map['favoriteTagNames']) as List).cast<String>();
    favoriteCounts = (jsonDecode(map['favoriteCounts']) as List).cast<int>();
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'favoriteTagNames': jsonEncode(favoriteTagNames),
      'favoriteCounts': jsonEncode(favoriteCounts),
    });
  }

  @override
  Future<void> doInitBean() async {
    if (UIConfig.isMacOS) {
      ever(ehRequest.favoriteSessionRevision, (_) {
        _managedSession = null;
        _managedStatsVersion++;
        favoriteCounts = _unknownCounts();
        favoriteTagNames.value = _defaultNames();
        fetchDataFromEH();
      });
      return;
    }

    /// listen to login and logout
    ever(userSetting.ipbMemberId, (v) {
      if (userSetting.hasLoggedIn()) {
        fetchDataFromEH();
      } else {
        favoriteTagNames.value = _defaultNames();
        favoriteCounts = _unknownCounts();
        super.clearBeanConfig();
      }
    });
  }

  @override
  Future<void> doAfterBeanReady() => fetchDataFromEH();

  Future<void> fetchDataFromEH() async {
    if (UIConfig.isMacOS) {
      if (ehRequest.favoriteSession case final session?) {
        await ehRequest.favoriteWrites.refreshCounts(session);
      }
      return;
    }

    /// only refresh when logged in
    if (!userSetting.hasLoggedIn()) {
      return;
    }

    log.info('Fetch favorite setting from EH');
    try {
      await retry(
        () async {
          Map<String, List> map = await ehRequest.requestFavoritePage(EHSpiderParser.favoritePage2FavoriteTagsAndCounts);
          favoriteTagNames.value = map['favoriteTagNames'] as List<String>;
          favoriteCounts = map['favoriteCounts'] as List<int>;
        },
        retryIf: (e) => e is DioException,
        maxAttempts: 3,
      );
    } on DioException catch (e) {
      log.error('Fetch favorite setting from EH fail', e.errorMsg);
      return;
    } on EHSiteException catch (e) {
      log.error('Fetch favorite setting from EH fail', e.message);
      return;
    } catch (e) {
      log.error('Fetch favorite setting from EH fail', e.toString());
      return;
    }

    log.info('Fetch favorite setting from EH success');
    await saveBeanConfig();
  }

  /// Details may come from an older cache or a mirror. Only use names read for their source session.
  String? managedName(FavoriteSession source, int index) {
    final name = favoriteTagNames.elementAtOrNull(index);
    return _managedSession == source ? name : null;
  }

  void replaceManagedStats(FavoriteSession session, FavoriteStats stats) {
    _managedSession = session;
    _managedStatsVersion++;
    favoriteCounts = List.of(stats.counts);
    favoriteTagNames.value = List.of(stats.names);
  }

  void applyManagedChange(FavoriteSession session, int? previous, int? current) {
    if (_managedSession != session || previous == current) {
      return;
    }
    if (previous != null && favoriteCounts[previous] >= 0) {
      favoriteCounts[previous]--;
    }
    if (current != null && favoriteCounts[current] >= 0) {
      favoriteCounts[current]++;
    }
    favoriteTagNames.refresh();
  }

  void incrementFavByIndex(int? index) async {
    if (index == null || index < 0 || index >= favoriteTagNames.length) {
      return;
    }
    favoriteCounts[index]++;
    await saveBeanConfig();
  }

  void decrementFavByIndex(int? index) async {
    if (index == null || index < 0 || index >= favoriteTagNames.length) {
      return;
    }
    favoriteCounts[index]--;
    await saveBeanConfig();
  }
}
