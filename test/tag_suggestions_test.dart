import 'dart:io';

import 'package:dio/dio.dart' show Headers;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/model/search_tag.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_logic_mixin.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('local tag suggestions retain namespace counts, matching ranges and the disabled ranking path', () async {
    final root = Directory.systemTemp.createTempSync('jhentai-tag-suggestions-');
    final previousDb = appDb;
    final previousPath = pathService;
    final previousLog = log;
    final previousPreferences = preferenceSetting;
    final previousTranslation = tagTranslationService;
    final previousRanking = tagSearchOrderOptimizationService;
    final previousDriftWarnings = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final db = appDb = AppDb();
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    log = _QuietLog();
    preferenceSetting = PreferenceSetting()
      ..enableTagZHTranslation.value = true
      ..enableTagZHSearchOrderOptimization.value = true;
    tagTranslationService = TagTranslationService()..loadingState.value = LoadingState.success;
    tagSearchOrderOptimizationService = TagSearchOrderOptimizationService()..loadingState.value = LoadingState.success;
    addTearDown(() async {
      await db.close();
      appDb = previousDb;
      pathService = previousPath;
      log = previousLog;
      preferenceSetting = previousPreferences;
      tagTranslationService = previousTranslation;
      tagSearchOrderOptimizationService = previousRanking;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousDriftWarnings;
      root.deleteSync(recursive: true);
    });

    const artist = TagData(namespace: 'artist', key: 'shared:key', tagName: '练习 练习', translatedNamespace: '作者');
    const group = TagData(namespace: 'group', key: 'shared:key', tagName: '练习 练习');
    const character = TagData(namespace: 'character', key: 'shared:key', tagName: '练习 练习');
    const introOnly = TagData(namespace: 'artist', key: 'separate', intro: 'description');
    await db.batch((batch) {
      batch.insertAll(db.tag, const [artist, group, character, introOnly]);
      batch.insertAll(db.tagCount, const [
        TagCountData(namespaceWithKey: 'artist:shared:key', count: 3),
        TagCountData(namespaceWithKey: 'group:shared:key', count: 9),
      ]);
    });

    final ranked = await fetchSearchTagSuggestions('~练习');
    expect(ranked.map((match) => (match.tagData, match.score)), [(group, 9.0), (artist, 3.0), (character, 0.0)]);
    expect(ranked.map((match) => (match.operator, match.tagNameMatch)), everyElement(('~', (start: 0, end: 2))));
    final phrase = await fetchSearchTagSuggestions('练习 练习');
    expect(phrase.map((match) => (match.tagData, match.matchStart)), [(group, 0), (artist, 0), (character, 0)]);

    const scopedQuery = 'void -a:"shared:key"';
    final scoped = (await fetchSearchTagSuggestions(scopedQuery)).single;
    expect(scoped, (
      searchText: scopedQuery,
      matchStart: 5,
      matchEnd: scopedQuery.length,
      tagData: artist,
      operator: '-',
      score: 3.0,
      namespaceMatch: (start: 0, end: 6),
      translatedNamespaceMatch: (start: 0, end: 2),
      keyMatch: (start: 0, end: 10),
      tagNameMatch: null,
    ));

    const editedQuery = 'title:"Map 🗺 Atlas" ~a:"shared:key"';
    final match = (await fetchSearchTagSuggestions(editedQuery)).single;
    final config = SearchConfig(keyword: editedQuery);
    expect(config.applySearchTagSuggestion(
      searchText: match.searchText,
      matchStart: match.matchStart,
      tag: match.tagData,
      operatorPrefix: match.operator,
    ), isTrue);
    expect(config.keyword, 'title:"Map 🗺 Atlas" ');
    expect(config.tags!.single.searchOperator, SearchTagOperator.anyOf);
    expect(config.computeFullKeywords(), r'title:"Map 🗺 Atlas"  ~artist:"shared:key$"');
    expect(config.applySearchTagSuggestion(
      searchText: match.searchText,
      matchStart: match.matchStart,
      tag: match.tagData,
      operatorPrefix: match.operator,
    ), isFalse);

    expect(await fetchSearchTagSuggestions('description'), isEmpty);
    preferenceSetting.enableTagZHSearchOrderOptimization.value = false;
    final generic = (await fetchSearchTagSuggestions('description')).single;
    expect(generic.tagData, introOnly);
    expect(generic.score, greaterThan(0.0));
  });

  test('official suggestions preserve the operator and the complete quoted prefix', () async {
    final previousRequest = ehRequest;
    final previousTranslation = tagTranslationService;
    final previousLog = log;
    final site = ehRequest = _Suggestions();
    tagTranslationService = TagTranslationService();
    log = _QuietLog();
    addTearDown(() {
      ehRequest = previousRequest;
      tagTranslationService = previousTranslation;
      log = previousLog;
    });

    const original = r'title:"Map Atlas" -artist:"river sk$"';
    final match = (await fetchSearchTagSuggestions(original)).single;
    expect(site.words, ['artist:river sk']);
    final config = SearchConfig(keyword: original);
    expect(config.applySearchTagSuggestion(
      searchText: match.searchText,
      matchStart: match.matchStart,
      tag: match.tagData,
      operatorPrefix: match.operator,
    ), isTrue);
    expect(config.keyword, 'title:"Map Atlas" ');
    expect(config.tags!.single.searchOperator, SearchTagOperator.exclude);
    expect(config.toQueryParameters()['f_search'], r'title:"Map Atlas"  -artist:"river sketch$"');
  });
}

class _Suggestions extends EHRequest {
  final words = <String>[];

  @override
  Future<T> requestTagSuggestion<T>(String keyword, HtmlParser<T> parser, {SearchResumeSite? searchSite, bool allowRedirects = true}) async {
    words.add(keyword);
    return parser(Headers(), '{"tags":{"1":{"ns":"artist","tn":"river sketch"}}}');
  }
}

class _QuietLog extends LogService {
  @override
  void info(Object message, [bool withStack = false]) {}
}
