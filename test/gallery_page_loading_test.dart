import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_count.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_logic.dart';
import 'package:jhentai/src/pages/watched/watched_page_logic.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/tag_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Pages logic;
  late _Log messages;
  setUp(() {
    final previous = log;
    messages = _Log();
    log = messages;
    addTearDown(() => log = previous);
    logic = _Pages();
    addTearDown(logic.onDelete);
  });

  test('refresh and previous failures keep the range, selection positions and previous footer', () async {
    final original = selectionGallery(5);
    final state = logic.state
      ..galleries = [original]
      ..firstGalleryIndex = -3
      ..prevGid = '6'
      ..loadingState = LoadingState.noMore;
    final key = state.galleryCollectionKey;

    logic.reply = Future.error(DioException(requestOptions: RequestOptions(), error: 'offline'));
    await logic.handleRefresh();
    expect(state.refreshState, LoadingState.error);
    expect(state.loadingState, LoadingState.noMore);
    expect(state.galleryCollectionKey, same(key));
    logic.reply = Future.error(StateError('previous failed'));
    await logic.loadBefore();

    expect(state.loadingState, LoadingState.noMore);
    expect(state.galleries, [original]);
    expect(logic.gallerySelectionPosition(original, 0), -3);
    expect((state.prevGid, state.nextGid), ('6', null));
    expect(logic.loaded, isEmpty);
    expect(messages.errors, [('refreshGalleryFailed'.tr, 'offline'), ('getGalleriesFailed'.tr, 'Bad state: previous failed')]);
  });

  test('first and later failures retry the same cursor and report the whole page with only the new rows', () async {
    useTestTagLibrary();
    final first = selectionGallery(4);
    final last = selectionGallery(3);
    final page = GalleryPageInfo(galleries: [selectionGallery(4), last], prevGid: '4');
    logic.reply = Future.error(const FormatException('bad first page'));
    await logic.loadMore();
    expect(logic.state.loadingState, LoadingState.error);
    logic.reply = Future.value(GalleryPageInfo(galleries: [first], nextGid: '3'));
    await logic.loadMore();
    logic.reply = Future.error(StateError('failed next page'));
    await logic.loadMore();
    expect(logic.state.loadingState, LoadingState.error);
    expect(logic.state.galleries, [first]);
    expect(logic.state.nextGid, '3');
    logic.reply = Future.value(page);
    await logic.loadMore();

    expect(logic.requests.map((request) => request.nextGid), [null, null, '3', '3']);
    expect(logic.state.galleries, [first, last]);
    expect(logic.state.prevGid, isNull);
    expect(logic.state.loadingState, LoadingState.noMore);
    expect(logic.loaded, hasLength(2));
    expect(logic.loaded.last.$1, same(page));
    expect(page.galleries, hasLength(2));
    expect(logic.loaded.last.$2, [last]);
    expect(logic.loaded.last.$3, isFalse);
  });

  test('refresh and date jumps replace the source, while prepending keeps the opposite cursor', () async {
    useTestTagLibrary();
    final row = selectionGallery(4);
    final state = logic.state..galleries = [selectionGallery(4)];
    const count = GalleryCount(type: GalleryCountType.accurate, count: '15');
    final page = GalleryPageInfo(
      galleries: [row],
      prevGid: '5',
      nextGid: '3',
      favoriteSortOrder: FavoriteSortOrder.publishedTime,
      totalCount: count,
    );
    final key = state.galleryCollectionKey;
    logic.reply = Future.value(page);
    await logic.handleRefresh(updateId: 'galleryList');
    expect(state.galleryCollectionKey, isNot(same(key)));
    expect(state.galleries.single, same(row));
    expect(state.totalCount, same(count));
    expect(state.favoriteSortOrder, FavoriteSortOrder.publishedTime);
    logic.reply = Future.value(GalleryPageInfo(galleries: [selectionGallery(5)], nextGid: '4', prevGid: '6'));
    await logic.handlePullDown();
    expect((state.firstGalleryIndex, state.prevGid, state.nextGid), (-1, '6', '3'));

    final date = DateTime(2025, 2, 3);
    logic.reply = Future.value(GalleryPageInfo(galleries: []));
    await logic.jumpPage(date);
    expect(logic.requests.last, (prevGid: '6', nextGid: '3', seek: date));
    expect((state.seek, state.firstGalleryIndex, state.loadingState), (date, 0, LoadingState.noData));
    expect(logic.loaded.map((call) => call.$3), [true, false, true]);
  });

  test('a failed refresh superseding the first page leaves a retry and ignores the stale error', () async {
    final stale = Completer<GalleryPageInfo>();
    logic.reply = stale.future;
    final pending = logic.loadMore();
    logic.reply = Future.error(StateError('current'));
    await logic.handleRefresh();
    stale.completeError(StateError('stale'));
    await pending;
    expect(logic.state.refreshState, LoadingState.error);
    expect(logic.state.loadingState, LoadingState.error);
    expect(messages.errors, [('refreshGalleryFailed'.tr, 'Bad state: current')]);
    logic.reply = Future.value(GalleryPageInfo(galleries: []));
    await logic.loadMore();
    expect(logic.state.loadingState, LoadingState.noData);
  });

  test('a superseded translation never preloads its covers or changes another window’s selection', () async {
    useTestTagLibrary();
    final platform = debugDefaultTargetPlatformOverride;
    addTearDown(() => debugDefaultTargetPlatformOverride = platform);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final other = _Pages();
    addTearDown(other.onDelete);
    final row = selectionGallery(7);
    other.state.galleries.add(row);
    final started = Completer<void>();
    final release = Completer<void>();
    logic.translate = () {
      started.complete();
      return release.future;
    };
    logic.reply = Future.value(GalleryPageInfo(galleries: [selectionGallery(8)]));
    final stale = logic.loadMore();
    await started.future;
    logic.translate = null;
    logic.reply = Future.value(GalleryPageInfo(galleries: [row]));
    await logic.handleRefresh();
    release.complete();
    await stale;

    expect(logic.preloaded, [row]);
    expect(logic.loaded, hasLength(1));
    expect(logic.gallerySelectionEpoch.value, 1);
    expect(other.gallerySelectionEpoch.value, 0);
    expect(other.isCurrentGalleryAt(0, row), isTrue);
  });

  test('silent resume failure stays retryable and a closed page never reports a late failure', () async {
    await logic.resumeFailure();
    expect(logic.state.loadingState, LoadingState.error);
    final stale = Completer<GalleryPageInfo>();
    logic.reply = stale.future;
    final pending = logic.loadMore();
    logic.onDelete();
    stale.completeError(StateError('late'));
    await pending;
    expect(logic.state.loadingState, LoadingState.loading);
    expect(logic.loaded, isEmpty);
    expect(messages.errors, isEmpty);
  });

  testWidgets('a site error still offers the original link in a short snackbar', (tester) async {
    addTearDown(Get.reset);
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
    logic.reply = Future.error(EHSiteException(
      type: EHSiteExceptionType.ehServerError,
      message: 'Site message',
      referLink: 'https://example.invalid/help',
    ));
    await logic.loadMore();
    await tester.pumpAndSettle();
    expect(find.text('Site message'), findsOneWidget);
    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.duration, const Duration(seconds: 3));
    expect(bar.action, isNotNull);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  for (final failure in ['broken', '{"searchType":999}', 'read error']) {
    test('a saved search failure keeps the page defaults and releases the first load ($failure)', () async {
      final page = _StoredPage();
      addTearDown(page.onDelete);
      final previous = localConfigService;
      addTearDown(() => localConfigService = previous);
      localConfigService = _Config(() => failure == 'read error' ? throw StateError('unavailable') : Future.value(failure));
      final defaults = page.state.searchConfig;
      await page.onInit();
      await page.initialLoad.timeout(const Duration(seconds: 2));
      expect(page.state.searchConfigInitCompleter.isCompleted, isTrue);
      expect(page.requested, same(defaults));
      expect(page.requested?.searchType, SearchType.watched);
      expect(page.state.loadingState, LoadingState.noData);
      expect(messages.warnings, hasLength(1));
      expect(messages.warnings.single, isNot(contains(failure)));
    });
  }

  test('a delayed saved config cannot start a request after close', () async {
    final page = _StoredPage();
    final stored = Completer<String?>();
    final previous = localConfigService;
    addTearDown(() => localConfigService = previous);
    localConfigService = _Config(() => stored.future);
    await page.onInit();
    page.onDelete();
    stored.complete(jsonEncode(SearchConfig(keyword: 'late')));
    await page.initialLoad;
    expect(page.state.searchConfig.keyword, isNull);
    expect(page.requested, isNull);
    expect(messages.errors, isEmpty);
  });
}

