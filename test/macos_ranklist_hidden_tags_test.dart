import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/pages/setting/eh/tagsets/tag_sets_page_logic.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/ranklist_pages.dart';
import 'fixtures/ranklist_screen.dart';

void main() {
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late _TagsRequest network;

  setUp(() {
    final oldUser = userSetting;
    final oldTags = myTagsSetting;
    final oldRequest = ehRequest;
    userSetting = UserSetting()..ipbMemberId.value = 40;
    ehRequest = network = _TagsRequest();
    myTagsSetting = MyTagsSetting();
    addTearDown(() {
      myTagsSetting = oldTags;
      ehRequest = oldRequest;
      userSetting = oldUser;
    });
  });

  test('a row without an intact namespace and key is still a valid ranked gallery', () {
    final html = fixtureRanklistHtml(RanklistType.day, 0, 1, [(19, 'Field notes', 'sample')]);
    final page = EHSpiderParser.ranklistPageWithRanks(Headers(), html.replaceFirst('language:sample', 'sample'));
    expect(page.ranks[page.galleries.single], 19);
    expect(page.galleries.single.tags, isEmpty);
  });

  testWidgets('only listed, explicitly hidden identities apply, including a late settings read and the original ranks', (t) async {
    await myTagsSetting.doInitBean();
    final logic = await pumpRanklistFixture(t, width: 380);
    final state = logic.state;
    final rows = state.galleries;
    rows[2].tags.values.single.single.tagData = const TagData(namespace: 'language', key: 'other', tagName: 'english', translatedNamespace: 'language');
    rows[4].tags.values.single.single.tagData = const TagData(namespace: 'artist', key: 'english');
    rows[6].tags.values.single.single.tagData = const TagData(namespace: 'language', key: 'short story');
    await tapRankControl(t, find.text('rankHiddenTags'.tr));
    expect(state.useHiddenTags, isTrue);
    expect(network.calls, isEmpty);
    expect(logic.visibleGalleries, hasLength(50));

    network.reply = (_) async => _page('l:english', enabled: false);
    await myTagsSetting.refreshOnlineTagSets(2);
    network.reply = (_) async => _page('language:english', hidden: false);
    await myTagsSetting.refreshOnlineTagSets(3);
    expect(logic.visibleGalleries, hasLength(50));

    final editor = TagSetsLogic();
    addTearDown(editor.state.searchController.dispose);
    network.reply = (_) async => _page(' LANG : ENGLISH ');
    await editor.getCurrentTagSet();
    await pumpRankFrames(t);
    expect(logic.visibleGalleries.take(6).map(state.rankOf), [2, 3, 4, 5, 6, 7]);
    expect(rankLabel(2), findsOneWidget);
    expect(rankLabel(1), findsNothing);
    expect(network.calls, [2, 3, 1]);
    expect(logic.requests, [(RanklistType.day, 0)]);

    network.reply = (_) async => _page('language:Short  STORY');
    await myTagsSetting.refreshOnlineTagSets(4);
    expect(logic.visibleGalleries.map(state.rankOf), isNot(contains(7)));
    expect(rows.every((row) => !row.blockedByLocalRules), isTrue);
    await submitRankFilter(t, 'River');
    expect(logic.visibleGalleries.map(state.rankOf), [51, 52]);
    if (state.filterStatus != RanklistFilterStatus.complete) {
      await tapRankControl(t, find.text('rankCheckAll'.tr));
    }
    network.reply = (_) async => _page('language:chinese');
    await myTagsSetting.refreshOnlineTagSets(5);
    await pumpRankFrames(t);
    expect(state.filterStatus, RanklistFilterStatus.complete);
    expect(logic.visibleGalleries, isEmpty);
    expect(find.text('rankNoMatchesComplete'.tr, skipOffstage: false), findsOneWidget);
    await tapRankControl(t, find.text('rankHiddenTags'.tr));
    expect(logic.visibleGalleries.map(state.rankOf), [51, 52]);
    expect(state.filters.single.label, 'River');
    expect(logic.requests.map((entry) => entry.$2), [0, 1, 2]);
    expect(network.calls, [2, 3, 1, 4, 5]);
  }, variant: mac);

  testWidgets('an entirely hidden page can continue and recover without an automatic request', (t) async {
    await myTagsSetting.doInitBean();
    network.reply = (_) async => _page('language:english');
    await myTagsSetting.refreshOnlineTagSets(1);
    final fixture = FixtureRanklistLogic(
      pageCount: 2,
      rowsOnPage: (_, page) => page == 0 ? List.generate(20, (i) => (i + 1, 'Book $i', 'english')) : [(51, 'Atlas', '')],
    );
    final logic = await pumpRanklistFixture(t, fixture: fixture, width: 480);
    await tapRankControl(t, find.text('rankHiddenTags'.tr));
    expect(find.text('rankAllHidden'.tr), findsOneWidget);
    expect(logic.requests, hasLength(1));
    await tapRankControl(t, find.text('rankNextPage'.tr));
    expect(rankLabel(51), findsOneWidget);
    expect(logic.requests, hasLength(2));
    await tapRankControl(t, find.text('rankHiddenTags'.tr));
    expect(logic.visibleGalleries, hasLength(21));
    expect(network.calls, [1]);
  }, variant: mac);

  for (final editorFirst in [false, true]) {
    testWidgets('overlapping settings and full refresh load other sets once, editor first: $editorFirst', (t) async {
      await myTagsSetting.doInitBean();
      final logic = await pumpRanklistFixture(t);
      await tapRankControl(t, find.text('rankHiddenTags'.tr));
      final editor = TagSetsLogic();
      addTearDown(editor.state.searchController.dispose);
      final first = Completer<String>();
      final latest = Completer<String>();
      final other = Completer<String>();
      network.reply = (number) => switch (number) {
            1 => network.calls.length == 1 ? first.future : latest.future,
            2 => other.future,
            3 => Future.value(_page('artist:paper')),
            _ => throw StateError('Unexpected tag set'),
          };
      final batch = myTagsSetting.refreshAllOnlineTagSets();
      final editing = editor.getCurrentTagSet();
      await myTagsSetting.refreshOnlineTagSets(3);
      expect(network.calls, [1, 1, 3]);

      void finishBatch() => first.complete(_page('language:english', sets: [1, 2, 3]));
      void finishEditor() => latest.complete(_page('language:chinese', sets: [1, 2, 3]));
      if (editorFirst) {
        finishEditor();
        await editing;
        finishBatch();
      } else {
        finishBatch();
        await batch;
        expect(myTagsSetting.onlineTags[1], isNull);
        finishEditor();
      }
      await Future.wait([batch, editing]);
      expect(editor.state.tags.single.tagData.key, 'chinese');
      expect(myTagsSetting.onlineTags[1]!.tags.single.tagData.key, 'chinese');
      expect(logic.visibleGalleries, hasLength(50));
      expect(network.calls, [1, 1, 3, 2]);
      other.complete(_page('language:english'));
      await pumpRankFrames(t);
      expect(logic.visibleGalleries, hasLength(25));
      expect(rankLabel(1), findsNothing);
      expect(rankLabel(2), findsOneWidget);
      expect(logic.requests, [(RanklistType.day, 0)]);
    }, variant: mac);
  }

  testWidgets('a failed full read leaves discovery to its overlapping settings page', (t) async {
    await myTagsSetting.doInitBean();
    final logic = await pumpRanklistFixture(t);
    await tapRankControl(t, find.text('rankHiddenTags'.tr));
    final editor = TagSetsLogic();
    addTearDown(editor.state.searchController.dispose);
    final first = Completer<String>();
    final latest = Completer<String>();
    network.reply = (_) => first.future;
    final batch = myTagsSetting.refreshAllOnlineTagSets();
    network.reply = (number) => number == 1 ? latest.future : Future.value(_page('language:english'));
    final editing = editor.getCurrentTagSet();
    first.completeError(StateError('older read failed'));
    await batch;
    expect(network.calls, [1, 1]);
    latest.complete(_page('language:chinese', sets: [1, 2, 2]));
    await editing;
    await pumpRankFrames(t);
    expect(network.calls, [1, 1, 2]);
    expect(myTagsSetting.onlineTags[1]!.tags.single.tagData.key, 'chinese');
    expect(logic.visibleGalleries, hasLength(25));
    expect(rankLabel(1), findsNothing);
    expect(rankLabel(2), findsOneWidget);
    expect(logic.requests, [(RanklistType.day, 0)]);
  }, variant: mac);

  testWidgets('a failed newer read allows discovery but cannot restore the older contents of set 1', (t) async {
    final first = Completer<String>();
    network.reply = (_) => first.future;
    final batch = myTagsSetting.refreshAllOnlineTagSets();
    network.reply = (number) async {
      if (number == 1) {
        throw StateError('settings read failed');
      }
      return _page('language:english');
    };
    await expectLater(myTagsSetting.readOnlineTagSet(1), throwsStateError);
    first.complete(_page('language:chinese', sets: [1, 2]));
    await batch;
    await t.pump();
    expect(network.calls, [1, 1, 2]);
    expect(myTagsSetting.onlineTags.keys, [2]);
  }, variant: mac);

  for (final editorFirst in [false, true]) {
    testWidgets('two failed reads leave subsequent single reads independent, editor first: $editorFirst', (t) async {
      final first = Completer<String>();
      final latest = Completer<String>();
      network.reply = (_) => first.future;
      final batch = myTagsSetting.refreshAllOnlineTagSets();
      network.reply = (_) => latest.future;
      final editing = expectLater(myTagsSetting.readOnlineTagSet(1), throwsStateError);
      if (editorFirst) {
        latest.completeError(StateError('settings read failed'));
        await editing;
        first.completeError(StateError('older read failed'));
      } else {
        first.completeError(StateError('older read failed'));
        await batch;
        latest.completeError(StateError('settings read failed'));
      }
      await Future.wait([batch, editing]);
      network.reply = (_) async => _page('language:english', sets: [1, 2]);
      await myTagsSetting.readOnlineTagSet(1);
      expect(network.calls, [1, 1, 1]);
    }, variant: mac);
  }

  testWidgets('a later single read does not restart a completed refresh with no set list', (t) async {
    network.reply = (_) async => _page('language:english');
    await myTagsSetting.refreshAllOnlineTagSets();
    network.reply = (_) async => _page('language:chinese', sets: [1, 2]);
    await myTagsSetting.readOnlineTagSet(1);
    expect(network.calls, [1, 1]);
  }, variant: mac);

  testWidgets('a late set list cannot start requests in another account or replace its pending full refresh', (t) async {
    await myTagsSetting.doInitBean();
    final logic = await pumpRanklistFixture(t);
    await tapRankControl(t, find.text('rankHiddenTags'.tr));
    final old = Completer<String>();
    final current = Completer<String>();
    network.reply = (_) => old.future;
    final batch = myTagsSetting.refreshAllOnlineTagSets();
    network.reply = (number) => number == 1 ? current.future : Future.value(_page('language:english'));
    userSetting.ipbMemberId.value = 41;
    await pumpRankFrames(t);
    old.complete(_page('language:english', sets: [1, 7]));
    await batch;
    expect(network.calls, [1, 1]);
    expect(myTagsSetting.onlineTags, isEmpty);
    current.complete(_page('language:chinese', sets: [1, 2]));
    await pumpRankFrames(t);
    expect(network.calls, [1, 1, 2]);
    expect(logic.visibleGalleries, hasLength(25));
  }, variant: mac);

  testWidgets('a completed empty ranking shows an empty state without filtering or extra requests', (t) async {
    final logic = await pumpRanklistFixture(t, fixture: FixtureRanklistLogic(pageCount: 1, rowsOnPage: (_, __) => []));
    expect(find.text('noData'.tr), findsOneWidget);
    expect(find.text('rankAllHidden'.tr), findsNothing);
    expect(find.text('rankNextPage'.tr), findsNothing);
    expect(logic.requests, [(RanklistType.day, 0)]);
  }, variant: mac);

  testWidgets('newer reads, a failed read, account change, sign out and cookie rotation discard stale hidden tags', (t) async {
    await myTagsSetting.doInitBean();
    final logic = await pumpRanklistFixture(t);
    final tags = myTagsSetting;
    await tapRankControl(t, find.text('rankHiddenTags'.tr));
    final older = Completer<String>();
    network.reply = (_) => older.future;
    final stale = tags.refreshOnlineTagSets(1);
    network.reply = (_) async => _page('language:english');
    await tags.refreshOnlineTagSets(1);
    older.complete(_page('language:chinese'));
    await stale;
    expect(logic.visibleGalleries, hasLength(25));

    network.reply = (_) async => 'malformed';
    await expectLater(tags.readOnlineTagSet(1), throwsA(anything));
    expect(logic.visibleGalleries, hasLength(50));

    final beforeSwitch = Completer<String>();
    network.reply = (_) => beforeSwitch.future;
    final inFlight = tags.refreshAllOnlineTagSets();
    final afterSwitch = Completer<String>();
    network.reply = (_) => afterSwitch.future;
    userSetting.ipbMemberId.value = 41;
    await pumpRankFrames(t);
    beforeSwitch.complete(_page('language:english'));
    await inFlight;
    expect(tags.onlineTags, isEmpty);
    afterSwitch.complete(_page('language:english'));
    await pumpRankFrames(t);
    expect(logic.visibleGalleries, hasLength(25));

    final late = Completer<String>();
    network.reply = (_) => late.future;
    final pending = tags.refreshOnlineTagSets(3);
    network.ranklistAccountRevision.value++;
    await pumpRankFrames(t);
    expect(tags.onlineTags, isEmpty);
    expect(logic.visibleGalleries, hasLength(50));
    network.matchesCurrentAccount = false;
    final readsBeforeMismatch = network.calls.length;
    await tags.refreshOnlineTagSets(1);
    expect(network.calls, hasLength(readsBeforeMismatch));
    userSetting.ipbMemberId.value = null;
    late.complete(_page('language:english'));
    await pending;
    await pumpRankFrames(t);
    expect(tags.onlineTags, isEmpty);
    expect(logic.state.useHiddenTags, isFalse);
    expect(find.byTooltip('needLoginToOperate'.tr), findsOneWidget);
    expect(t.takeException(), isNull);
  }, variant: mac);
}

class _TagsRequest extends EHRequest {
  @override
  bool matchesCurrentAccount = true;

  final calls = <int>[];
  late Future<String> Function(int) reply;

  @override
  Future<T> requestMyTagsPage<T>({int tagSetNo = 1, required HtmlParser<T> parser}) async {
    calls.add(tagSetNo);
    return parser(Headers(), await reply(tagSetNo));
  }
}

String _page(String tag, {bool enabled = true, bool hidden = true, List<int> sets = const []}) => '''
<div id="outer"><div></div><script>var apikey = "fixture";</script></div>
<div id="tagset_outer"><div><select>${sets.map((n) => '<option value="$n">Set $n</option>').join()}</select></div></div>
<input id="tagset_enable" ${enabled ? 'checked' : ''}>
<div id="usertags_outer"><div id="usertag_3">
<span id="tagpreview_3" title="$tag"></span>
<input id="taghide_3" ${hidden ? 'checked' : ''}><input id="tagweight_3" value="-10">
</div></div>''';
