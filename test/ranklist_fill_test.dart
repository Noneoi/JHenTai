import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/ranklist_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    final previous = log;
    log = _QuietLog();
    addTearDown(() => log = previous);
  });

  test('one viewport demand stops after three new pages and requires another genuine scroll gesture', () async {
    final logic = _logic((type, page) => _page(type, page, 9, title: page >= 4 ? 'Atlas' : 'Notes'));
    await logic.loadMore();
    final revision = logic.state.filterRevision;
    logic.addFilter('Atlas');
    logic.reportRanklistViewport(logic.owner, minimumMatches: 1, revision: revision);
    expect(logic.indexes, [0]);

    logic.viewport(1);
    await _settle();
    expect(logic.indexes, [0, 1, 2, 3]);
    expect(logic.state.filterStatus, RanklistFilterStatus.awaitingScroll);
    for (final size in [1, 3, 2, 1]) {
      logic.viewport(size);
      await logic.handleAutomaticLoadMore();
    }
    await logic.requestMoreRanklistMatches(logic.owner, gestureId: 0, revision: revision);
    expect(logic.indexes, [0, 1, 2, 3]);
    await logic.scrollToEnd(1);
    await logic.scrollToEnd(1);
    expect(logic.indexes, [0, 1, 2, 3, 4]);
    expect(logic.visibleRanks, [207]);
    expect(logic.state.filterStatus, RanklistFilterStatus.idle);
    expect(logic.manualPreparations, 1);
    expect(logic.scanPreparations, 4);
  });

  test('cached and locally eligible matches determine when the first screen is full', () async {
    final logic = _logic((type, page) => _page(type, page, 7, title: page == 1 ? 'Blocked Atlas' : 'Atlas'));
    await logic.loadMore();
    logic.addFilter('Atlas');
    logic.viewport(1);
    expect(logic.visibleRanks, [7]);
    expect(logic.indexes, [0]);

    await logic.scrollToEnd(1);
    expect(logic.visibleRanks, [7, 107]);
    expect(logic.indexes, [0, 1, 2]);
    logic.removeFilter(logic.state.filters.single);
    logic.addFilter('Notes', exclude: true);
    logic.viewport(1);
    await _settle();
    expect(logic.visibleRanks, [7, 107]);
    expect(logic.indexes, [0, 1, 2]);
  });

  test('a scan after a jump covers earlier gaps, counts an empty page and publishes actual ranks in site order', () async {
    final third = Completer<RanklistPageInfo>();
    final logic = _logic((type, page) {
      if (page == 3) {
        return third.future;
      }
      return _page(type, page, 6, title: page == 1 ? null : 'Atlas', cursors: page != 1);
    });
    await logic.loadMore();
    await logic.jumpPageByIndex(4);
    logic.addFilter('Atlas');
    expect(logic.visibleRanks, [207]);

    final scan = logic.startFullRanklistScan(logic.owner);
    await _settle();
    expect(logic.indexes, [0, 4, 1, 2, 3]);
    expect(logic.state.scannedPageCount, 4);
    expect(logic.state.totalRanklistPages, 6);
    expect(logic.visibleRanks, [7, 107, 207]);
    expect(logic.state.filterStatus, RanklistFilterStatus.scanning);
    third.complete(_page(RanklistType.day, 3, 6));
    await scan;
    expect(logic.visibleRanks, [7, 107, 157, 207, 257]);
    expect(logic.state.filterStatus, RanklistFilterStatus.complete);

    logic.removeFilter(logic.state.filters.single);
    await logic.loadBefore();
    expect(logic.visibleRanks, [157, 207]);
    logic.addFilter('Atlas');
    await logic.startFullRanklistScan(logic.owner);
    expect(logic.indexes, [0, 4, 1, 2, 3, 5]);
    expect(logic.state.scannedPageCount, 6);
    expect(logic.visibleRanks, [7, 107, 157, 207, 257]);
  });

  test('stop discards a late response and restarting an all-pages scan reuses fully accepted pages', () async {
    final late = Completer<RanklistPageInfo>();
    var delayed = false;
    final logic = _logic((type, page) {
      if (page == 2 && !delayed) {
        delayed = true;
        return late.future;
      }
      return _page(type, page, 4);
    });
    await logic.loadMore();
    logic.addFilter('Atlas');
    final first = logic.startFullRanklistScan(logic.owner);
    await _settle();
    expect(logic.indexes, [0, 1, 2]);
    final stopped = logic.calls.last.token!;
    logic.stopRanklistScan(logic.owner);
    expect(stopped.isCancelled, isTrue);
    expect(logic.state.filterStatus, RanklistFilterStatus.paused);
    expect(logic.visibleRanks, [7, 57]);

    await logic.startFullRanklistScan(logic.owner);
    late.complete(_page(RanklistType.day, 2, 4, title: 'Late'));
    await first;
    expect(logic.indexes, [0, 1, 2, 2, 3]);
    expect(logic.state.filterStatus, RanklistFilterStatus.complete);
    expect(logic.visibleRanks, [7, 57, 107, 157]);
  });

  test('new conditions, owners and periods invalidate old callbacks without losing accepted pages in the same period', () async {
    final late = Completer<RanklistPageInfo>();
    final logic = _logic((type, page) {
      if (type == RanklistType.day && page == 2) {
        return late.future;
      }
      return _page(type, page, 5, title: type == RanklistType.day ? 'Atlas' : 'Map');
    });
    await logic.loadMore();
    logic.addFilter('Atlas');
    logic.viewport(3);
    await _settle();
    expect(logic.visibleRanks, [7, 57]);
    final old = logic.calls.last.token!;
    final revision = logic.state.filterRevision;

    logic.addFilter('Map', exclude: true);
    logic.viewport(1);
    expect(old.isCancelled, isTrue);
    expect(logic.visibleRanks, [7, 57]);
    await logic.requestMoreRanklistMatches(logic.owner, gestureId: 1, revision: revision);
    logic.setRanklistVisibility(logic.owner, visible: false);
    await logic.startFullRanklistScan(logic.owner);
    expect(logic.indexes, [0, 1, 2]);

    final newOwner = Object();
    logic.setRanklistVisibility(newOwner, visible: true);
    logic.setRanklistVisibility(logic.owner, visible: false);
    await logic.handleChangeRanklist(RanklistType.month);
    late.complete(_page(RanklistType.day, 2, 5));
    await _settle();
    expect(logic.calls.map((call) => (call.type, call.index)), [
      (RanklistType.day, 0),
      (RanklistType.day, 1),
      (RanklistType.day, 2),
      (RanklistType.month, 0),
    ]);
    expect(logic.state.scannedPageCount, 1);
    expect(logic.visibleRanks, isEmpty);
  });

  test('backgrounding cancels a wait and foregrounding does not extend an interrupted demand', () async {
    final waiting = Completer<RanklistPageInfo>();
    final logic = _logic((type, page) {
      if (page == 0) {
        return _page(type, page, 3, title: 'First');
      }
      return waiting.future;
    });
    await logic.loadMore();
    logic.addFilter('Atlas');
    logic.viewport(1);
    await _settle();
    final active = logic.calls.last;
    final until = DateTime.utc(2026, 1, 1);
    active.onWaitChanged!(true, until);
    expect(logic.state.waitingForRanklistRequest, isTrue);
    expect(logic.state.ranklistRequestReadyAt, until);
    logic.didChangeAppLifecycleState(AppLifecycleState.hidden);
    expect(active.token!.isCancelled, isTrue);
    expect(logic.state.waitingForRanklistRequest, isFalse);
    expect(logic.state.filterStatus, RanklistFilterStatus.paused);
    logic.didChangeAppLifecycleState(AppLifecycleState.resumed);
    logic.viewport(2);
    waiting.complete(_page(RanklistType.day, 1, 3));
    await _settle();
    expect(logic.indexes, [0, 1]);
    expect(logic.visibleRanks, isEmpty);
  });

  test('account change invalidates the page cache and cancels a hidden owner', () async {
    final oldRequest = ehRequest;
    ehRequest = EHRequest();
    addTearDown(() => ehRequest = oldRequest);
    var load = 0;
    final logic = _FixtureLogic((type, page) => _page(type, page, 1, gid: ++load, title: 'Atlas'));
    addTearDown(logic.onClose);
    await logic.onInit();
    logic.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await _settle();
    expect(logic.indexes, isEmpty);
    logic.setRanklistVisibility(logic.owner, visible: true);
    await _settle();
    expect(logic.state.galleries.single.gid, 1);
    logic.addFilter('Atlas');
    logic.setRanklistVisibility(logic.owner, visible: false);
    ehRequest.ranklistAccountRevision.value++;
    await _settle();
    expect(logic.visibleRanks, isEmpty);
    expect(logic.indexes, [0]);

    logic.setRanklistVisibility(logic.owner, visible: true);
    await _settle();
    expect(logic.state.visibleGalleries.single.gid, 2);
    expect(logic.indexes, [0, 0]);
  });

  test('failed jump and refresh preserve visible results, and an accepted refresh replaces the cache', () async {
    var failure = true;
    var first = true;
    final logic = _logic((type, page) {
      if (!first && failure) {
        throw StateError('synthetic failure');
      }
      final gid = first ? 2 : page + 20;
      first = false;
      return _page(type, page, 4, gid: gid);
    });
    await logic.loadMore();
    logic.addFilter('Atlas');
    await logic.jumpPageByIndex(2);
    expect(logic.state.loadingState, LoadingState.error);
    expect(logic.state.visibleGalleries.single.gid, 2);
    failure = false;
    await logic.loadMore();
    expect(logic.indexes, [0, 2, 2]);
    expect(logic.visibleRanks, [107]);

    failure = true;
    await logic.handleRefresh();
    expect(logic.state.scannedPageCount, 2);
    expect(logic.visibleRanks, [107]);
    failure = false;
    await logic.handleRefresh();
    expect(logic.state.scannedPageCount, 1);
    expect(logic.state.visibleGalleries.single.gid, 20);
    await logic.jumpPageByIndex(2);
    expect(logic.indexes, [0, 2, 2, 0, 0, 2]);
  });

  for (final (message, respond) in <(String, RanklistPageInfo Function(RanklistType, int))>[
    ('a repeated page', (type, page) => _page(type, page, 4, gid: 1)),
    ('a self-referencing cursor', (type, page) => _page(type, page, 4, next: page)),
    ('an out-of-range cursor', (type, page) => _page(type, page, 4, next: 4)),
    ('a different current-page marker', (type, page) => _page(type, page, 4, selected: 0)),
    ('a different ranking period', (type, page) => _page(type, page, 4, period: RanklistType.year.siteParameter)),
    ('a changing total', (type, page) => _page(type, page, 5)),
    ('missing pagination', (type, page) => _page(type, page, 4, pagination: false)),
    ('a verification page', (type, page) => EHSpiderParser.ranklistParserFor(type.siteParameter, page)(Headers(), '<p>Verify your browser</p>')),
    (
      'a transport timeout',
      (type, page) => throw DioException.connectionTimeout(
            timeout: const Duration(seconds: 5),
            requestOptions: RequestOptions(path: '/toplist.php'),
          )
    ),
  ]) {
    test('full scan stops at $message and keeps the verified results', () async {
      final logic = _logic((type, page) => page == 0 ? _page(type, page, 4) : respond(type, page));
      await logic.loadMore();
      logic.addFilter('Atlas');
      await logic.startFullRanklistScan(logic.owner);
      expect(logic.state.filterStatus, RanklistFilterStatus.error);
      expect(logic.state.scannedPageCount, 1);
      expect(logic.indexes, [0, 1]);
      expect(logic.visibleRanks, [7]);
    });
  }

  test('without pagination, ordinary loading leaves the displayed page usable and whole scan reports incomplete coverage', () async {
    final logic = _logic((type, page) => _page(type, page, 4, pagination: false));
    await logic.loadMore();
    await logic.handleAutomaticLoadMore();
    expect(logic.state.loadingState, LoadingState.noMore);
    logic.addFilter('Atlas');
    await logic.startFullRanklistScan(logic.owner);
    expect(logic.state.filterStatus, RanklistFilterStatus.error);
    expect(logic.indexes, [0]);
    expect(logic.visibleRanks, [7]);
  });

  testWidgets('filter edits, refresh and reopening cannot break site cooldown, and expiry never starts a scan', (tester) async {
    final now = tester.binding.clock.now;
    final start = now();
    final gate = RanklistRequestGate(now: now, elapsed: () => now().difference(start));
    final networkPages = <int>[];
    final logic = _FixtureLogic((type, index) {
      networkPages.add(index);
      if (networkPages.length == 2) {
        final options = RequestOptions(path: '/toplist.php');
        throw DioException.badResponse(
          statusCode: 429,
          requestOptions: options,
          response: Response(requestOptions: options, statusCode: 429),
        );
      }
      return _page(type, index, 2);
    }, gate: gate);
    addTearDown(logic.state.scrollController.dispose);
    logic.setRanklistVisibility(logic.owner, visible: true);
    await logic.loadMore();
    logic.addFilter('Atlas');
    logic.viewport(2);
    expect(logic.state.waitingForRanklistRequest, isTrue);
    await tester.pump(RanklistSetting.defaults.requestInterval);
    expect(logic.state.filterStatus, RanklistFilterStatus.cooldown);
    expect(logic.visibleRanks, [7]);

    logic.clearFilters();
    logic.addFilter('Atlas');
    logic.viewport(2);
    await tester.pump();
    await logic.handleRefresh();
    expect(logic.state.refreshState, LoadingState.error);
    logic.setRanklistVisibility(logic.owner, visible: false);
    logic.setRanklistVisibility(logic.owner, visible: true);
    logic.viewport(2);
    await logic.startFullRanklistScan(logic.owner);
    expect(networkPages, [0, 1]);
    expect(logic.visibleRanks, [7]);
    await tester.pump(const Duration(minutes: 5));
    expect(networkPages, [0, 1]);
    await logic.startFullRanklistScan(logic.owner);
    expect(networkPages, [0, 1, 1]);
    expect(logic.visibleRanks, [7, 57]);
    expect(logic.state.filterStatus, RanklistFilterStatus.complete);
  });

  testWidgets('switching period and stopping while editing the interval release obsolete page requests', (tester) async {
    final settings = RanklistSetting();
    final now = tester.binding.clock.now;
    final start = now();
    final gate = RanklistRequestGate(timing: settings.timing, now: now, elapsed: () => now().difference(start));
    final sent = <(RanklistType, int)>[];
    final logic = _FixtureLogic((type, index) {
      sent.add((type, index));
      return _page(type, index, 3);
    }, gate: gate);
    addTearDown(logic.state.scrollController.dispose);
    logic.setRanklistVisibility(logic.owner, visible: true);
    await logic.loadMore();
    logic.addFilter('Atlas');
    logic.viewport(2);
    expect(logic.state.waitingForRanklistRequest, isTrue);
    await tester.pump(const Duration(seconds: 1));

    settings.applyBeanConfig('{"requestIntervalMs":500}');
    await logic.handleChangeRanklist(RanklistType.month);
    expect(sent, [(RanklistType.day, 0), (RanklistType.month, 0)]);
    expect(logic.state.waitingForRanklistRequest, isTrue);
    settings.applyBeanConfig('{"requestIntervalMs":1}');
    logic.stopRanklistScan(logic.owner);
    await tester.pump(const Duration(seconds: 10));
    expect(logic.state.waitingForRanklistRequest, isFalse);
    expect(sent, [(RanklistType.day, 0), (RanklistType.month, 0)]);
  });
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

