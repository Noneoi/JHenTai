import 'dart:async';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_filter.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    final original = log;
    log = _QuietLog();
    addTearDown(() => log = original);
  });

  test('keyword and exact namespace matching use only the listed fields', () {
    final page = _parse(
      _html([
        _row(1, 'SUN\u00a0  Atlas', tags: ['artist:Rose Valley', 'language:english']),
        _row(2, 'Language:English Atlas', tags: []),
      ]),
    );
    final [tagged, untagged] = page.galleries;
    tagged.tags['artist']!.single.tagData = const TagData(namespace: 'artist', key: 'Rose Valley', translatedNamespace: '作者', tagName: '玫瑰谷');

    for (final keyword in ['atlas', ' "sun atlas" ', 'rose', '玫瑰']) {
      expect(RanklistFilter.parse(keyword)!.matches(tagged), isTrue, reason: keyword);
    }
    for (final tag in ['ARTIST:rose valley', ' a : " ROSE\t  Valley\$" ', 'artist:"rose valley"\$', '作者:玫瑰谷', 'l:ENGLISH']) {
      expect(RanklistFilter.parse(tag)!.matches(tagged), isTrue, reason: tag);
    }
    for (final absent in ['artist:rose', 'artist:玫瑰', 'group:rose valley', 'language:eng', 'other:atlas', 'sun rose']) {
      expect(RanklistFilter.parse(absent)!.matches(tagged), isFalse, reason: absent);
    }
    expect(RanklistFilter.parse('language:english')!.matches(untagged), isFalse);
    expect(RanklistFilter.parse('"language:english"')!.matches(untagged), isTrue);
    expect(RanklistFilter.parse(' -language:english ')!.exclude, isTrue);
    expect(RanklistFilter.parse(' "-Atlas" ')!.exclude, isFalse);
    for (final invalid in ['  ', '-', ':blue', 'artist:', 'artist:"\$"', '"unterminated']) {
      expect(RanklistFilter.parse(invalid), isNull, reason: invalid);
    }
  });

  test('rank parsing preserves source ranks, order, and pagination independently of row indexes', () {
    final html = _html(
      [
        _row(18, 'Field Notes', rank: '51'),
        _row(20, 'Sun Atlas', rank: '56', tags: ['language:english']),
        _row(21, 'Unprinted Rank', rank: null),
        _row(22, 'Last Entry', rank: '10,000'),
      ],
      prev: 0,
      next: 2,
      pageCount: 200,
    );
    final page = _parse(html);
    expect(page.galleries.map((gallery) => gallery.gid), [18, 20, 21, 22]);
    expect(page.galleries.map((gallery) => page.ranks[gallery]), [51, 56, null, 10000]);
    expect(page.galleries.first.tags, isEmpty);
    expect((page.pageCount, page.prevPageIndex, page.nextPageIndex), (200, 0, 2));

    final dashboard = EHSpiderParser.ranklistPage2GalleryPageInfo(Headers(), html);
    expect(dashboard.length, 4);
    expect((dashboard.first as List<Gallery>).map((gallery) => gallery.gid), [18, 20, 21, 22]);
  });

  test('ranks stay attached to the parsed gallery objects across isolates', () async {
    final html = _html([_row(20, 'Sun Atlas', rank: '56')]);
    final parser = EHSpiderParser.ranklistParserFor(RanklistType.day.siteParameter, 0);
    final page = await Isolate.run(() => parser(Headers(), html));
    expect(page.ranks[page.galleries.single], 56);
  });

  test('a filtered-out page can load the following page and clearing restores all loaded rows', () async {
    final first = _html([_row(1, 'Cedar Map'), _row(2, 'Atlas')], next: 1);
    final second = _html([
      _row(51, 'Sun Atlas', rank: '51', tags: ['language:english']),
      _row(52, 'Cedar Notes', rank: '53', tags: ['other:atlas', 'language:english']),
      _row(53, 'Atlas Sketch', rank: '54', tags: ['language:english', 'other:rough draft']),
      _row(54, 'Atlas Supplement', rank: '55'),
    ], prev: 0);
    final logic = _FixtureRanklistLogic((_, page) => page == 0 ? first : second);
    addTearDown(logic.state.scrollController.dispose);

    await logic.loadMore();
    expect(logic.addFilter('atlas'), RanklistFilterAddResult.added);
    expect(logic.addFilter('language:english'), RanklistFilterAddResult.added);
    expect(logic.addFilter(' L : " English\$" '), RanklistFilterAddResult.duplicate);
    expect(logic.addFilter('other:rough draft', exclude: true), RanklistFilterAddResult.added);
    expect(logic.state.visibleGalleries, isEmpty);
    expect(logic.state.loadingState, LoadingState.idle);
    expect(logic.state.nextPageIndexToLoad, 1);
    await logic.handleAutomaticLoadMore();
    expect(logic.calls, [(RanklistType.day, 0)]);

    await logic.loadMore();
    expect(_visibleRanks(logic), [51, 53]);
    expect(logic.state.loadingState, LoadingState.noMore);
    await logic.loadMore();
    expect(logic.calls, [(RanklistType.day, 0), (RanklistType.day, 1)]);

    logic.removeFilter(logic.state.filters.last);
    expect(_visibleRanks(logic), [51, 53, 54]);
    logic.clearFilters();
    expect(logic.state.visibleGalleries, same(logic.state.galleries));
    expect(_visibleRanks(logic), [1, 2, 51, 53, 54, 55]);
    logic.addFilter('-language:english');
    expect(_visibleRanks(logic), [1, 2, 55]);
    logic.clearFilters();
    expect(logic.calls.length, 2);
  });

  test('jump, previous page, refresh and all four ranklist periods keep the manual filters', () async {
    var refreshCount = 0;
    final logic = _FixtureRanklistLogic((type, index) {
      if (index == 1) {
        return _html([_row(51, 'Atlas Section', rank: '51')], prev: 0);
      }
      return _html([_row(++refreshCount, '${type.name} Atlas', rank: '1')], next: 1);
    });
    addTearDown(logic.state.scrollController.dispose);

    logic.addFilter('atlas');
    await logic.loadMore();
    expect(_visibleRanks(logic), [1]);
    await logic.jumpPageByIndex(1);
    expect(_visibleRanks(logic), [51]);
    expect(logic.state.prevPageIndexToLoad, 0);
    await logic.handlePullDown();
    expect(_visibleRanks(logic), [1, 51]);
    expect(logic.state.loadingState, LoadingState.noMore);
    await logic.handlePullDown();
    expect(logic.state.visibleGalleries.single.gid, 3);
    expect(logic.state.nextPageIndexToLoad, 1);

    for (final type in [RanklistType.month, RanklistType.year, RanklistType.allTime]) {
      await logic.handleChangeRanklist(type);
      expect(logic.state.ranklistType, type);
      expect(logic.state.filters.single.label, 'atlas');
      expect(logic.state.visibleGalleries.single.title, '${type.name} Atlas');
      expect(_visibleRanks(logic), [1]);
    }
    expect(logic.calls, [
      (RanklistType.day, 0),
      (RanklistType.day, 1),
      (RanklistType.day, 0),
      (RanklistType.day, 0),
      (RanklistType.month, 0),
      (RanklistType.year, 0),
      (RanklistType.allTime, 0),
    ]);
  });

  test('edits during a refresh apply to the replacement rows and page requests cannot overlap', () async {
    final refresh = Completer<String>();
    int calls = 0;
    final logic = _FixtureRanklistLogic((_, page) {
      expect(page, 0);
      if (++calls == 1) {
        return _html([_row(1, 'Atlas')], next: 1);
      }
      return refresh.future;
    });
    addTearDown(logic.state.scrollController.dispose);

    await logic.loadMore();
    logic.addFilter('atlas');
    expect(_visibleRanks(logic), [1]);
    final pending = logic.handleRefresh();
    expect(logic.state.refreshState, LoadingState.loading);
    await logic.loadMore();
    await logic.jumpPageByIndex(1);
    await logic.handleChangeRanklist(RanklistType.month);
    expect(logic.calls, [(RanklistType.day, 0), (RanklistType.day, 0)]);

    logic.clearFilters();
    logic.addFilter('cedar');
    expect(logic.state.visibleGalleries, isEmpty);
    refresh.complete(_html([_row(2, 'Cedar Atlas', rank: '6')], next: 1));
    await pending;
    expect(_visibleRanks(logic), [6]);
    expect(logic.state.ranklistType, RanklistType.day);
    expect(logic.state.refreshState, LoadingState.idle);
  });

  test('retry after a failed jump uses the same site page and restores its cursors', () async {
    var shouldFail = true;
    final logic = _FixtureRanklistLogic((_, page) {
      if (page == 0) {
        return _html([_row(1, 'Atlas')], next: 1, pageCount: 6);
      }
      if (shouldFail) {
        shouldFail = false;
        throw StateError('synthetic parse failure');
      }
      return _html([_row(204, 'Atlas Map', rank: '204')], prev: 3, next: 5, pageCount: 6);
    });
    addTearDown(logic.state.scrollController.dispose);

    logic.addFilter('atlas');
    await logic.loadMore();
    await logic.jumpPageByIndex(4);
    expect(logic.state.loadingState, LoadingState.error);
    expect(logic.state.visibleGalleries, isEmpty);
    expect(logic.state.nextPageIndexToLoad, 4);

    await logic.loadMore();
    expect(logic.calls.map((call) => call.$2), [0, 4, 4]);
    expect((logic.state.prevPageIndexToLoad, logic.state.nextPageIndexToLoad), (3, 5));
    expect(_visibleRanks(logic), [204]);
  });
}

