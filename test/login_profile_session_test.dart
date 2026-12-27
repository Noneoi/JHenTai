import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/setting/account/login/login_page_logic.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

void main() {
  if (!Platform.isMacOS) {
    return;
  }
  for (final next in [null, 991, 992]) {
    testWidgets('a delayed profile belongs to the login that requested it, next account $next', (tester) async {
      final oldUser = userSetting;
      final oldClient = ehRequest;
      final oldStyle = styleSetting;
      final oldLog = log;
      final client = _LoginClient();
      final user = _MemoryUser();
      addTearDown(() {
        Get.reset();
        ehRequest = oldClient;
        userSetting = oldUser;
        styleSetting = oldStyle;
        log = oldLog;
      });
      log = _Quiet();
      userSetting = user;
      ehRequest = client;
      styleSetting = StyleSetting()..actualLayout = LayoutMode.mobileV2;
      await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
      // Invoke the action directly, without the clipboard or a browser.
      final controller = LoginPageLogic();
      controller.state.userName = 'First';
      controller.state.password = 'fixture';
      controller.handleLogin();
      await tester.pump();
      expect(client.requested, isTrue);
      if (next != null) {
        await user.saveUserInfo(userName: 'Later', ipbMemberId: next, ipbPassHash: 'fixture');
      }
      client.profile.complete({'userName': 'Profile', 'nickName': 'Example'});
      await tester.pumpAndSettle();
      expect(user.userName.value, next == null ? 'Profile' : 'Later');
      expect(user.nickName.value, next == null ? 'Example' : isNull);
      expect(user.saves, 2);
      expect(tester.takeException(), isNull);
    });
  }
}

class _LoginClient extends EHRequest {
  bool requested = false;
  final profile = Completer<Map<String, String?>>();

  @override
  Future<T> requestLogin<T>(String userName, String passWord, HtmlParser<T> parser) async =>
      {'ipbMemberId': 991, 'ipbPassHash': 'fixture'} as T;

  @override
  Future<T> requestForum<T>(int ipbMemberId, HtmlParser<T> parser) async {
    requested = true;
    return await profile.future as T;
  }
}

class _MemoryUser extends UserSetting {
  int saves = 0;

  @override
  Future<int> saveBeanConfig() async => ++saves;
}

class _Quiet extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}
  @override
  void info(Object msg, [bool withStack = false]) {}
}
