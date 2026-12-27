import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/eh_namespace.dart';
import 'package:jhentai/src/enum/loading_state.dart';
import 'package:jhentai/src/pages/search/search_tag_suggestions.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

import 'fixtures/tag_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TagQueries reads;

  setUp(() {
    reads = useTestTagLibrary();
    preferenceSetting.enableTagZHSearchOrderOptimization.value = false;
    final previous = tagSearchOrderOptimizationService;
    tagSearchOrderOptimizationService = TagSearchOrderOptimizationService()..loadingState.value = LoadingState.success;
    addTearDown(() {
      tagSearchOrderOptimizationService = previous;
    });
  });

  test('scoped scoring keeps literal UTF-16 ranges separate from SQLite case and wildcard matches', () async {
    const exact = TagData(
      namespace: 'artist',
      key: 'rain',
      translatedNamespace: '作者',
      tagName: '🗺rain',
      fullTagName: '<b>🗺rain</b>',
      intro: 'rain',
      links: 'reference',
    );
    const intro = TagData(namespace: 'artist', key: 'cloud', intro: 'rain');
    const upper = TagData(namespace: 'artist', key: 'RAIN', tagName: 'RAIN');
    await appDb.batch((batch) => batch.insertAll(appDb.tag, const [exact, intro, upper, TagData(namespace: 'group', key: 'rain')]));

    const query = 'skip -A:"RAIN"';
    final matches = await tagTranslationService.searchTags(query);
    expect(matches.first, (
      searchText: query,
      matchStart: 5,
      matchEnd: query.length,
      tagData: exact,
      operator: '-',
      score: 6.25 + 12.5 / 6 + 1.5625,
      namespaceMatch: (start: 0, end: 6),
      translatedNamespaceMatch: (start: 0, end: 2),
      keyMatch: (start: 0, end: 4),
      tagNameMatch: (start: 2, end: 6),
    ));
    expect(matches.skip(1).map((m) => (m.tagData, m.score, m.keyMatch, m.tagNameMatch)), [
      (intro, 1.5625, null, null),
      (upper, 0.0, null, null),
    ]);
    for (final text in ['作者:r_in', '作者:r%n']) {
      final wildcard = (await tagTranslationService.searchTags(text)).single;
      expect((wildcard.tagData, wildcard.score, wildcard.keyMatch, wildcard.tagNameMatch), (exact, 0.0, null, null));
    }
    preferenceSetting.enableTagZHSearchOrderOptimization.value = true;
    expect((await tagTranslationService.searchTags(query)).map((m) => m.tagData), [exact, upper]);
  });

  test('frequency ties retain the full record sort order across the count batch boundary and limit', () async {
    preferenceSetting.enableTagZHSearchOrderOptimization.value = true;
    final tags = [
      for (var i = 0; i < 8005; i++)
        TagData(
          namespace: i.isOdd ? 'artist' : 'group',
          key: 'blue:$i',
          translatedNamespace: i.isOdd ? '作者' : '团队',
          tagName: i % 3 == 0 ? '蓝blue' : null,
          fullTagName: 'label $i',
          intro: 'note $i',
          links: 'reference $i',
        ),
    ];
    await appDb.batch((batch) {
      batch.insertAll(appDb.tag, tags);
      batch.insertAll(appDb.tagCount, [
        for (final (i, tag) in tags.indexed)
          if (i % 5 != 0) TagCountData(namespaceWithKey: '${tag.namespace}:${tag.key}', count: i % 17),
      ]);
    });

    // Keep the original full-record sort as the reference for non-stable ties.
    const text = '~BLUE';
    final expected = <TagAutoCompletionMatch>[
      for (final (i, tag) in tags.indexed)
        (
          searchText: text,
          matchStart: 0,
          matchEnd: text.length,
          tagData: tag,
          operator: '~',
          score: (i % 5 == 0 ? 0 : i % 17).toDouble(),
          namespaceMatch: null,
          translatedNamespaceMatch: null,
          keyMatch: (start: 0, end: 4),
          tagNameMatch: tag.tagName == null ? null : (start: 1, end: 5),
        ),
    ]..sort((a, b) => b.score.compareTo(a.score));
    final actual = await tagTranslationService.searchTags(text);
    expect(actual, hasLength(expected.length));
    for (var i = 0; i < expected.length; i++) {
      if (actual[i] != expected[i]) {
        fail('Mismatch at $i: ${actual[i]} instead of ${expected[i]}');
      }
    }
    expect(await tagTranslationService.searchTags(text, limit: 100), expected.take(100));
  });

  test('desktop aliases keep the first position, the first translation and the edited term span', () async {
    preferenceSetting.enableTagZHSearchOrderOptimization.value = true;
    const alias = TagData(namespace: 'a', key: 'Map Ink');
    const group = TagData(namespace: 'group', key: 'ink', tagName: '团队');
    const translated = TagData(namespace: 'artist', key: 'map ink', tagName: '水墨');
    const duplicate = TagData(namespace: 'artist', key: ' MAP ink ', tagName: '画');
    await appDb.batch((batch) {
      batch.insertAll(appDb.tag, const [alias, group, translated, duplicate]);
      batch.insertAll(appDb.tagCount, const [
        TagCountData(namespaceWithKey: 'a:Map Ink', count: 9),
        TagCountData(namespaceWithKey: 'group:ink', count: 8),
        TagCountData(namespaceWithKey: 'artist:map ink', count: 7),
      ]);
    });
    final suffixes = await tagTranslationService.searchTags('map ink');
    expect(suffixes.map((m) => (m.tagData, m.matchStart)), [(alias, 0), (translated, 0), (duplicate, 0), (group, 4)]);

    final view = MacosTagSuggestionsController(automaticSiteFallback: false, localPageSize: 1);
    addTearDown(view.dispose);
    const input = 'prefix ~inkpad rest';
    final loaded = Completer<void>();
    view.addListener(() {
      if (view.matches.isNotEmpty && !loaded.isCompleted) {
        loaded.complete();
      }
    });
    view.setInput(TextEditingValue(text: input, selection: TextSelection.collapsed(offset: input.indexOf('pad'))));
    await loaded.future.timeout(const Duration(seconds: 3));
    final first = view.matches.single.match;
    expect((first.tagData, first.score, first.keyMatch), (translated, 7.0, (start: 4, end: 7)));
    expect((first.searchText, first.matchStart, first.matchEnd, first.operator), (input, 7, 14, '~'));
    expect(view.hasMoreLocal, isTrue);
    preferenceSetting.tagSuggestionNamespacePriorities.value = [EHNamespace.group];
    await Future<void>.delayed(Duration.zero);
    expect(view.matches.single.match.tagData, group);
    view.showMoreLocal();
    expect(view.matches.last.match, first);
    expect(view.hasMoreLocal, isFalse);
    view.clear();
    expect(view.isCurrentMatch(first), isFalse);
    expect(view.matches, isEmpty);
  });

  test('a late local result cannot repopulate the panel between library versions', () async {
    const oldTag = TagData(namespace: 'artist', key: 'ink', tagName: '旧');
    const newTag = TagData(namespace: 'artist', key: 'ink', tagName: '新');
    await appDb.into(appDb.tag).insert(oldTag);
    tagTranslationService.loadingState.value = LoadingState.idle;
    final view = MacosTagSuggestionsController(automaticSiteFallback: false);
    addTearDown(view.dispose);
    final readOld = Completer<void>();
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) {
        release.complete();
      }
    });
    reads.onTagRead = () async {
      reads.onTagRead = null;
      readOld.complete();
      await release.future;
    };
    final published = <TagData>[];
    final loaded = Completer<void>();
    view.addListener(() {
      if (view.matches.isNotEmpty) {
        published.add(view.matches.single.match.tagData);
        if (!loaded.isCompleted) {
          loaded.complete();
        }
      }
    });
    view.setInput(const TextEditingValue(text: 'ink'));
    expect(view.matches, isEmpty);
    tagTranslationService.timeStamp.value = 'first';
    await readOld.future.timeout(const Duration(seconds: 3));
    tagTranslationService.timeStamp.value = null;
    release.complete();
    await appDb.delete(appDb.tag).go();
    await appDb.into(appDb.tag).insert(newTag);
    tagTranslationService.timeStamp.value = 'second';
    await loaded.future.timeout(const Duration(seconds: 3));
    expect(published, [newTag]);
    preferenceSetting.enableTagZHTranslation.value = false;
    await Future<void>.delayed(Duration.zero);
    expect(view.matches, isEmpty);
    expect(view.hasMoreLocal, isFalse);
  });
}