class _FixtureRanklistLogic extends RanklistPageLogic {
  final FutureOr<String> Function(RanklistType, int) load;
  final calls = <(RanklistType, int)>[];

  _FixtureRanklistLogic(this.load);

  @override
  bool get usesRanklistFill => false;

  @override
  Future<RanklistPageInfo> requestRanklistPage(
    RanklistType type,
    int pageIndex, {
    CancelToken? cancelToken,
    bool allowAfterCooldown = false,
    bool recheckNetwork = false,
    void Function(bool waiting, DateTime? until)? onWaitChanged,
  }) async {
    calls.add((type, pageIndex));
    return _parse(await load(type, pageIndex));
  }

  @override
  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) async => galleries;
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}

List<int?> _visibleRanks(RanklistPageLogic logic) => logic.state.visibleGalleries.map(logic.state.rankOf).toList();

RanklistPageInfo _parse(String html) => EHSpiderParser.ranklistPageWithRanks(Headers(), html);

typedef _Row = ({int gid, String title, String? rank, List<String> tags});

_Row _row(int gid, String title, {String? rank = 'gid', List<String> tags = const []}) =>
    (gid: gid, title: title, rank: rank == 'gid' ? '$gid' : rank, tags: tags);

String _html(List<_Row> rows, {int? prev, int? next, int pageCount = 2}) => '''
<table class="ptt"><tr>
  <td>${prev == null ? '‹' : '<a href="?tl=15${prev == 0 ? '' : '&amp;p=$prev'}">‹</a>'}</td>
  <td><a href="?tl=15&amp;p=${pageCount - 1}">$pageCount</a></td>
  <td>${next == null ? '›' : '<a href="?tl=15&amp;p=$next">›</a>'}</td>
</tr></table>
<table class="itg gltc">
  <tr><th>Rank</th><th>Category</th><th>Cover</th><th>Title</th><th>Info</th></tr>
  <tr><td colspan="5">Advertisement</td></tr>
  ${rows.map((row) => '''
  <tr>
    <td><p>${row.rank == null ? '' : '#${row.rank}'}</p><p>12,345</p></td>
    <td class="gl1c glcat"><span class="cn">Non-H</span></td>
    <td class="gl2c"><div class="glthumb"><div><img src="https://example.invalid/cover.jpg" style="height:100px;width:80px"></div></div>
      <div><div class="ir" style="background-position:-16px -1px;opacity:1"></div></div>
    </td>
    <td class="gl3c glname"><a href="https://e-hentai.org/g/${row.gid}/0000000000/"><div class="glink">${row.title}</div></a>
      ${row.tags.map((tag) => '<div class="gt" title="$tag"></div>').join()}
    </td>
    <td class="gl4c glhide"><div></div><div>12 pages</div></td>
  </tr>''').join()}
</table>
''';
