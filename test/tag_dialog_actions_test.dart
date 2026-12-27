import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tag_set.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/eh_tag_bottom_sheet.dart';
import 'package:jhentai/src/widget/eh_tag_dialog.dart';
import 'package:jhentai/src/widget/eh_tag_edit_dialog.dart';
import 'package:jhentai/src/widget/eh_tag_set_dialog.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';

const _artist = TagData(namespace: 'artist', key: 'field notes', tagName: '田野手记', translatedNamespace: '作者');
const _group = TagData(namespace: 'group', key: 'field notes');
const _platforms = TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.android});
const _actions = ['tagActionAccurate', 'tagActionInaccurate', 'tagActionFollow', 'tagActionHide', 'tagActionTagSets'];

WatchedTag _tag(int id, {TagData data = _artist, bool watched = true, bool hidden = false}) =>
    WatchedTag(tagId: id, tagData: data, watched: watched, hidden: hidden, weight: 10);

void _set(int number, List<WatchedTag> tags) {
  myTagsSetting.onlineTags[number] = (enable: true, tagSetBackGroundColor: null, tags: tags);
}

Finder _action(String key) => find.widgetWithText(UIConfig.isMacOS ? TextButton : ListTile, key.tr, skipOffstage: false);

VoidCallback _press(WidgetTester t, String key) {
  final target = _action(key);
  return UIConfig.isMacOS ? t.widget<TextButton>(target).onPressed! : t.widget<ListTile>(target).onTap!;
}

Future<void> _mount(WidgetTester t) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(UIConfig.isMacOS ? 840 : 390, 850);
  addTearDown(t.view.reset);
  styleSetting.actualLayout = UIConfig.isMacOS ? LayoutMode.desktop : LayoutMode.mobileV2;
  await t.pumpWidget(GetMaterialApp(
    locale: const Locale('en', 'US'),
    translations: LocaleText(),
    home: const Scaffold(),
    getPages: [
      GetPage(name: Routes.mobileV2Search, page: () => const Scaffold(body: Text('Search destination'))),
      GetPage(name: Routes.tagSets, page: () => const Scaffold(body: Text('Management destination'))),
    ],
  ));
}

Future<void> _open(WidgetTester t, {EHTagVoteStatus? status, void Function(bool, bool)? onVote}) async {
  if (UIConfig.isMacOS) {
    unawaited(Get.dialog<void>(EHTagDialog(tagData: _artist, gid: 42, token: 'fixture', apikey: 'test', voteStatus: status, onTagVoted: onVote)));
  } else {
    unawaited(EHTagBottomSheet.show(tagData: _artist, gid: 42, token: 'fixture', apikey: 'test', voteStatus: status, onTagVoted: onVote));
  }
  await t.pumpAndSettle();
}

