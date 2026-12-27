import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/profile.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/setting/account/login/login_page_logic.dart';
import 'package:jhentai/src/pages/setting/account/setting_account_page.dart';
import 'package:jhentai/src/pages/setting/eh/setting_eh_page.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isMacOS) {
    return;
  }

  late GallerySelectionFixture active;
  Future<_Replies> mount(WidgetTester tester, {bool settings = false, bool withOptions = false}) async {
    final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
    active = fixture;
    final old = (userSetting, ehSetting, styleSetting, localConfigService);
    final client = _Replies()..withOptions = withOptions;
    ehRequest = client;
    userSetting = UserSetting();
    ehSetting = EHSetting();
    localConfigService = LocalConfigService();
    styleSetting = StyleSetting()..actualLayout = LayoutMode.mobileV2;
    if (settings) {
      userSetting.ipbMemberId.value = 10;
    }
    addTearDown(() async {
      FToast().removeQueuedCustomToasts();
      FToast().context = null;
      userSetting = old.$1;
      ehSetting = old.$2;
      styleSetting = old.$3;
      localConfigService = old.$4;
      await fixture.close().timeout(const Duration(seconds: 5));
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: settings ? const SettingEHPage() : const Scaffold(),
    ));
    await tester.pumpAndSettle();
    initToast(tester.element(find.byType(Scaffold).first));
    return client;
  }

  Future<void> block(WidgetTester tester, ConfigEnum key) => pumpOperation(tester, appDb.customStatement(
        "CREATE TRIGGER reject_identity BEFORE INSERT ON local_config WHEN NEW.config_key='${key.key}' "
        "BEGIN SELECT RAISE(ABORT, 'fixture'); END",
      ));

  Future<void> clearNotice(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 1));
    FToast().removeQueuedCustomToasts();
  }

  LoginPageLogic login() {
    // Only the action is needed, without registering clipboard callbacks.
    final controller = LoginPageLogic();
    controller.state.userName = 'First';
    controller.state.password = 'fixture';
    return controller;
  }

  testWidgets('logout confirmation belongs to the displayed account, including after a failed save', (tester) async {
    final client = await mount(tester);
    userSetting.userName.value = 'Fixture';
    userSetting.ipbMemberId.value = 991;
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: const SettingAccountPage(),
    ));
    await tester.pumpAndSettle();
    initToast(tester.element(find.byType(Scaffold).first));

    Future<void> confirm({bool replace = false}) async {
      await tester.tap(find.byIcon(Icons.logout));
      await tester.pumpAndSettle();
      if (replace) {
        await pumpOperation(tester, userSetting.saveUserInfo(userName: 'Again', ipbMemberId: 991, ipbPassHash: 'fixture'));
      }
      await tester.tap(find.text('OK'.tr));
      await tester.pumpAndSettle();
    }

    await confirm();
    expect(find.text('saveFailed'.tr), findsOneWidget);
    await clearNotice(tester);
    await confirm(replace: true);
    expect(client.exits, 1);
    expect(userSetting.hasLoggedIn(), isTrue);
    await confirm();
    expect(client.exits, 2);
    await clearNotice(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpOperation(tester, active.close());
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  for (final segment in [false, true]) {
    testWidgets('failed site selection from ${segment ? 'segment' : 'row'} stays on the old site and permits retry', (tester) async {
      final client = await mount(tester, settings: true);
      final initial = client.profiles;
      await block(tester, ConfigEnum.EHSetting);
      void select() {
        if (segment) {
          tester.widget<CupertinoSlidingSegmentedControl<String>>(find.byType(CupertinoSlidingSegmentedControl<String>)).onValueChanged('EX');
        } else {
          tester.widget<ListTile>(find.widgetWithText(ListTile, 'site'.tr)).onTap!();
        }
      }

      select();
      await pumpUntil(tester, () => find.text('saveFailed'.tr).evaluate().isNotEmpty);
      expect(ehSetting.site.value, 'EH');
      expect(client.profiles, initial);
      expect(await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.EHSetting)), isNull);
      await clearNotice(tester);
      await pumpOperation(tester, appDb.customStatement('DROP TRIGGER reject_identity'));
      select();
      await pumpUntil(tester, () => ehSetting.site.value == 'EX');
      expect(client.profiles, initial + (segment ? 1 : 0));
      expect(await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.EHSetting)), isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, active.close());
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('profiles survive a denied switch but cannot follow a committed switch', (tester) async {
    final client = await mount(tester, settings: true, withOptions: true);
    DropdownButton<int> menu() => tester.widget<DropdownButton<int>>(find.byType(DropdownButton<int>));
    void toggle() => tester.widget<ListTile>(find.widgetWithText(ListTile, 'site'.tr)).onTap!();
    await block(tester, ConfigEnum.EHSetting);
    toggle();
    await pumpUntil(tester, () => find.text('saveFailed'.tr).evaluate().isNotEmpty);
    await clearNotice(tester);
    await pumpOperation(tester, appDb.customStatement('DROP TRIGGER reject_identity'));
    final old = menu().onChanged!;
    old(1);
    expect(client.selections, isEmpty);
    old(3);
    old(4);
    old(5);
    await tester.pumpAndSettle();
    expect(client.selections, [3, 4, 5]);
    expect(menu().value, 5);

    final before = client.profiles;
    toggle();
    await pumpUntil(tester, () => ehSetting.site.value == 'EX');
    await tester.pumpAndSettle();
    expect(client.profiles, before);
    expect(find.byType(DropdownButton<int>), findsNothing);
    old(3);
    tester.widget<ListTile>(find.widgetWithText(ListTile, 'profileSetting'.tr)).onTap!();
    await tester.pumpAndSettle();
    expect(menu().items!.map((item) => item.value), [1]);
    expect(client.selections, [3, 4, 5]);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpOperation(tester, active.close());
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('manual profile refresh waits for all choices submitted on the displayed list', (tester) async {
    final client = await mount(tester, settings: true, withOptions: true);
    final before = client.profiles;
    final commit = client.profileCommit = Completer<void>();
    final menu = find.byType(DropdownButton<int>);
    final change = tester.widget<DropdownButton<int>>(menu).onChanged!;
    change(4);
    change(5);
    tester.widget<ListTile>(find.widgetWithText(ListTile, 'profileSetting'.tr)).onTap!();
    await tester.pump();
    expect(client.profiles, before);
    commit.complete();
    await tester.pumpAndSettle();
    expect(client.selections, [4, 5]);
    expect(client.profiles, before + 1);
    expect(tester.widget<DropdownButton<int>>(menu).value, 5);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpOperation(tester, active.close());
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  for (final refresh in [false, true]) {
    testWidgets('a segment shares its site request, newer settings refresh=$refresh', (tester) async {
      final client = await mount(tester, settings: true, withOptions: true);
      final previous = siteSetting;
      final rows = SiteSetting.thumbnailRows.value;
      final count = SiteSetting.thumbnailsCountPerPage.value;
      final title = SiteSetting.preferJapaneseTitle.value;
      siteSetting = SiteSetting();
      addTearDown(() {
        siteSetting = previous;
        SiteSetting.thumbnailRows.value = rows;
        SiteSetting.thumbnailsCountPerPage.value = count;
        SiteSetting.preferJapaneseTitle.value = title;
      });
      await siteSetting.doInitBean();
      final before = client.profiles;
      final menu = find.byType(DropdownButton<int>);
      final gate = client.settingsReply = Completer<void>();
      tester.widget<CupertinoSlidingSegmentedControl<String>>(find.byType(CupertinoSlidingSegmentedControl<String>)).onValueChanged('EX');
      await pumpUntil(tester, () => ehSetting.site.value == 'EX' && client.profiles > before);
      await tester.pump();
      expect(menu, findsNothing);
      expect(client.profiles, before + 1);
      if (refresh) {
        client.settingsReply = null;
        await pumpOperation(tester, siteSetting.fetchDataFromEH());
        expect(menu, findsNothing);
      }
      gate.complete();
      await pumpUntil(tester, () => menu.evaluate().isNotEmpty && SiteSetting.thumbnailRows.value == 1);
      expect(tester.widget<DropdownButton<int>>(menu).items!.map((item) => item.value), [1]);
      final expected = before + (refresh ? 2 : 1);
      expect(client.profiles, expected);
      tester.widget<ListTile>(find.widgetWithText(ListTile, 'profileSetting'.tr)).onTap!();
      await tester.pumpAndSettle();
      expect(client.profiles, expected + 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, active.close());
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  testWidgets('a rejected first login reports failure without success, then retries once', (tester) async {
    final client = await mount(tester);
    await block(tester, ConfigEnum.userSetting);
    final controller = login();
    controller.handleLogin();
    controller.handleLogin();
    await pumpUntil(tester, () => find.text('saveFailed'.tr).evaluate().isNotEmpty);
    expect(controller.state.loginState, LoadingState.error);
    expect(userSetting.hasLoggedIn(), isFalse);
    expect(find.text('loginSuccess'.tr), findsNothing);
    expect((client.requests, client.forums), (1, 0));
    await clearNotice(tester);
    await pumpOperation(tester, appDb.customStatement('DROP TRIGGER reject_identity'));
    controller.handleLogin();
    await pumpUntil(tester, () => find.text('loginSuccess'.tr).evaluate().isNotEmpty);
    expect(controller.state.loginState, LoadingState.success);
    expect(userSetting.hasLoggedIn(), isTrue);
    expect((client.requests, client.forums), (2, 1));
    await clearNotice(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpOperation(tester, active.close());
    expect(tester.takeException(), isNull);
  });

  for (final fail in [true, false]) {
    testWidgets('a late password response cannot affect a newer login, failed=$fail', (tester) async {
      final client = await mount(tester);
      final reply = client.hold = Completer<void>();
      final older = login();
      older.handleLogin();
      client.hold = null;
      final newer = login()..state.userName = 'Later';
      newer.handleLogin();
      await pumpUntil(tester, () => newer.state.loginState == LoadingState.success);
      await clearNotice(tester);
      if (fail) {
        reply.completeError(StateError('fixture'));
      } else {
        reply.complete();
      }
      await tester.pumpAndSettle();
      expect(userSetting.userName.value, 'Later');
      expect(client.forums, 1);
      expect(newer.state.loginState, LoadingState.success);
      expect(older.state.loginState, LoadingState.idle);
      expect(find.text('saveFailed'.tr), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, active.close());
      expect(tester.takeException(), isNull);
    });
  }
}

class _Replies extends EHRequest {
  int requests = 0;
  int forums = 0;
  int profiles = 0;
  Completer<void>? settingsReply;
  int exits = 0;
  bool withOptions = false;
  final selections = <int>[];
  Completer<void>? profileCommit;
  int selected = 1;

  @override
  Future<void> storeEHCookies(List<Cookie> cookies) async {
    expectSync(cookies.single.name, 'sp');
    final value = int.parse(cookies.single.value);
    selections.add(value);
    if (profileCommit case final gate?) {
      await gate.future;
      selected = value;
    }
  }

  @override
  Future<void> requestLogout() async {
    exits++;
    throw StateError('fixture');
  }

  Completer<void>? hold;

  @override
  Future<T> requestLogin<T>(String userName, String passWord, HtmlParser<T> parser) async {
    requests++;
    await hold?.future;
    return {'ipbMemberId': 991, 'ipbPassHash': 'fixture'} as T;
  }

  @override
  Future<T> requestForum<T>(int ipbMemberId, HtmlParser<T> parser) {
    forums++;
    return Completer<T>().future;
  }

  @override
  Future<T> requestSettingPage<T>(HtmlParser<T> parser) async {
    profiles++;
    final active = selected;
    if (settingsReply case final reply?) {
      await reply.future;
    }
    return (
      preferJapaneseTitle: false,
      profiles: [
        Profile(number: 1, name: 'Synthetic', selected: active == 1),
        if (withOptions && ehSetting.site.value == 'EH')
          for (final id in [3, 4, 5]) Profile(number: id, name: 'Choice $id', selected: active == id),
      ],
      frontPageDisplayType: FrontPageDisplayType.compact,
      isLargeThumbnail: false,
      thumbnailRows: 1,
    ) as T;
  }

  @override
  Future<T> requestHomePage<T>({HtmlParser<T>? parser}) async => (isDonator: true, currentConsumption: 1, totalLimit: 99, resetCost: 2) as T;

  @override
  Future<T> requestExchangePage<T>({HtmlParser<T>? parser}) async => {'credit': '0', 'gp': '1'} as T;

  @override
  Future<T> requestHathPage<T>({HtmlParser<T>? parser}) async => '1' as T;
}
