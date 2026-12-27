import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/setting/eh/setting_eh_page.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/locale_util.dart';

void main() {
  final translations = LocaleText().keys;
  setUp(() {
    final previous = Get.locale;
    Get.addTranslations(translations);
    addTearDown(() {
      Get.clearTranslations();
      Get.locale = previous;
    });
    expect(translations, hasLength(6));
  });

  test('profile load errors have a localized title in every supported locale', () {
    for (final entry in translations.entries) {
      Get.locale = localeCode2Locale(entry.key);
      expect('loadProfileFailed'.tr, allOf(isNotEmpty, isNot('loadProfileFailed'), entry.value['loadProfileFailed']), reason: entry.key);
    }
  });

  test('missing gallery metadata keeps the localized, non-pausing parse error', () {
    for (final entry in translations.entries) {
      Get.locale = localeCode2Locale(entry.key);
      final message = entry.value['galleryMetadataFailed'];
      expect(message, allOf(isNotEmpty, isNot('galleryMetadataFailed')), reason: entry.key);
      expect(
        () => EHSpiderParser.galleryMetadataJson2GalleryMetadata(Headers(), '{"gmetadata":[]}'),
        throwsA(isA<EHParseException>()
            .having((error) => error.type, 'type', EHParseExceptionType.getMetaDataFailed)
            .having((error) => error.message, 'message', message)
            .having((error) => error.shouldPauseAllDownloadTasks, 'shouldPauseAllDownloadTasks', isFalse)),
        reason: entry.key,
      );
    }
  });

  for (final network in [false, true]) {
    testWidgets('the profile snackbar translates a ${network ? 'network' : 'site'} failure and retains the reason', (tester) async {
      final previousRequest = ehRequest;
      final previousUser = userSetting;
      final previousLog = log;
      addTearDown(() {
        ehRequest = previousRequest;
        userSetting = previousUser;
        log = previousLog;
        Get.reset();
      });
      final request = _ProfileRequest(network);
      ehRequest = request;
      userSetting = UserSetting()..ipbMemberId.value = 42;
      log = _QuietLog();

      await tester.pumpWidget(const GetMaterialApp(locale: Locale('en', 'US'), home: SettingEHPage()));
      await tester.pumpAndSettle();
      expect(request.attempts, network ? 3 : 1);
      expect(find.text(translations['en_US']!['loadProfileFailed']!), findsOneWidget);
      expect(find.text('fixture reason'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });
  }
}

// Keep the client's actual site-session checks. Only the transport replies
// used by this widget are substituted.
class _ProfileRequest extends EHRequest {
  _ProfileRequest(this.network);

  final bool network;
  int attempts = 0;

  @override
  Future<T> requestSettingPage<T>(HtmlParser<T> parser) async {
    attempts++;
    if (network) {
      throw DioException(requestOptions: RequestOptions(path: '/fixture'), message: 'fixture reason');
    }
    throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'fixture reason');
  }

  @override
  Future<T> requestHomePage<T>({HtmlParser<T>? parser}) async =>
      (isDonator: false, currentConsumption: null, totalLimit: null, resetCost: null) as T;

  @override
  Future<T> requestExchangePage<T>({HtmlParser<T>? parser}) async => const {'gp': '0', 'credit': '0'} as T;

  @override
  Future<T> requestHathPage<T>({HtmlParser<T>? parser}) async => '0' as T;
}

class _QuietLog extends Fake implements LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
