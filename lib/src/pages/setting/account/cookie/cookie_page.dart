import 'dart:io';

import 'package:clipboard/clipboard.dart';
import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get_rx/get_rx.dart';
import 'package:get/get_utils/get_utils.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/cookie_util.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../../../exception/eh_site_exception.dart';
import '../../../../network/eh_ip_provider.dart';
import '../../../../network/eh_timeout_translator.dart';
import '../../../../service/log.dart';
import '../../../../setting/network_setting.dart';

class CookiePage extends StatefulWidget {
  const CookiePage({super.key});

  @override
  State<CookiePage> createState() => _CookiePageState();
}

class _CookiePageState extends State<CookiePage> with SafeSetStateMixin {
  Dio? _dio;
  CancelToken? _refreshToken;
  LoadingState _refreshIgneousState = LoadingState.idle;

  @override
  void dispose() {
    _refreshToken?.cancel();
    _dio?.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text('accountSetting'.tr),
        actions: [
          IconButton(icon: const Icon(Icons.copy), onPressed: _copyCookies),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(top: 12),
        children: ehRequest.cookies
            .map(
              (cookie) => ListTile(
                title: Text(cookie.name),
                subtitle: Text(cookie.value),
                trailing: cookie.name == EHConsts.igneousCookieName
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          LoadingStateIndicator(
                            loadingState: _refreshIgneousState,
                            loadingWidgetBuilder: () => const CupertinoActivityIndicator().marginOnly(right: 10),
                            idleWidgetBuilder: () => IconButton(icon: const Icon(Icons.refresh), onPressed: _refreshIgneousCookie),
                            successWidgetSameWithIdle: true,
                            errorWidgetSameWithIdle: true,
                          )
                        ],
                      )
                    : null,
                onTap: () => _copyCookie(cookie),
                dense: true,
              ),
            )
            .toList(),
      ).withListTileTheme(context),
    );
  }

  Future<void> _copyCookie(Cookie cookie) async {
    await FlutterClipboard.copy(CookieUtil.parse2String([cookie]));
    toast('hasCopiedToClipboard'.tr);
  }

  Future<void> _copyCookies() async {
    await FlutterClipboard.copy(
      CookieUtil.parse2String(
        ehRequest.cookies
            .where(
              (cookie) => cookie.name == 'ipb_member_id' || cookie.name == 'ipb_pass_hash' || cookie.name == 'igneous',
            )
            .toList(),
      ),
    );
    toast('hasCopiedToClipboard'.tr);
  }

  Future<void> _refreshIgneousCookie() async {
    if (!mounted || !userSetting.hasLoggedIn()) {
      return;
    }

    final requests = ehRequest;
    if (requests.accountInvalid) {
      toast('favoriteSourceChanged'.tr);
      return;
    }
    var current = requests.captureSession();
    await _initDio();

    if (!mounted || !current() || !userSetting.hasLoggedIn() || _refreshIgneousState == LoadingState.loading) {
      return;
    }

    setStateSafely(() {
      _refreshIgneousState = LoadingState.loading;
    });

    try {
      final account = userSetting.ipbMemberId.value;
      final session = userSetting.ipbPassHash.value;
      final response = await _dio!.request(
        EHConsts.EXIndex,
        cancelToken: _refreshToken = CancelToken(),
        options: Options(headers: {
          'cookie': CookieUtil.parse2String(
            [
              Cookie('ipb_member_id', account.toString()),
              Cookie('ipb_pass_hash', session!),
            ],
          )
        }),
      );

      log.info('Cookie refresh returned HTTP ${response.statusCode}');

      if (!mounted || !current() || account != userSetting.ipbMemberId.value || session != userSetting.ipbPassHash.value) {
        setStateSafely(() => _refreshIgneousState = LoadingState.idle);
        return;
      }
      final saved = await CookieUtil.saveRefreshedIgneous(response.headers[HttpHeaders.setCookieHeader], (cookies) {
        return requests.saveRefreshedAccess(cookies, () => mounted && current() && _refreshToken?.isCancelled != true,
            () => current = requests.captureSession());
      });
      if (!mounted || !current()) {
        setStateSafely(() => _refreshIgneousState = LoadingState.idle);
        return;
      }
      if (saved) {
        toast('success'.tr);
      } else {
        snack('refreshIgneousFailed'.tr, 'Sad panda');
      }
      setStateSafely(() => _refreshIgneousState = saved ? LoadingState.success : LoadingState.error);
    } catch (e, stack) {
      if (!mounted) {
        return;
      }
      if (!current()) {
        setStateSafely(() => _refreshIgneousState = LoadingState.idle);
        return;
      }
      log.error('Cookie refresh failed', e.runtimeType, stack);
      final message = switch (e) {
        DioException e => e.errorMsg ?? '',
        EHSiteException e => e.message,
        _ => 'operationFailed'.tr,
      };
      snack('refreshIgneousFailed'.tr, message);
      setStateSafely(() => _refreshIgneousState = LoadingState.error);
    } finally {
      _refreshToken = null;
    }
  }

  Future<void> _initDio() async {
    if (_dio != null) {
      return;
    }

    _dio = Dio(BaseOptions(
      connectTimeout: Duration(milliseconds: networkSetting.connectTimeout.value),
      receiveTimeout: Duration(milliseconds: networkSetting.receiveTimeout.value),
    ));

    EHIpProvider _ehIpProvider = RoundRobinIpProvider(NetworkSetting.host2IPs);

    _dio!.interceptors.add(InterceptorsWrapper(
      onRequest: (RequestOptions options, RequestInterceptorHandler handler) {
        if (networkSetting.enableDomainFronting.isFalse) {
          handler.next(options);
          return;
        }

        String rawPath = options.path;
        String host = options.uri.host;
        if (!_ehIpProvider.supports(host)) {
          handler.next(options);
          return;
        }

        String ip = _ehIpProvider.nextIP(host);
        handler.next(options.copyWith(
          path: rawPath.replaceFirst(host, ip),
          headers: {...options.headers, 'host': host},
          extra: options.extra..[EHRequest.domainFrontingExtraKey] = {'host': host, 'ip': ip},
        ));
      },
      onError: (DioException e, ErrorInterceptorHandler handler) {
        if (!e.requestOptions.extra.containsKey(EHRequest.domainFrontingExtraKey)) {
          handler.next(e);
          return;
        }

        if (e.type == DioExceptionType.connectionTimeout || e.type == DioExceptionType.badResponse || e.type == DioExceptionType.connectionError) {
          String host = e.requestOptions.extra[EHRequest.domainFrontingExtraKey]['host'];
          String ip = e.requestOptions.extra[EHRequest.domainFrontingExtraKey]['ip'];
          _ehIpProvider.addUnavailableIp(host, ip);
          log.info('Refresh igneous, add unavailable host-ip: $host-$ip');
        }

        handler.next(e);
      },
    ));

    _dio!.interceptors.add(EHTimeoutTranslator());
  }
}
