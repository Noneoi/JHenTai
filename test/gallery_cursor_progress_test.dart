import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/favorite/favorite_page_logic.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_logic.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_tab_logic.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_tab_view.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/pages/watched/watched_page.dart';
import 'package:jhentai/src/pages/watched/watched_page_logic.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/widget/eh_gallery_waterflow_card.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late GallerySelectionFixture fixture;
  late List<String?> requests;

  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    requests = [];
    final style = styleSetting;
    final advanced = advancedSetting;
    final user = userSetting;
    addTearDown(() async {
      await fixture.close();
      styleSetting = style;
      advancedSetting = advanced;
      userSetting = user;
    });
    styleSetting = StyleSetting()
      ..actualLayout = LayoutMode.mobileV2
      ..listMode.value = ListMode.waterfallFlowSmall;
    advancedSetting = AdvancedSetting()..inNoImageMode.value = true;
    userSetting = UserSetting()..ipbMemberId.value = 1;
  });

  void testPage(String description, WidgetTesterCallback testBody) {
    testWidgets(description, (tester) async {
      try {
        await testBody(tester);
      } finally {
        // Drain SQLite callbacks before leaving the widget test's clock.
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, fixture.close());
      }
    }, variant: mac);
  }

  for (final watched in [false, true]) {
    testPage('a visible last card stops at a ${watched ? 'watched cursor cycle' : 'repeated gallery cursor'} and permits retry', (tester) async {
      var recovered = false;
      fixture.network.page = (query, next) {
        requests.add(next);
        expect(query.searchType, watched ? SearchType.watched : SearchType.gallery);
        if (recovered) {
          return GalleryPageInfo(galleries: [selectionGallery(8)]);
        }
        return GalleryPageInfo(galleries: [selectionGallery(10)], nextGid: watched && next == '9' ? '8' : '9');
      };

      await tester.pumpWidget(GetMaterialApp(home: watched ? const WatchedPage() : const GalleryPage()));
      final logic = watched ? Get.find<WatchedPageLogic>() : Get.find<GalleryPageLogic>();
      final expected = [null, '9', if (watched) '8'];
      await pumpUntil(tester, () => logic.state.loadingState == LoadingState.error || requests.length > expected.length);
      expect(logic.state.loadingState, LoadingState.error);
      await tester.pumpAndSettle();
      expect(find.byType(EHGalleryWaterFlowCard).hitTestable(), findsOneWidget);
      expect(requests, expected);
      expect(logic.state.galleries.single.gid, 10);
      expect(logic.state.nextGid, '9');

      recovered = true;
      await tester.tap(find.byIcon(Icons.refresh).hitTestable());
      await pumpUntil(tester, () => logic.state.loadingState == LoadingState.noMore);
      expect(requests, [...expected, '9']);
      expect(logic.state.galleries.map((row) => row.gid), [10, 8]);
    });

    testPage('changing filters invalidates a pending ${watched ? 'watched continuation' : 'first gallery page'}', (tester) async {
      final logic = watched ? _DelayedWatchedPage() : GalleryPageLogic();
      addTearDown(logic.onDelete);
      final state = logic.state;
      state.searchConfigInitCompleter.complete();
      final older = Completer<GalleryPageInfo>();
      final queries = <(SearchType, bool, String?)>[];
      final type = watched ? SearchType.watched : SearchType.gallery;
      fixture.network.page = (query, next) {
        queries.add((query.searchType, query.includeManga, next));
        if (!query.includeManga) {
          return GalleryPageInfo(galleries: [selectionGallery(20)], nextGid: '19');
        }
        if (watched && next == null) {
          return GalleryPageInfo(galleries: [selectionGallery(10)], nextGid: '9');
        }
        return older.future;
      };
      if (watched) {
        await pumpOperation(tester, logic.loadMore());
      }
      final pending = logic.loadMore();
      final initialCount = watched ? 2 : 1;
      await pumpUntil(tester, () => queries.length == initialCount);
      await pumpOperation(tester, logic.applySearchFilters(state.searchConfig.copyWith()));
      expect(queries, hasLength(initialCount));

      final replacement = logic.applySearchFilters(state.searchConfig.copyWith(includeManga: false));
      expect(state.galleries, isEmpty);
      expect(state.nextGid, isNull);
      await pumpUntil(tester, () => state.nextGid == '19');
      if (!watched) {
        await pumpOperation(tester, replacement);
      }
      older.complete(GalleryPageInfo(galleries: [selectionGallery(9)], nextGid: '8'));
      await pumpOperation(tester, pending);
      expect(state.galleries.single.gid, 20);
      expect(state.nextGid, '19');
      if (logic is _DelayedWatchedPage) {
        logic.allowSave.complete();
        await pumpOperation(tester, replacement);
      }
      expect(queries, [(type, true, null), if (watched) (type, true, '9'), (type, false, null)]);
      final saved = await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.searchConfig, subConfigKey: logic.searchConfigKey));
      final restored = SearchConfig.fromJson(jsonDecode(saved!));
      expect((restored.searchType, restored.includeManga), (type, false));
    });
  }

  testPage('empty, filtered and overlapping pages with advancing cursors lead to the next visible row', (tester) async {
    final rule = LocalBlockRule(
      groupId: 'hidden-page',
      target: LocalBlockTargetEnum.gallery,
      attribute: LocalBlockAttributeEnum.gid,
      pattern: LocalBlockPatternEnum.equal,
      expression: '9',
    );
    final result = await pumpOperation(tester, localBlockRuleService.upsertBlockRule(rule));
    expect(result.success, isTrue);
    fixture.network.page = (_, next) {
      requests.add(next);
      return switch (next) {
        null => GalleryPageInfo(galleries: [], nextGid: '9-4'),
        '9-4' => GalleryPageInfo(galleries: [selectionGallery(9)], nextGid: '9-3'),
        '9-3' => GalleryPageInfo(galleries: [selectionGallery(9)], nextGid: '8-2'),
        '8-2' => GalleryPageInfo(galleries: [selectionGallery(9), selectionGallery(8)]),
        _ => throw StateError('Unexpected cursor'),
      };
    };
    await tester.pumpWidget(const GetMaterialApp(home: WatchedPage()));
    final logic = Get.find<WatchedPageLogic>();
    await pumpUntil(tester, () => logic.state.loadingState == LoadingState.noMore);
    await tester.pumpAndSettle();
    expect(requests, [null, '9-4', '9-3', '8-2']);
    expect(logic.state.galleries.map((row) => row.gid), [9, 8]);
    expect(logic.state.galleries.map((row) => row.blockedByLocalRules), [true, false]);
  });

  testPage('a first page without a cursor never refetches the first page on rebuild', (tester) async {
    fixture.network.page = (_, next) {
      requests.add(next);
      return GalleryPageInfo(galleries: [selectionGallery(10)]);
    };
    await tester.pumpWidget(const GetMaterialApp(home: GalleryPage()));
    final logic = Get.find<GalleryPageLogic>();
    await pumpUntil(tester, () => logic.state.loadingState == LoadingState.noMore);
    logic.update();
    await tester.pumpAndSettle();
    expect(requests, [null]);
    expect(logic.state.nextGid, isNull);
  });

  testPage('scrolling to the last card can still continue the original list after refresh fails', (tester) async {
    fixture.network.page = (_, next) {
      requests.add(next);
      if (requests.length == 1) {
        return GalleryPageInfo(galleries: List.generate(60, (i) => selectionGallery(100 - i)), nextGid: '40');
      }
      if (next == null) {
        throw StateError('offline');
      }
      return GalleryPageInfo(galleries: [selectionGallery(40)]);
    };
    await tester.pumpWidget(const GetMaterialApp(home: WatchedPage()));
    final logic = Get.find<WatchedPageLogic>();
    await pumpUntil(tester, () => logic.state.galleries.length == 60);
    await tester.pump();
    final scroll = logic.state.scrollController;
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    await pumpOperation(tester, logic.handleRefresh());
    expect(logic.state.refreshState, LoadingState.error);
    expect(logic.state.nextGid, '40');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await pumpUntil(tester, () => logic.state.loadingState == LoadingState.noMore);
    expect(requests, [null, null, '40']);
    expect(logic.state.galleries, hasLength(61));
  });

  testPage('a prepend keeps the paused footer, retry and refresh each start a new traversal', (tester) async {
    final logic = GalleryPageLogic();
    addTearDown(logic.onDelete);
    logic.state.searchConfigInitCompleter.complete();
    final pages = [
      GalleryPageInfo(galleries: [selectionGallery(10)], prevGid: '11', nextGid: '9'),
      GalleryPageInfo(galleries: [], nextGid: '8'),
      GalleryPageInfo(galleries: [selectionGallery(8)], nextGid: '9'),
      GalleryPageInfo(galleries: [selectionGallery(11)], prevGid: '12', nextGid: '10'),
      GalleryPageInfo(galleries: [], nextGid: '8'),
      GalleryPageInfo(galleries: [selectionGallery(10)], nextGid: '9'),
      GalleryPageInfo(galleries: [selectionGallery(9)]),
    ];
    fixture.network.page = (_, next) {
      requests.add(next);
      return pages.removeAt(0);
    };
    await pumpOperation(tester, logic.handleRefresh());
    final queued = logic.autoLoadNextPage!;
    await pumpOperation(tester, logic.loadMore());
    await pumpOperation(tester, logic.loadMore());
    expect(logic.state.loadingState, LoadingState.error);
    queued();
    expect(logic.state.loadingState, LoadingState.error);
    await pumpOperation(tester, logic.handlePullDown());
    expect((logic.state.prevGid, logic.state.nextGid), ('12', '9'));
    expect(logic.state.galleries.map((row) => row.gid), [11, 10, 8]);
    expect(logic.state.loadingState, LoadingState.error);

    await pumpOperation(tester, logic.loadMore());
    expect(logic.state.loadingState, LoadingState.idle);
    await pumpOperation(tester, logic.handleRefresh());
    queued();
    expect(logic.state.loadingState, LoadingState.idle);
    await pumpOperation(tester, logic.loadMore());
    expect(logic.state.loadingState, LoadingState.noMore);
    expect(requests, [null, '9', '8', null, '9', null, '9']);
  });

  testPage('Mac favorites keep the retry cursor while wheel paging is paused', (tester) async {
    final logic = FavoritePageLogic();
    addTearDown(logic.onDelete);
    logic.state.searchConfigInitCompleter.complete();
    fixture.network.page = (_, next) {
      requests.add(next);
      return GalleryPageInfo(galleries: [selectionGallery(10)], nextGid: requests.length == 3 ? null : '9');
    };
    await pumpOperation(tester, logic.loadMore());
    expect(logic.scrollPagingRevision, isNotNull);
    await pumpOperation(tester, logic.loadMore());
    expect(logic.hasNextPage, isTrue);
    expect(logic.scrollPagingRevision, isNull);
    expect(logic.state.loadingState, LoadingState.error);
    expect(logic.loadedGalleryCount, 1);
    await pumpOperation(tester, logic.loadMore());
    expect(requests, [null, '9', '9']);
    expect(logic.isLoadedRangeComplete, isTrue);
  });

  testPage('Mac search drops queued last-card callbacks after a repeat and after refresh', (tester) async {
    final tab = DesktopSearchPageTabLogic(NewSearchArgument(rewriteSearchConfig: SearchConfig()), false);
    addTearDown(tab.onDelete);
    tab.state.searchConfigInitCompleter.complete();
    final view = DesktopSearchPageTabView(logic: tab);
    fixture.network.page = (_, next) {
      requests.add(next);
      return GalleryPageInfo(galleries: [selectionGallery(10)], nextGid: '9');
    };
    await pumpOperation(tester, tab.loadMore());
    final queued = view.autoLoadMore!;
    queued();
    await pumpUntil(tester, () => tab.state.loadingState != LoadingState.loading);
    expect(tab.state.loadingState, LoadingState.error);
    expect(view.autoLoadMore, isNull);
    queued();
    await pumpOperation(tester, tab.handleRefresh());
    expect(view.autoLoadMore, isNotNull);
    queued();
    await tester.pump();
    expect(requests, [null, '9', null]);
  });
}

class _DelayedWatchedPage extends WatchedPageLogic {
  final allowSave = Completer<void>();

  @override
  Future<void> saveSearchConfig(SearchConfig searchConfig) async {
    if (!searchConfig.includeManga) {
      await allowSave.future;
    }
    await super.saveSearchConfig(searchConfig);
  }
}
