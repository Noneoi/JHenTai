import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_tag.dart';
import 'package:jhentai/src/widget/tag_translation_actions.dart';

void main() {
  test('only complete namespaced exact exclusions belong to handwritten search text', () {
    for (final text in [r'-other:"ai generated$"', r'-o:"AI generated"$', r'-OTHER:ai_generated$', r'-o:"ai_generated$"', r'-o:ai_generated$,']) {
      final raw = 'title:"Field notes"  $text  group:paper';
      for (final config in [
        SearchConfig(keyword: raw),
        SearchConfig(tags: [TagData(namespace: '', key: raw)])
      ]) {
        final before = config.toJson();
        expect(config.hasHandwrittenAiExclusion, isTrue, reason: raw);
        config.setAiExclusion(true);
        config.setAiExclusion(false);
        expect(config.toJson(), before);
        expect(config.computeFullKeywords(), raw);
      }
    }
    for (final text in [
      r'title:"printed -o:ai_generated$ note"',
      r'title:"printed \"edition\" -o:ai_generated$ note"',
      r'other:"ai generated$" -artist:"ai generated$"',
      r'~other:"ai generated$" -other:"ai generated"',
      r'-other:"ai generated cover$" -o:ai_generated$extra',
      r'-tag:ai_generated$ -"ai generated$" --o:ai_generated$',
    ]) {
      final config = SearchConfig(keyword: text);
      expect(config.hasHandwrittenAiExclusion, isFalse, reason: text);
      config.setAiExclusion(true);
      config.setAiExclusion(true);
      expect(config.computeFullKeywords(), '$text -other:"ai generated\$"');
      config.setAiExclusion(false);
      expect(config.computeFullKeywords(), text);
    }
  });

  test('an unfinished quote saves the executable AI exclusion and restores the original search editor', () {
    const unfinished = r'title:"Paper -o:ai_generated$ notes';
    const raw = TagData(namespace: '', key: '  $unfinished');
    const exclusion = r'-other:"ai generated$"';
    for (final original in [
      SearchConfig(keyword: '  $unfinished', language: 'english'),
      SearchConfig(tags: const [raw], language: 'english'),
    ]) {
      final draft = original.copyWith()..setAiExclusion(true);
      expect(draft.computeFullKeywords(), '$exclusion $unfinished');
      final wire = draft.toJson();
      // The fixed legacy fields are the query an older reader can execute.
      final legacyTags = (wire['tags'] as List?)?.map((tag) => TagData.fromJson(tag)).toList();
      expect(SearchConfig(keyword: wire['keyword'], tags: legacyTags, language: wire['language']).toQueryParameters(), draft.toQueryParameters());
      final reopened = SearchConfig.fromJson(wire);
      expect(reopened.keyword, original.keyword);
      expect(reopened.hasStructuredAiExclusion, isTrue);
      expect(reopened.toQueryParameters(), draft.toQueryParameters());
      reopened.setAiExclusion(false);
      expect(reopened.tags ?? [], original.tags ?? []);
      expect(reopened.toQueryParameters(), original.toQueryParameters());

      final changedText = {...wire, 'keyword': 'Revised title'};
      final changedTags = {...wire, 'tags': [const TagData(namespace: 'artist', key: 'paper').toJson()]};
      final editedText = SearchConfig.fromJson(changedText);
      final editedTags = SearchConfig.fromJson(changedTags);
      expect(editedText.computeFullKeywords(), 'Revised title');
      expect(editedTags.computeFullKeywords(), '$exclusion $unfinished artist:"paper\$"');
      expect(editedText.hasStructuredAiExclusion, isFalse);
      expect(editedTags.hasStructuredAiExclusion, isFalse);
    }
  });

  test('switch edits only matching exclusions and lets later handwritten text own a saved query', () {
    const title = 'title:"Field   notes"  paper';
    const include = TagData(namespace: 'o', key: 'AI generated');
    final any = const TagData(namespace: 'artist', key: 'paper').withSearchOperator(SearchTagOperator.anyOf);
    final alias = include.withSearchOperator(SearchTagOperator.exclude);
    final existing = SearchConfig(keyword: title, tags: [any, alias]);
    existing.setAiExclusion(true);
    expect(existing.tags, [any, alias]);
    existing.setAiExclusion(false);
    expect(existing.tags, [any]);

    final config = SearchConfig(keyword: title, tags: [any, include])..setAiExclusion(true);
    final saved = SearchConfig.fromJson(config.toJson());
    expect(saved.tags!.last.searchOperator, SearchTagOperator.exclude);
    expect(saved.toQueryParameters(), config.toQueryParameters());
    expect(saved.withoutStructuredFilters().computeFullKeywords(), title);
    saved.setAiExclusion(false);
    expect(saved.tags, [any, include]);
    expect(config.tags, hasLength(3));

    const raw = r'title:"Field   notes"  -O:ai_generated$';
    final overridden = SearchConfig.fromJson(config.toJson())..keyword = raw;
    expect(overridden.computeFullKeywords(), '$raw ${any.toSearchKeyword()} ${include.toSearchKeyword()}');
    final snapshot = SearchConfig.fromJson(overridden.toJson());
    expect(snapshot.tags, [any, include]);
    expect(snapshot.keyword, raw);
    expect(snapshot.withoutStructuredFilters().computeFullKeywords(), raw);
    expect(overridden.copyWith().tags, snapshot.tags);
    overridden.commitTagConditions();
    expect(overridden.tags, snapshot.tags);
  });

  test('contribution URLs use canonical namespaces, retain the original key and have fixed destinations', () {
    const raw = 'Paper C++ & x/y?100%#é 水';
    for (final entry in {'parody': 'parody', 'c': 'character', 'circle': 'group', 'a': 'artist', 'cos': 'cosplayer'}.entries) {
      final uri = tagTranslationContributionUri(TagData(namespace: entry.key, key: raw))!;
      expect((uri.scheme, uri.host, uri.userInfo, uri.path, uri.fragment), ('https', 'ehtt.vercel.app', '', '/edit/${entry.value}/*new', ''));
      expect(Uri.parse(uri.toString()).queryParameters, {'raw': raw, 'namespace': entry.value});
    }
    for (final namespace in ['other', 'l', 'male', 'female', 'mixed', 'reclass', 'temp', 'location']) {
      final uri = tagTranslationContributionUri(TagData(namespace: namespace, key: raw));
      expect(uri, Uri.parse('https://github.com/EhTagTranslation/Database#参与翻译'));
    }
    for (final namespace in ['', 'rows', 'title', 'https://example.invalid']) {
      expect(tagTranslationContributionUri(TagData(namespace: namespace, key: raw)), isNull);
    }
    expect(tagTranslationContributionUri(const TagData(namespace: 'artist', key: '  ')), isNull);
    for (final language in LocaleText().keys.values) {
      for (final key in [
        'excludeAiGenerated',
        'excludeAiGeneratedHint',
        'handwrittenAiExclusion',
        'originalSearchTag',
        'copyOriginalTagKey',
        'openTagTranslationEditor',
        'openTagTranslationGuide',
        'couldNotOpenTranslationLink',
      ]) {
        expect(language[key], isNotEmpty, reason: key);
      }
    }
  });
}
