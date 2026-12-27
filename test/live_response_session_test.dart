import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/setting/account/cookie/cookie_page.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart' show GallerySelectionFixture;
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const book = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
  late GallerySelectionFixture fixture;
  late FavoriteBrowseSite site;
  late _HeldInsert gate;

  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
    await appDb.close();
    gate = _HeldInsert();
    appDb = AppDb.forTesting(NativeDatabase.memory().interceptWith(gate));
    site = await FavoriteBrowseSite.start(allowEx: true);
    addTearDown(site.close);
    await ehRequest.storeEHCookies([Cookie('igneous', 'fixture-current')]);
  });

  Future<LocalConfigSnapshot?> snapshot() => localConfigService.readSnapshot(configKey: ConfigEnum.ehCookie);
  Future<String> detail({bool refresh = false, CancelToken? token}) =>
      ehRequest.requestDetailPage(galleryUrl: book.url, parser: simpleParser, useCacheIfAvailable: !refresh, cancelToken: token);

  Future<void> sameLogin() => userSetting.saveUserInfo(
        userName: 'Fixture',
        ipbMemberId: userSetting.ipbMemberId.value!,
        ipbPassHash: userSetting.ipbPassHash.value!,
      );

  for (final change in ['same login', 'site round trip', 'access', 'client', 'cancel']) {
    test('a detail received after $change cannot update cookies or cache and a retry can finish', () async {
      final token = CancelToken();
      final original = ehRequest;
      late Future<void> changed;
      Future<void> switchSession() async {
        switch (change) {
          case 'same login':
            await sameLogin();
          case 'site round trip':
            await ehSetting.saveSite('EX');
            await ehSetting.saveSite('EH');
          case 'access':
            await ehRequest.storeEHCookies([Cookie('igneous', 'fixture-next')]);
          case 'client':
            final transport = HttpOverrides.current!;
            ehRequest = EHRequest();
            try {
              await HttpOverrides.runWithHttpOverrides(ehRequest.doInitBean, transport);
            } finally {
              HttpOverrides.global = transport;
            }
          case 'cancel':
            token.cancel();
        }
      }

      site.prepareDetailResponse = (request) {
        request.response.headers.add('set-cookie', 'igneous=fixture-late');
        changed = switchSession();
      };
      final error = change == 'cancel'
          ? isA<DioException>().having(CancelToken.isCancel, 'cancelled', true)
          : isA<EHSiteException>().having((e) => e.shouldPauseAllDownloadTasks, 'pause all', false);
      await expectLater(detail(token: token), throwsA(error));
      await changed;
      expect(token.isCancelled, change == 'cancel');
      for (final client in [original, ehRequest]) {
        expect(client.cookies.any((c) => c.value == 'fixture-late'), isFalse);
      }
      expect((await snapshot())!.value.contains('fixture-late'), isFalse);
      expect(await appDb.select(appDb.dioCache).get(), isEmpty);
      site.prepareDetailResponse = null;
      expect(await detail(), contains('Study 42'));
      expect(await detail(), contains('Study 42'));
      expect(site.requests, hasLength(2));
    });
  }

  test('passive invalid, filtered and unchanged headers leave storage and session untouched', () async {
    final before = await snapshot();
    final session = ehRequest.imagePageSession;
    site.prepareDetailResponse = (request) {
      for (final value in ['broken', '__utmp=fixture', 'igneous=mystery', 'igneous=fixture-current; Path=/']) {
        request.response.headers.add('set-cookie', value);
      }
    };
    await detail();
    expect(await snapshot() == before, isTrue);
    expect(ehRequest.imagePageSession == session, isTrue);
    final id = userSetting.ipbMemberId.value!;
    await ehRequest.storeEHCookies([Cookie('ipb_member_id', '$id'), Cookie('ipb_pass_hash', userSetting.ipbPassHash.value!)]);
    expect(ehRequest.imagePageSession == session, isFalse);
  });

  test('duplicate values are compared in order and an authorization change is never cached', () async {
    String last = 'second';
    site.prepareDetailResponse = (request) {
      request.response.headers
        ..add('set-cookie', 'igneous=fixture-current')
        ..add('set-cookie', 'igneous=$last');
    };
    final initial = ehRequest.imagePageSession;
    await detail();
    final accepted = await snapshot();
    final session = ehRequest.imagePageSession;
    expect(initial == session, isFalse);
    expect(await appDb.select(appDb.dioCache).get(), isEmpty);
    await detail();
    expect(await snapshot() == accepted, isTrue);
    last = 'third';
    await detail(refresh: true);
    expect(ehRequest.imagePageSession == session, isFalse);
    expect((await snapshot())!.value.contains('igneous=third'), isTrue);
  });

  for (final page in [false, true]) {
    test('Mac logout while a ${page ? 'page' : 'cookie'} write is pending keeps the new session clean', () async {
      final platform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = platform);
      if (!page) {
        site.prepareDetailResponse = (request) => request.response.headers.add('set-cookie', 'fixture=sent');
      }
      gate.table = page ? 'dio_cache' : 'local_config';
      final result = expectLater(detail(), throwsA(isA<EHSiteException>()));
      try {
        await gate.started.future;
        final logout = ehRequest.removeAllCookies();
        expect(ehRequest.matchesCurrentAccount, isFalse);
        gate.release.complete();
        await logout;
        await result;
        expect(await snapshot() == null, isTrue);
        expect(await appDb.select(appDb.dioCache).get(), isEmpty);
      } finally {
        if (!gate.release.isCompleted) {
          gate.release.complete();
        }
      }
    });
  }

  testWidgets('an EX refresh spanning an identical login returns to idle and a fresh attempt works', (tester) async {
    final started = Completer<void>();
    final release = Completer<void>();
    site.searchPage = (request) async {
      if (!started.isCompleted) {
        started.complete();
        await release.future;
        request.response.headers.add('set-cookie', 'igneous=fixture-late');
      } else {
        request.response.headers.add('set-cookie', 'igneous=fixture-new');
      }
      return 'ok';
    };
    final refresh = find.byIcon(Icons.refresh);
    try {
      await tester.pumpWidget(const GetMaterialApp(home: CookiePage()));
      await tester.tap(refresh);
      await pumpUntil(tester, () => started.isCompleted);
      await pumpOperation(tester, sameLogin());
      final saved = await pumpOperation(tester, snapshot());
      release.complete();
      await pumpUntil(tester, () => refresh.evaluate().isNotEmpty);
      expect(await pumpOperation(tester, snapshot()) == saved, isTrue);
      await tester.tap(refresh);
      await pumpUntil(tester, () => site.requests.length == 2 && refresh.evaluate().isNotEmpty);
      expect((await pumpOperation(tester, snapshot()))!.value.contains('fixture-new'), isTrue);
    } finally {
      if (!release.isCompleted) {
        release.complete();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, site.close());
      await pumpOperation(tester, fixture.close());
      await tester.pump(const Duration(seconds: 4));
    }
  });
}

class _HeldInsert extends QueryInterceptor {
  String? table;
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<int> runInsert(QueryExecutor executor, String sql, List<Object?> args) async {
    if (table != null && sql.contains(table!)) {
      table = null;
      started.complete();
      await release.future;
    }
    return executor.runInsert(sql, args);
  }
}
