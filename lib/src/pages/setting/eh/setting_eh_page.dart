import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/cookie_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:retry/retry.dart';
import 'package:url_launcher/url_launcher_string.dart';

import 'dart:io';
import '../../../exception/eh_site_exception.dart';
import '../../../setting/eh_setting.dart';
import '../../../service/log.dart';
import '../../../service/local_config_service.dart';
import '../../../utils/route_util.dart';
import '../../../utils/snack_util.dart';
import '../../../utils/toast_util.dart';

import '../../../model/profile.dart';

class SettingEHPage extends StatefulWidget {
  const SettingEHPage({Key? key}) : super(key: key);

  @override
  State<SettingEHPage> createState() => _SettingEHPageState();
}

class _SettingEHPageState extends State<SettingEHPage> with SafeSetStateMixin {
  bool isDonator = false;
  int? currentConsumption;
  int? totalLimit;
  int? resetCost;

  LoadingState imageLimitLoadingState = LoadingState.idle;
  LoadingState resetLimitLoadingState = LoadingState.idle;

  String credit = '';
  String gp = '';
  String hath = '';
  LoadingState assetsLoadingState = LoadingState.idle;

  List<Profile> profiles = [];
  Object? _profileSource;
  Future<void>? _profileWrite;
  CancelToken? _menuDemand;
  LoadingState profileLoadingState = LoadingState.idle;

  @override
  void initState() {
    super.initState();
    fetchDataFromHomePage();
    _loadProfile();
    getAssets();
  }