class _Pages extends GalleryPageLogic {
  late Future<GalleryPageInfo> reply;
  Future<void> Function()? translate;
  final preloaded = <Gallery>[];
  final requests = <GalleryPageRequest>[];
  final loaded = <(GalleryPageInfo, List<Gallery>, bool)>[];

  @override
  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek}) {
    requests.add((prevGid: prevGid, nextGid: nextGid, seek: seek));
    return reply;
  }

  @override
  Future<void> translateGalleryTagsIfNeeded(List<Gallery> galleries) => translate?.call() ?? super.translateGalleryTagsIfNeeded(galleries);

  @override
  void preloadGalleryCoversIfEnabled(List<Gallery> galleries) => preloaded.addAll(galleries);

  @override
  void didLoadGalleryPage(GalleryPageInfo page, List<Gallery> added, {required bool replacesResults}) {
    super.didLoadGalleryPage(page, added, replacesResults: replacesResults);
    loaded.add((page, added, replacesResults));
  }

  Future<void> resumeFailure() => loadGalleryPageReplacingResults(() async => throw StateError('unavailable'), reportFailure: false);
}

class _Config extends LocalConfigService {
  _Config(this.load);
  final Future<String?> Function() load;

  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) => load();
}

class _StoredPage extends WatchedPageLogic {
  SearchConfig? requested;
  late Future<void> initialLoad;

  @override
  bool get autoLoadNeedLogin => false;

  @override
  Future<void> loadMore({bool checkLoadingState = true}) => initialLoad = super.loadMore(checkLoadingState: checkLoadingState);

  @override
  Future<GalleryPageInfo> getGalleryPageForConfig(
    SearchConfig config, {
    String? url,
    String? prevGid,
    String? nextGid,
    DateTime? seek,
    HtmlParser<GalleryPageInfo>? parser,
  }) async {
    requested = config;
    return GalleryPageInfo(galleries: []);
  }
}

class _Log extends LogService {
  final errors = <(Object, Object?)>[];
  final warnings = <Object>[];

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => errors.add((msg, error));

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) => warnings.add(msg);

  @override
  void info(Object msg, [bool withStack = false]) {}
}