Future<void> _removeRoute(WidgetTester t, Type widget) async {
  final context = t.element(find.byType(widget, skipOffstage: false));
  Navigator.of(context).removeRoute(ModalRoute.of(context)!);
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late _Requests site;
  late _Sets sets;

  void checkDialog(String description, WidgetTesterCallback exercise, {required TargetPlatformVariant variant}) {
    testWidgets(description, (t) async {
      final fixture = (await t.runAsync(GallerySelectionFixture.create))!;
      final oldUser = userSetting, oldSets = myTagsSetting, oldPrefs = preferenceSetting, oldStyle = styleSetting;
      ehRequest = site = _Requests();
      myTagsSetting = sets = _Sets();
      userSetting = _User()..ipbMemberId.value = 10;
      preferenceSetting = PreferenceSetting();
      styleSetting = StyleSetting();
      try {
        await _mount(t);
        await exercise(t);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        userSetting = oldUser;
        myTagsSetting = oldSets;
        preferenceSetting = oldPrefs;
        styleSetting = oldStyle;
        await pumpOperation(t, fixture.close());
      }
    }, variant: variant);
  }

  checkDialog('site action order, active labels and management remain specific to each surface', (t) async {
    for (final state in [null, _tag(1), _tag(2, watched: false, hidden: true), _tag(3, watched: false), _tag(4, hidden: true)]) {
      _set(3, [_tag(11, data: _group), if (state != null) state]);
      await _open(t, status: EHTagVoteStatus.down);
      final visible = [for (final key in _actions) key.tr];
      final expected = [
        visible[0],
        visible[1],
        if (state?.hidden != true) visible[2],
        if (state?.watched != true) visible[3],
        visible[4],
      ];
      expect(t.widgetList<Text>(find.byType(Text, skipOffstage: false)).map((text) => text.data).where(visible.contains), expected);
      expect(find.byIcon(Icons.thumb_down), findsOneWidget);
      expect(find.byIcon(Icons.thumb_up_outlined), findsOneWidget);
      expect(find.text('artist:field notes'), findsOneWidget);
      expect(find.text('作者:田野手记'), findsOneWidget);
      if (UIConfig.isMacOS) {
        expect(find.byTooltip('tagActionVoteUpTooltip'.tr), findsOneWidget);
        expect(find.byTooltip('tagActionTagSetsHint'.tr), findsOneWidget);
        expect(find.text('copyOriginalTagKey'.tr), findsOneWidget);
      } else {
        expect(find.text('localTagSubscribe'.tr), findsNothing);
        expect(find.byIcon(Icons.check, skipOffstage: false), findsNWidgets(state != null && state.watched != state.hidden ? 2 : 1));
      }
      if (state != null && state.watched != state.hidden) {
        final hint = '${(state.watched ? 'watched' : 'hidden').tr} · #3';
        expect(UIConfig.isMacOS ? find.byTooltip(hint) : find.text(hint, skipOffstage: false), findsOneWidget);
      }
      await t.ensureVisible(_action(_actions.last));
      await t.pumpAndSettle();
      expect(_action(_actions.last).hitTestable(), findsOneWidget);
      Get.back<void>();
      await t.pumpAndSettle();
    }
  }, variant: _platforms);

  checkDialog('signed-out site actions cannot write or open a tag set picker', (t) async {
    userSetting.ipbMemberId.value = null;
    await _open(t);
    for (final key in _actions) {
      _press(t, key)();
    }
    await t.pumpAndSettle();
    expect(site.votes, isEmpty);
    expect(site.pickers, 0);
    expect(site.writes, isEmpty);
    expect(_action(_actions.first), findsOneWidget);
  }, variant: _platforms);

  checkDialog('an existing vote cancels in the opposite direction and rejection restores the prior vote', (t) async {
    final votes = <(bool, bool)>[];
    await _open(t, status: EHTagVoteStatus.up, onVote: (up, cancel) => votes.add((up, cancel)));
    final up = _press(t, _actions[0]);
    final down = _press(t, _actions[1]);
    up();
    down();
    await t.pump();
    expect(site.votes, [false]);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    site.voteResult.complete('synthetic refusal');
    await t.pumpAndSettle();
    expect(votes, isEmpty);
    expect(find.byIcon(Icons.thumb_up), findsOneWidget);
    site.voteResult = Completer<String?>();
    down();
    site.voteResult.complete(null);
    await t.pumpAndSettle();
    expect(site.votes, [false, false]);
    expect(votes, [(false, true)]);
    expect(find.byIcon(Icons.thumb_up_outlined), findsOneWidget);
    expect(find.byIcon(Icons.thumb_down_outlined), findsOneWidget);
  }, variant: _platforms);

  checkDialog('a late vote cannot notify a dismissed dialog or a replacement login', (t) async {
    final votes = <bool>[];
    for (final close in [false, true]) {
      site.voteResult = Completer<String?>();
      await _open(t, onVote: (up, _) => votes.add(up));
      _press(t, _actions.first)();
      await t.pump();
      if (close) {
        Get.back<void>();
        await t.pumpAndSettle();
      } else {
        site.favoriteSessionRevision.value++;
      }
      site.voteResult.complete(null);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(votes, isEmpty);
      if (!close) {
        Get.back<void>();
        await t.pumpAndSettle();
      }
    }
  }, variant: mac);

  checkDialog('one picker survives rapid clicks and a changed login cannot save or send its result', (t) async {
    await _open(t);
    final follow = _press(t, 'tagActionFollow');
    follow();
    follow();
    await t.pumpAndSettle();
    expect(site.pickers, 1);
    expect(find.byType(EHTagSetDialog, skipOffstage: false), findsOneWidget);
    await t.tap(find.byType(Checkbox));
    await t.pumpAndSettle();
    userSetting.ipbMemberId.value = 20;
    await t.tap(find.text('Set 7'));
    await t.pumpAndSettle();
    expect(userSetting.defaultTagSetNo.value, isNull);
    expect(site.writes, isEmpty);
  }, variant: _platforms);

  checkDialog('a manual choice is saved only on acceptance and future writes reuse the default', (t) async {
    await _open(t);
    _press(t, 'tagActionFollow')();
    await t.pumpAndSettle();
    Get.back();
    await t.pumpAndSettle();
    expect(site.writes, isEmpty);
    _press(t, 'tagActionFollow')();
    await t.pumpAndSettle();
    await t.tap(find.byType(Checkbox));
    await t.pumpAndSettle();
    await t.tap(find.text('Set 7'));
    await t.pumpAndSettle();
    expect(userSetting.defaultTagSetNo.value, 7);
    _press(t, 'tagActionHide')();
    await t.pumpAndSettle();
    expect(site.pickers, 2);
    expect(site.writes, [('artist:field notes', 7, true, false, 10), ('artist:field notes', 7, false, true, 10)]);
    expect(sets.refreshes, [7, 7]);
  }, variant: _platforms);

  checkDialog('a completed add refreshes the same session after closing but never a replacement session', (t) async {
    userSetting.defaultTagSetNo.value = 7;
    for (final change in [false, true]) {
      site.pendingWrite = Completer<void>();
      await _open(t);
      _press(t, 'tagActionHide')();
      await t.pump();
      Get.back<void>();
      await t.pumpAndSettle();
      if (change) {
        site.favoriteSessionRevision.value++;
      }
      site.pendingWrite!.complete();
      await t.pumpAndSettle();
      expect(sets.refreshes, [7]);
    }
    expect(site.writes, hasLength(2));
  }, variant: mac);

  checkDialog('reusing the same dialog for another namespace invalidates an earlier vote even after switching back', (t) async {
    final data = ValueNotifier(_artist);
    addTearDown(data.dispose);
    final votes = <TagData>[];
    unawaited(Get.dialog<void>(ValueListenableBuilder<TagData>(
      valueListenable: data,
      builder: (_, tag, __) => EHTagDialog(
        tagData: tag,
        gid: 42,
        token: 'fixture',
        apikey: 'test',
        onTagVoted: (_, __) => votes.add(tag),
      ),
    )));
    await t.pumpAndSettle();
    _press(t, _actions.first)();
    await t.pump();
    data.value = const TagData(namespace: 'group', key: 'field notes', tagName: '社团');
    await t.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    data.value = _artist;
    await t.pumpAndSettle();
    site.voteResult.complete(null);
    await t.pumpAndSettle();
    expect(votes, isEmpty);
    expect(find.byIcon(Icons.thumb_up_outlined), findsOneWidget);
  }, variant: mac);

  checkDialog('a dismissed parent cannot use the still-open set picker', (t) async {
    await _open(t);
    _press(t, 'tagActionHide')();
    await t.pumpAndSettle();
    await _removeRoute(t, EHTagDialog);
    await t.tap(find.text('Set 7'));
    await t.pumpAndSettle();
    expect(site.writes, isEmpty);
    expect(sets.refreshes, isEmpty);
  }, variant: mac);

  checkDialog('a failed add can retry and the guard lasts through the cache refresh', (t) async {
    userSetting.defaultTagSetNo.value = 7;
    await _open(t);
    site.failure = EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'synthetic');
    _press(t, 'tagActionFollow')();
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(sets.refreshes, isEmpty);
    site.failure = null;
    sets.pending = Completer<void>();
    _press(t, 'tagActionHide')();
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    _press(t, 'tagActionFollow')();
    expect(site.writes, [('artist:field notes', 7, true, false, 10), ('artist:field notes', 7, false, true, 10)]);
    _set(7, [_tag(4, watched: false, hidden: true)]);
    sets.pending!.complete();
    await t.pumpAndSettle();
    expect(sets.refreshes, [7]);
    expect(_action('tagActionFollow'), findsNothing);
    expect(_action('tagActionHide'), findsOneWidget);
  }, variant: _platforms);

  checkDialog('deleting uses the opened set and tag id even if another set with the same key moves ahead', (t) async {
    _set(3, [_tag(31, data: _group), _tag(32)]);
    await _open(t);
    _press(t, 'tagActionFollow')();
    await t.pumpAndSettle();
    expect(find.byType(EHTagEditDialog), findsOneWidget);
    expect(find.byTooltip('search'.tr), findsNothing);
    final original = sets.onlineTags.remove(3)!;
    _set(7, [_tag(72)]);
    sets.onlineTags[3] = original;
    await t.tap(find.widgetWithText(OutlinedButton, 'delete'.tr));
    await t.pumpAndSettle();
    expect(site.deletes, [(3, 32)]);
    expect(sets.refreshes, [3]);
  }, variant: _platforms);

  checkDialog('an editor cannot write to a replacement with a different online id', (t) async {
    _set(3, [_tag(32)]);
    await _open(t);
    _press(t, 'tagActionFollow')();
    await t.pumpAndSettle();
    _set(3, [_tag(33)]);
    await t.tap(find.byIcon(Icons.add));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'OK'.tr));
    await t.pumpAndSettle();
    expect(site.updates, isEmpty);
    expect(sets.refreshes, isEmpty);
  }, variant: _platforms);

  checkDialog('editing preserves identity and other tags, with a single commit even on a repeated click', (t) async {
    final first = _tag(32)..backgroundColor = Colors.blue;
    _set(3, [_tag(31, data: _group), first]);
    await _open(t);
    _press(t, 'tagActionFollow')();
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('作者:田野手记').last).dy, lessThan(t.getTopLeft(find.text('artist:field notes').last).dy));
    await t.tap(find.text('hidden'.tr));
    await t.tap(find.text('10'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '-100');
    await t.tap(find.widgetWithText(TextButton, 'OK'.tr));
    await t.pumpAndSettle();
    expect(find.text('invalid'.tr), findsOneWidget);
    await t.enterText(find.byType(TextField), '-99');
    await t.tap(find.widgetWithText(TextButton, 'OK'.tr));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.remove));
    await t.pumpAndSettle();
    expect(find.text('-99'), findsOneWidget);
    final save = t.widget<FilledButton>(find.widgetWithText(FilledButton, 'OK'.tr)).onPressed!;
    save();
    save();
    await t.pumpAndSettle();
    expect(site.updates, [(32, -99, false, true, '#2196f3')]);
    expect(sets.refreshes, [3]);
    expect((first.weight, first.watched, first.hidden), (10, true, false));
    expect(_action('tagActionFollow'), findsOneWidget);
  }, variant: _platforms);

  checkDialog('the settings editor searches the original key and management remains reachable from the mobile list', (t) async {
    await _open(t);
    await t.ensureVisible(_action('tagActionTagSets'));
    await t.pumpAndSettle();
    await t.tap(_action('tagActionTagSets'));
    await t.pumpAndSettle();
    expect(find.text('Management destination'), findsOneWidget);
    unawaited(Get.dialog<void>(Dialog(child: EHTagEditDialog(tag: _tag(5), isDialog: true, showSearchButton: true))));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('search'.tr));
    await t.pumpAndSettle();
    expect(find.text('Search destination'), findsOneWidget);
    expect((Get.arguments as NewSearchArgument).keyword, 'artist:field notes');
    expect(site.writes, isEmpty);
    expect(site.updates, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  checkDialog('a cleared custom color and neutral status are staged until confirmation', (t) async {
    final source = _tag(32)..backgroundColor = Colors.teal;
    _set(3, [source]);
    await _open(t);
    _press(t, 'tagActionFollow')();
    await t.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'OK'.tr);
    expect(t.widget<FilledButton>(save).onPressed, isNull);
    final swatches = find.descendant(of: find.byType(EHTagEditDialog), matching: find.byType(ListView));
    await t.tapAt(t.getTopLeft(swatches) + const Offset(18, 18));
    await t.tap(find.text('nope'.tr));
    await t.pumpAndSettle();
    expect(source.backgroundColor, Colors.teal);
    expect(site.updates, isEmpty);
    await t.tap(save);
    await t.pumpAndSettle();
    expect(site.updates, [(32, 10, false, false, null)]);
  }, variant: _platforms);

  for (final color in [true, false]) {
    checkDialog('a late ${color ? 'color' : 'weight'} picker cannot update a removed editor', (t) async {
      unawaited(Get.dialog<void>(Dialog(child: EHTagEditDialog(tag: _tag(5), isDialog: true, showSearchButton: true))));
      await t.pumpAndSettle();
      expect(find.byTooltip('search'.tr), findsOneWidget);
      await t.tap(find.text(color ? 'custom'.tr : '10'));
      await t.pumpAndSettle();
      await _removeRoute(t, EHTagEditDialog);
      Navigator.of(t.element(find.byType(color ? EHTagColorSettingDialog : AlertDialog))).pop(color ? Colors.teal : 33);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }, variant: mac);
  }
}