typedef _Load = FutureOr<RanklistPageInfo> Function(RanklistType, int);
typedef _Call = ({RanklistType type, int index, CancelToken? token, void Function(bool, DateTime?)? onWaitChanged});

_FixtureLogic _logic(_Load load) {
  final logic = _FixtureLogic(load);
  logic.setRanklistVisibility(logic.owner, visible: true);
  addTearDown(logic.state.scrollController.dispose);
  return logic;
}

class _FixtureLogic extends RanklistPageLogic {
  _FixtureLogic(this.load, {this.gate});

  final _Load load;
  final RanklistRequestGate? gate;
  final owner = Object();
  final calls = <_Call>[];
  int manualPreparations = 0;
  int preparations = 0;
  int get scanPreparations => preparations - manualPreparations;

  List<int> get indexes => calls.map((call) => call.index).toList();
  List<int?> get visibleRanks => state.visibleGalleries.map(state.rankOf).toList();

  @override
  bool get usesRanklistFill => true;

  void viewport(int minimum) => reportRanklistViewport(owner, minimumMatches: minimum, revision: state.filterRevision);

  Future<void> scrollToEnd(int gestureId) => requestMoreRanklistMatches(owner, gestureId: gestureId, revision: state.filterRevision);

  @override
  Future<RanklistPageInfo> requestRanklistPage(
    RanklistType type,
    int pageIndex, {
    CancelToken? cancelToken,
    bool allowAfterCooldown = false,
    bool recheckNetwork = false,
    void Function(bool, DateTime?)? onWaitChanged,
  }) async {
    calls.add((type: type, index: pageIndex, token: cancelToken, onWaitChanged: onWaitChanged));
    final requestGate = gate;
    if (requestGate != null) {
      final response = await requestGate.request<RanklistPageInfo>(
        cancelToken: cancelToken!,
        allowAfterCooldown: allowAfterCooldown,
        onWaitChanged: onWaitChanged,
        send: () async => Response(
          requestOptions: RequestOptions(path: '/toplist.php'),
          statusCode: 200,
          data: await load(type, pageIndex),
        ),
      );
      return response.data!;
    }
    return load(type, pageIndex);
  }