  @override
  void dispose() {
    // Only withdraw this consumer. The site listener can still need its retries.
    _menuDemand?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!userSetting.hasLoggedIn()) {
      return const SizedBox();
    }
    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text('ehSetting'.tr)),
      body: Obx(
        () => ListView(
          padding: const EdgeInsets.only(top: 16),
          children: [
            _buildSiteSegmentControl(),
            _buildRedirect2EH(),
            _buildProfile(),
            _buildSiteSetting(),
            _buildImageLimit(),
            _buildAssets(),
            _buildMyTags(),
          ],
        ).withListTileTheme(context),
      ),
    );
  }

  Widget _buildSiteSegmentControl() {
    return ListTile(
      title: Text('site'.tr),
      onTap: () => _chooseSite(ehSetting.site.value == 'EH' ? 'EX' : 'EH'),
      trailing: CupertinoSlidingSegmentedControl<String>(
        groupValue: ehSetting.site.value,
        children: const {
          'EH': Text('E-Hentai'),
          'EX': Text('EXHentai'),
        },
        onValueChanged: (value) => _chooseSite(value ?? 'EH', refresh: true),
      ),
    );
  }

  Future<void> _chooseSite(String value, {bool refresh = false}) async {
    if (!Platform.isMacOS) {
      ehSetting.saveSite(value);
      if (refresh) {
        _loadProfile();
      }
      return;
    }
    final settings = ehSetting;
    final login = userSetting.loginSession;
    final switching = settings.site.value != value;
    final save = settings.saveSite(value);
    final selection = settings.selection;
    bool current() => mounted && identical(settings, ehSetting) && selection == settings.selection && login == userSetting.loginSession;
    try {
      await save;
    } catch (error) {
      if (current()) {
        log.warning('Site selection was not saved: ${error.runtimeType}');
        toast((error == PreferenceSaveFailure.sessionChanged ? 'favoriteSourceChanged' : 'saveFailed').tr);
      }
      return;
    }
    if (refresh && current() && settings.site.value == value) {
      await _loadProfile(switching: switching);
    }
  }

  Widget _buildRedirect2EH() {
    if (ehSetting.site.value == 'EH') {
      return const SizedBox();
    }

    return SwitchListTile(
      title: Text('redirect2Eh'.tr),
      subtitle: Text('redirect2EhHint'.tr),
      value: ehSetting.redirect2Eh.value,
      onChanged: ehSetting.saveRedirect2Eh,
    ).fadeIn();
  }

  Widget _buildProfile() {
    final current = _profileSource == ehRequest.siteSession;
    return ListTile(
      title: Text('profileSetting'.tr),
      subtitle: Text('resetIfSwitchSite'.tr),
      onTap: _loadProfile,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LoadingStateIndicator(
            useCupertinoIndicator: true,
            loadingState: current ? profileLoadingState : LoadingState.idle,
            indicatorRadius: 10,
            idleWidgetBuilder: () => const SizedBox(),
            errorWidgetSameWithIdle: true,
            successWidgetBuilder: () {
              int number = profiles.firstWhere((p) => p.selected).number;
              final options = profiles;
              final source = _profileSource;
              return DropdownButton<int>(
                value: number,
                elevation: 4,
                alignment: AlignmentDirectional.centerEnd,
                onChanged: (value) {
                  if (!Platform.isMacOS) {
                    ehRequest.storeEHCookies([Cookie('sp', value?.toString() ?? '1')]);
                    _showProfile(value);
                  } else if (value != null && (number != value || _profileWrite != null) &&
                      source == ehRequest.siteSession && identical(options, profiles)) {
                    _queueProfile(value, options);
                  }
                },
                items: profiles.map((p) => DropdownMenuItem(child: Text(p.name), value: p.number)).toList(),
              );
            },
          ).marginOnly(right: 4),
          const Icon(Icons.keyboard_arrow_right),
        ],
      ),
    );
  }

  void _showProfile(int? selected) {
    setStateSafely(() {
      for (final profile in profiles) {
        profile.selected = profile.number == selected;
      }
    });
  }

  // A successful sp edit changes the image session. Start the next write
  // only after that publication, still bound to the original list and site.
  void _queueProfile(int selected, List<Profile> options) {
    final client = ehRequest;
    final source = client.siteSession;
    final selection = ehSetting.selection;
    bool current() => mounted && source == ehRequest.siteSession && selection == ehSetting.selection && identical(profiles, options);
    final previous = _profileWrite;
    Future<void> save() async {
      if (previous != null) {
        await previous;
      }
      if (!current() || options.any((p) => p.number == selected && p.selected)) {
        return;
      }
      try {
        await client.storeEHCookies([Cookie('sp', '$selected')]);
        if (current()) {
          _showProfile(selected);
        }
      } catch (error) {
        if (current()) {
          log.warning('Profile selection was not saved: ${error.runtimeType}');
          toast((error == PreferenceSaveFailure.sessionChanged ? 'favoriteSourceChanged' : 'saveFailed').tr);
        }
      }
    }

    final pending = _profileWrite = save();
    pending.whenComplete(() {
      if (identical(_profileWrite, pending)) {
        _profileWrite = null;
      }
    });
  }

  Widget _buildSiteSetting() {
    return ListTile(
      title: Text('siteSetting'.tr),
      subtitle: Text('siteSettingHint'.tr),
      trailing: const Icon(Icons.keyboard_arrow_right),
      onTap: () async {
        if (GetPlatform.isDesktop) {
          launchUrlString(EHConsts.EUconfig);
          return;
        }

        await toRoute(
          Routes.webview,
          arguments: {
            'title': 'siteSetting'.tr,
            'url': EHConsts.EUconfig,
            'cookies': CookieUtil.parse2String(ehRequest.cookies),
          },
        );

        siteSetting.fetchDataFromEH();
      },
    );
  }

  Widget _buildImageLimit() {
    return GestureDetector(
      onLongPress: resetLimit,
      child: ListTile(
        title: Text('imageLimits'.tr),
        subtitle: LoadingStateIndicator(
          loadingState: imageLimitLoadingState,
          loadingWidgetBuilder: () => const Text(''),
          idleWidgetBuilder: () => const Text(''),
          errorWidgetSameWithIdle: true,
          successWidgetBuilder: () => isDonator ? Text('${'resetCost'.tr} $resetCost GP').fadeIn() : Text('isNotDonator'.tr),
        ),
        onTap: fetchDataFromHomePage,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LoadingStateIndicator(
              useCupertinoIndicator: true,
              loadingState: imageLimitLoadingState,
              indicatorRadius: 10,
              idleWidgetBuilder: () => const SizedBox(),
              errorWidgetSameWithIdle: true,
              successWidgetBuilder: () => isDonator ? Text('$currentConsumption / $totalLimit').fadeIn() : const Text(''),
            ).marginOnly(right: 4),
            const Icon(Icons.keyboard_arrow_right),
          ],
        ),
      ),
    );
  }

  Widget _buildAssets() {
    return ListTile(
      title: Text('assets'.tr),
      subtitle: LoadingStateIndicator(
        loadingState: assetsLoadingState,
        loadingWidgetBuilder: () => const Text(''),
        idleWidgetBuilder: () => const Text(''),
        errorWidgetSameWithIdle: true,
        successWidgetBuilder: () => Text('GP: $gp    Credits: $credit    Hath: $hath').fadeIn(),
      ),
      onTap: getAssets,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LoadingStateIndicator(
            useCupertinoIndicator: true,
            loadingState: assetsLoadingState,
            indicatorRadius: 10,
            idleWidgetBuilder: () => const SizedBox(),
            errorWidgetSameWithIdle: true,
          ).marginOnly(right: 4),
          const Icon(Icons.keyboard_arrow_right),
        ],
      ),
    );
  }

  Widget _buildMyTags() {
    return ListTile(
      title: Text('myTags'.tr),
      subtitle: Text('myTagsHint'.tr),
      trailing: const Icon(Icons.keyboard_arrow_right),
      onTap: () => toRoute(Routes.tagSets),
    );
  }

  Future<void> fetchDataFromHomePage() async {
    if (imageLimitLoadingState == LoadingState.loading) {
      return;
    }
    if (!userSetting.hasLoggedIn()) {
      return;
    }

    log.debug('Fetch image quota');

    setStateSafely(() {
      imageLimitLoadingState = LoadingState.loading;
    });

    ({bool isDonator, int? currentConsumption, int? totalLimit, int? resetCost}) result;
    try {
      result = await retry(
        () async {
          return ehRequest.requestHomePage(parser: EHSpiderParser.homePage2ImageLimit);
        },
        retryIf: (e) => e is DioException,
        maxAttempts: 3,
      );
    } on DioException catch (e) {
      log.error('Fetch image quota failed', e.errorMsg);
      snack('fetchImageQuotaFailed'.tr, e.errorMsg ?? '', isShort: false);
      setStateSafely(() {
        imageLimitLoadingState = LoadingState.error;
      });
      return;
    } on EHSiteException catch (e) {
      log.error('Fetch image quota failed', e.message);
      snack('fetchImageQuotaFailed'.tr, e.message, isShort: false);
      setStateSafely(() {
        imageLimitLoadingState = LoadingState.error;
      });
      return;
    } catch (e) {
      log.error('Fetch image quota failed', e);
      snack('fetchImageQuotaFailed'.tr, e.toString(), isShort: false);
      setStateSafely(() {
        imageLimitLoadingState = LoadingState.error;
      });
      return;
    }

    log.debug('Fetch image quota success');

    setStateSafely(() {
      isDonator = result.isDonator;
      currentConsumption = result.currentConsumption;
      totalLimit = result.totalLimit;
      resetCost = result.resetCost;
      imageLimitLoadingState = LoadingState.success;
    });
  }

  Future<void> getAssets() async {
    if (assetsLoadingState == LoadingState.loading) {
      return;
    }

    setStateSafely(() {
      assetsLoadingState = LoadingState.loading;
    });

    log.debug('Get eh assets from exchange page');

    // Start both requests concurrently
    Future<Map<String, String>> gpCreditFuture = ehRequest.requestExchangePage(parser: EHSpiderParser.exchangePage2Assets);
    Future<String?> hathFuture = ehRequest.requestHathPage(parser: EHSpiderParser.hathPage2Hath);

    Map<String, String>? assets;
    try {
      assets = await gpCreditFuture;
    } on DioException catch (e) {
      log.error('Get eh assets failed', e.errorMsg);
    } on EHSiteException catch (e) {
      log.error('Get eh assets failed', e.message);
    } catch (e) {
      log.error('Get eh assets failed', e);
    }

    setStateSafely(() {
      gp = assets?['gp'] ?? '-1';
      credit = assets?['credit'] ?? '-1';
    });

    String? h;
    try {
      h = await hathFuture;
    } on DioException catch (e) {
      log.error('Get hath failed', e.errorMsg);
    } on EHSiteException catch (e) {
      log.error('Get hath failed', e.message);
    } catch (e) {
      log.error('Get hath failed', e);
    }

    setStateSafely(() {
      hath = h ?? '-1';
    });

    setStateSafely(() {
      assetsLoadingState = LoadingState.success;
    });
  }

  Future<void> _loadProfile({bool switching = false}) async {
    final client = ehRequest;
    final source = client.siteSession;
    if (client.accountInvalid || (profileLoadingState == LoadingState.loading && _profileSource == source)) {
      return;
    }

    final refreshing = Platform.isMacOS && _profileSource == source;
    setStateSafely(() {
      _profileSource = source;
      if (!refreshing) {
        profiles = [];
      }
      profileLoadingState = LoadingState.loading;
    });

    bool sameMenu() => mounted && _profileSource == source && ehRequest.siteSession == source && !client.accountInvalid;
    // Keep the list until all choices made on it have published or failed.
    // A late callback from the last painted menu can still submit a choice.
    while (refreshing && _profileWrite != null) {
      await _profileWrite;
      if (!sameMenu()) {
        return;
      }
    }
    final reading = client.settingsReadSession;
    bool current() => sameMenu() && (!refreshing || _profileWrite == null) && reading == client.settingsReadSession;
    try {
      final pending = switching ? siteSetting.takeSwitchRead(_menuDemand ??= CancelToken()) : null;
      final settings = await (pending ?? fetchSitePreferences(client, current));
      if (!current() || settings == null) {
        return;
      }
      final options = settings.profiles;
      if (!options.any((p) => p.selected)) {
        throw const FormatException('No selected site profile');
      }
      setStateSafely(() {
        profiles = options;
        profileLoadingState = LoadingState.success;
      });
    } catch (error) {
      if (!current()) {
        return;
      }
      log.warning('Load profile failed: ${error.runtimeType}');
      if (error is DioException || error is EHSiteException) {
        snack('loadProfileFailed'.tr, error is DioException ? error.errorMsg ?? '' : (error as EHSiteException).message, isShort: false);
      }
      setStateSafely(() => profileLoadingState = LoadingState.error);
    } finally {
      if (sameMenu() && profileLoadingState == LoadingState.loading) {
        setStateSafely(() => profileLoadingState = profiles.isEmpty ? LoadingState.idle : LoadingState.success);
      }
    }
  }

  Future<void> resetLimit() async {
    if (resetLimitLoadingState == LoadingState.loading) {
      return;
    }

    setStateSafely(() {
      resetLimitLoadingState = LoadingState.loading;
    });

    try {
      await ehRequest.requestResetImageLimit();
    } on DioException catch (e) {
      log.error('Reset image quota failed', e.errorMsg);
      snack('Reset image quota failed'.tr, e.errorMsg ?? '', isShort: false);
      setStateSafely(() {
        resetLimitLoadingState = LoadingState.error;
      });
      return;
    } on EHSiteException catch (e) {
      log.error('Reset image quota failed', e.message);
      snack('Reset image quota failed'.tr, e.message, isShort: false);
      setStateSafely(() {
        resetLimitLoadingState = LoadingState.error;
      });
      return;
    }

    setStateSafely(() {
      resetLimitLoadingState = LoadingState.success;
    });

    fetchDataFromHomePage();
    getAssets();
  }
}