class _User extends UserSetting {
  @override
  Future<void> saveDefaultTagSetNo(int? number) async => defaultTagSetNo.value = number;
}

class _Sets extends MyTagsSetting {
  final refreshes = <int>[];
  Completer<void>? pending;

  @override
  Future<void> refreshOnlineTagSets(int tagSetNo) async {
    refreshes.add(tagSetNo);
    await pending?.future;
  }
}

class _Requests extends EHRequest {
  final votes = <bool>[];
  final writes = <(String, int, bool, bool, int)>[];
  final updates = <(int, int, bool, bool, String?)>[];
  final deletes = <(int, int)>[];
  int pickers = 0;
  Completer<String?> voteResult = Completer<String?>();
  Exception? failure;
  Completer<void>? pendingWrite;

  @override
  Future<T> voteTag<T>(int gid, String token, int apiuid, String apikey, String tag, bool isVotingUp, {HtmlParser<T>? parser}) async {
    votes.add(isVotingUp);
    return await voteResult.future as T;
  }

  @override
  Future<T> requestMyTagsPage<T>({int tagSetNo = 1, required HtmlParser<T> parser}) async {
    pickers++;
    const MyTagsPage page = (tagSets: [(number: 7, name: 'Set 7')], tagSetEnable: true, tagSetBackgroundColor: null, tags: [], apikey: 'fixture');
    return page as T;
  }

  @override
  Future<T> requestAddWatchedTag<T>({
    required String tag,
    String? tagColor,
    required int tagWeight,
    required bool watch,
    required bool hidden,
    int tagSetNo = 1,
    HtmlParser<T>? parser,
  }) async {
    writes.add((tag, tagSetNo, watch, hidden, tagWeight));
    await pendingWrite?.future;
    if (failure != null) {
      throw failure!;
    }
    return null as T;
  }

  @override
  Future<T> requestUpdateWatchedTag<T>({
    required int apiuid,
    required String apikey,
    required int tagId,
    required String? tagColor,
    required int tagWeight,
    required bool watch,
    required bool hidden,
    HtmlParser<T>? parser,
  }) async {
    updates.add((tagId, tagWeight, watch, hidden, tagColor));
    return null as T;
  }

  @override
  Future<T> requestDeleteWatchedTag<T>({required int watchedTagId, int tagSetNo = 1, HtmlParser<T>? parser}) async {
    deletes.add((tagSetNo, watchedTagId));
    return null as T;
  }
}