  @override
  void preloadGalleryCoversIfEnabled(List<Gallery> galleries) {
    manualPreparations++;
  }

  @override
  Future<void> translateGalleryTagsIfNeeded(List<Gallery> galleries) async {
    preparations++;
  }

  @override
  Stream<GalleryBlockFilter> watchGalleryBlockRules() => Stream.value((galleries) => galleries.where((g) => !g.title.startsWith('Blocked')).toList());
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}

RanklistPageInfo _page(
  RanklistType type,
  int index,
  int count, {
  String? title = 'Atlas',
  int? gid,
  int? next,
  int? selected,
  int? period,
  bool cursors = true,
  bool pagination = true,
}) {
  gid ??= index + 1;
  final tl = period ?? type.siteParameter;
  String link(int page, Object label) => '<a href="toplist.php?tl=$tl&amp;p=$page">$label</a>';
  return EHSpiderParser.ranklistParserFor(type.siteParameter, index)(Headers(), '''
    ${pagination ? '''<table class="ptt"><tr>
      <td>${cursors && index > 0 ? link(index - 1, '‹') : '‹'}</td>
      <td class="ptds">${(selected ?? index) + 1}</td>
      <td>${link(count - 1, count)}</td>
      <td>${next != null || (cursors && index + 1 < count) ? link(next ?? index + 1, '›') : '›'}</td>
    </tr></table>''' : ''}
    <table class="itg gltc">
      <tr><th>Rank</th></tr>
      ${title == null ? '' : '''<tr>
        <td><p>#${index * 50 + 7}</p><p>12,345</p></td>
        <td class="gl1c"><span class="cn">Non-H</span></td>
        <td class="gl2c"><div class="glthumb"><div><img src="https://example.invalid/cover.jpg" style="height:100px;width:80px"></div></div>
          <div><div class="ir" style="background-position:-16px -1px"></div></div>
        </td>
        <td class="gl3c glname"><a href="https://e-hentai.org/g/$gid/0000000000/"><div class="glink">$title</div></a></td>
      </tr>'''}
    </table>''');
}
