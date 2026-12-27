import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/details/mac_detail_tabs.dart';
import 'package:jhentai/src/pages/popular/popular_page.dart';
import 'package:jhentai/src/pages/search/quick_search/quick_search_page.dart';
import 'package:jhentai/src/routes/eh_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/widget/eh_keyboard_listener.dart';
import 'package:jhentai/src/widget/eh_mouse_button_listener.dart';
import 'package:jhentai/src/widget/horizontal_safe_area.dart';

EHPage _route(String name) => Routes.pages.singleWhere((page) => page.name == name);

Widget _content(String name) => (_route(name).page() as HorizontalSafeArea).child;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('full-screen routes, transitions, lock gestures and detail insets keep their exceptions', () {
    expect(Routes.pages.map((page) => page.name).toSet(), hasLength(Routes.pages.length));
    expect(Routes.pages.where((page) => page.side == Side.fullScreen).map((page) => page.name), [Routes.home, Routes.lock, Routes.read]);
    for (final page in Routes.pages) {
      final transition = switch (page.name) {
        Routes.home || Routes.lock => Transition.fade,
        Routes.singleImagePage => Transition.noTransition,
        _ => Routes.defaultTransition,
      };
      expect(page.transition, transition, reason: page.name);
      expect(page.popGesture, page.name == Routes.lock ? false : null, reason: page.name);
      expect(page.extendIntoVerticalBar, page.name == Routes.details, reason: page.name);
    }
  });

  test('left pages build the current translated title and defer mobile search arguments to the route context', () {
    final locale = Get.locale;
    final translations = Map.of(Get.translations);
    addTearDown(() {
      Get.locale = locale;
      Get.clearTranslations();
      Get.addTranslations(translations);
    });
    Get.addTranslations({
      'en_US': {'popular': 'Popular'},
      'zh_CN': {'popular': '热门'},
    });
    expect(_route(Routes.popular).side, Side.left);
    for (final language in [const Locale('en', 'US'), const Locale('zh', 'CN')]) {
      Get.locale = language;
      final page = _content(Routes.popular) as PopularPage;
      expect(page.showTitle, isTrue);
      expect(page.name, 'popular'.tr);
    }
    expect(_route(Routes.mobileV2Search).side, Side.left);
    expect(_content(Routes.mobileV2Search), isA<Builder>());
  });

  testWidgets('right routes preserve child stacks and leave custom back handling to the page', (_) async {
    expect(_content(Routes.details), isA<MacDetailTabs>());
    expect(_route(Routes.blank).offAllBefore, isTrue);
    expect(_content(Routes.blank), isNot(isA<EHKeyboardListener>()));
    for (final name in [Routes.webview, Routes.settingKeyboardShortcuts]) {
      expect(_route(name).offAllBefore, isFalse);
      expect(_content(name), isNot(isA<EHKeyboardListener>()));
    }
    for (final (name, offAllBefore) in [
      (Routes.imagePage, true),
      (Routes.settingPreference, true),
      (Routes.singleImagePage, false),
      (Routes.readLater, false),
      (Routes.localTagSubscriptions, false),
      (Routes.quickSearch, false),
      (Routes.comment, false),
      (Routes.thumbnails, false),
    ]) {
      final page = _route(name);
      expect(page.side, Side.right, reason: name);
      expect(page.offAllBefore, offAllBefore, reason: name);
      final keyboard = _content(name) as EHKeyboardListener;
      final mouse = keyboard.child as EHMouseButtonListener;
      expect(keyboard.keyHandlers.keys, [LogicalKeyboardKey.escape]);
      expect(mouse.mouseHandlers!.keys, [kBackMouseButton]);
      expect(mouse.child, isNot(isA<EHKeyboardListener>()));
      if (name == Routes.quickSearch) {
        expect((mouse.child as QuickSearchPage).automaticallyImplyLeading, isTrue);
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
