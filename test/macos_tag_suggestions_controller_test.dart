import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/eh_namespace.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/model/search_tag.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/search/search_tag_suggestions.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/favorite_pages.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('local pages and saved namespace priorities retain the old ranked order with two indexed reads', () async {
    final reads = _TagReads();
    final db = _library(reads: reads, withFrequency: true);
    final tags = [
      for (var i = 0; i < 9001; i++) TagData(namespace: ['artist', 'group', 'character'][i % 3], key: 'study ${i < 3000 ? 'atlas' : 'plate'} $i'),
    ];
    await db.batch((batch) {
      batch.insertAll(db.tag, tags);
      batch.insertAll(db.tagCount, [
        for (final (i, tag) in tags.take(6104).indexed) TagCountData(namespaceWithKey: '${tag.namespace}:${tag.key}', count: i % 23),
      ]);
    });

    final baseline = await tagTranslationService.searchTags('atlas');
    expect(baseline, hasLength(3000));
    expect(reads.count, [3000]);
    expect(reads.tags, 1);
    reads.reset();

    final view = MacosTagSuggestionsController(automaticSiteFallback: true, initialLocalLimit: 3, localPageSize: 1500);
    addTearDown(view.dispose);
    view.setInput(const TextEditingValue(text: 'atlas'));
    await _untilChanged(view, () => view.hasMoreLocal);
    expect(view.matches.map((row) => row.match), baseline.take(3));
    expect(reads.count, [3000]);
    expect(reads.tags, 1);
    expect(view.canLookupSite, isTrue);

    await preferenceSetting.saveTagSuggestionNamespacePriorities([
      EHNamespace.group,
      EHNamespace.rows,
      EHNamespace.artist,
      EHNamespace.group,
    ]);
    final preferred = [
      ...baseline.where((match) => match.tagData.namespace == 'group'),
      ...baseline.where((match) => match.tagData.namespace == 'artist'),
      ...baseline.where((match) => match.tagData.namespace == 'character'),
    ];
    expect(view.matches.map((row) => row.match), preferred.take(3));
    final reloaded = PreferenceSetting();
    await reloaded.initBean();
    expect(reloaded.tagSuggestionNamespacePriorities.value, [EHNamespace.group, EHNamespace.artist]);
    reloaded.applyBeanConfig('{}');
    expect(reloaded.tagSuggestionNamespacePriorities.value, isEmpty);

    view.showMoreLocal();
    expect(view.matches.map((row) => row.match), preferred.take(1503));
    expect(view.hasMoreLocal, isTrue);
    view.showMoreLocal();
    expect(view.matches.map((row) => row.match), preferred);
    expect(view.hasMoreLocal, isFalse);
    expect(reads.tags, 1);
    expect(reads.count, [3000]);

    reads.reset();
    expect(await tagTranslationService.searchTags('study'), hasLength(9001));
    expect(reads.tags, 1);
    expect(reads.count, [8000, 1001]);
  });

  test('one explicit site POST merges real translations, retains the edited span and respects failures', () async {
    final reads = _TagReads();
    final db = _library(reads: reads);
    await db.batch((batch) => batch.insertAll(db.tag, const [
          TagData(namespace: 'artist', key: 'river sketch', tagName: '河岸', translatedNamespace: '作者'),
          TagData(namespace: 'group', key: 'river sketch', tagName: '河湾', translatedNamespace: '团队'),
          TagData(namespace: 'artist', key: 'unseen map', tagName: '地图', translatedNamespace: '作者'),
          TagData(namespace: 'artist', key: 'offline river', tagName: '离线联想'),
          TagData(namespace: 'artist', key: 'rate river', tagName: '限流联想'),
        ]));
    final site = await FavoriteBrowseSite.start(allowEx: true);
    addTearDown(site.close);
    final releaseRateReply = Completer<void>();
    addTearDown(() {
      if (!releaseRateReply.isCompleted) {
        releaseRateReply.complete();
      }
    });
    final posts = <(String, String)>[];
    site.tagSuggestions = (request, text) async {
      posts.add((request.headers.value(HttpHeaders.hostHeader)!, text));
      switch (text) {
        case 'river sk':
          _writeTags(
              request,
              [
                ('a', 'River Sketch'),
                ('circle', 'river sketch'),
                ('a', 'Unseen Map'),
                ('artist', 'unseen map'),
                ('group', 'river studio'),
              ],
              next: 'ignored-fixture-cursor');
        case 'redirect':
          request.response
            ..statusCode = HttpStatus.seeOther
            ..headers.set(HttpHeaders.locationHeader, '/should-not-follow');
        case 'offline river':
          final socket = await request.response.detachSocket(writeHeaders: false);
          socket.destroy();
          return true;
        case 'rate river':
          request.response
            ..statusCode = HttpStatus.tooManyRequests
            ..headers.set(HttpHeaders.retryAfterHeader, HttpDate.format(DateTime.now().toUtc().add(const Duration(minutes: 2))))
            ..bufferOutput = false
            ..write('synthetic throttle');
          await request.response.flush();
          await releaseRateReply.future;
        case 'api error':
          request.response.write('{"error":"synthetic error"}');
        default:
          _writeTags(request, [('language', 'english')]);
      }
      return false;
    };

    final view = MacosTagSuggestionsController(automaticSiteFallback: true, initialLocalLimit: 1, localPageSize: 2);
    addTearDown(view.dispose);
    const original = 'title:"Map 🗺 Atlas" ~"river sk" language:english';
    final end = original.indexOf('" language') + 1;
    final active = TextEditingValue(text: original, selection: TextSelection.collapsed(offset: end - 1));
    view.setInput(active);
    await _untilChanged(view, () => view.hasMoreLocal);
    expect(view.matches.single.match.tagData.tagName, '河岸');
    expect(reads.tags, 1); // The explicit ~ starts the active suffix.
    expect(posts, isEmpty);

    final lookup = view.lookupSite();
    expect(view.siteStatus, TagSuggestionSiteStatus.loading);
    expect(view.canLookupSite, isFalse);
    await view.lookupSite();
    await lookup;
    expect(view.siteStatus, TagSuggestionSiteStatus.complete);
    expect(view.canLookupSite, isFalse);
    expect(posts, [('api.e-hentai.org', 'river sk')]);
    final readsAfterLookup = reads.tags;
    expect(readsAfterLookup, 3); // One additional translation batch each for artist and group.
    expect(
      view.matches.map((row) => (row.match.tagData.namespace, row.match.tagData.key, row.match.tagData.tagName, row.source)),
      [
        ('artist', 'river sketch', '河岸', TagSuggestionSource.local),
        ('artist', 'Unseen Map', '地图', TagSuggestionSource.site),
        ('group', 'river studio', null, TagSuggestionSource.site),
      ],
    );
    final remote = view.matches[1].match;
    expect((remote.matchStart, remote.matchEnd, remote.operator), (original.indexOf('~'), end, '~'));
    final replacement = view.replacementFor(remote)!;
    expect(replacement.text, r'title:"Map 🗺 Atlas" ~artist:"Unseen Map$" language:english');
    expect(replacement.selection.extentOffset, replacement.text.indexOf('language:english'));
    final config = SearchConfig(keyword: original);
    expect(
        config.applySearchTagSuggestion(
          searchText: remote.searchText,
          matchStart: remote.matchStart,
          matchEnd: remote.matchEnd,
          tag: remote.tagData,
          operatorPrefix: remote.operator,
        ),
        isTrue);
    expect(config.keyword, 'title:"Map 🗺 Atlas"  language:english');
    expect(config.tags!.single.searchOperator, SearchTagOperator.anyOf);

    view.showMoreLocal();
    expect(view.matches.where((row) => row.source == TagSuggestionSource.local).map((row) => row.match.tagData.tagName), ['河岸', '河湾']);
    expect(view.hasMoreLocal, isFalse);
    expect(reads.tags, readsAfterLookup); // Reuse the local ranking when expanding.
    expect(posts, hasLength(1));

    view.setInput(const TextEditingValue(text: '-"offline river"'));
    await _untilChanged(view, () => view.matches.isNotEmpty);
    await view.lookupSite();
    expect(view.siteStatus, TagSuggestionSiteStatus.failed);
    expect(view.matches.single.match.tagData.tagName, '离线联想');
    expect(view.matches.single.match.operator, '-');

    view.setInput(const TextEditingValue(text: '-"rate river"'));
    await _untilChanged(view, () => view.matches.isNotEmpty);
    final heldRateReply = view.lookupSite();
    final untilHeaders = Stopwatch()..start();
    while (ehRequest.tagSuggestionRetryAfter(SearchResumeSite.eh) == null && untilHeaders.elapsed < const Duration(seconds: 3)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(ehRequest.tagSuggestionRetryAfter(SearchResumeSite.eh), isNotNull);
    expect(view.siteStatus, TagSuggestionSiteStatus.loading);
    expect(view.matches.single.match.tagData.tagName, '限流联想');

    // The announced cooldown applies even while the old response body is pending.
    view.setInput(const TextEditingValue(text: 'a:"river sk"'));
    await view.lookupSite();
    await _untilChanged(view, () => view.matches.isNotEmpty);
    expect(view.siteStatus, TagSuggestionSiteStatus.rateLimited);
    expect(view.retryAfter, isNotNull);
    expect(view.matches.single.match.tagData.tagName, '河岸');
    expect(posts, hasLength(3));
    releaseRateReply.complete();
    await heldRateReply;

    ehSetting.site.value = 'EX';
    view.setInput(const TextEditingValue(text: 'redirect'));
    await view.lookupSite();
    expect(view.siteStatus, TagSuggestionSiteStatus.failed);
    expect(posts.last, ('exhentai.org', 'redirect'));
    expect(site.requests, hasLength(4));

    view.setInput(const TextEditingValue(text: '"api error"'));
    await view.lookupSite();
    expect(view.siteStatus, TagSuggestionSiteStatus.failed);
    expect(site.requests, hasLength(5));
  });

  test('late site replies cannot survive edit, composition, site, account, clear or disposal', () async {
    _library();
    final site = await FavoriteBrowseSite.start(allowEx: true);
    addTearDown(site.close);
    final pending = <String, ({Completer<void> arrived, Completer<void> release})>{};
    site.tagSuggestions = (request, text) async {
      if (pending[text] case final held?) {
        held.arrived.complete();
        await held.release.future;
      }
      _writeTags(request, [('artist', '$text sample')]);
      return false;
    };
    final view = MacosTagSuggestionsController(automaticSiteFallback: false);
    var disposed = false;
    addTearDown(() {
      for (final held in pending.values) {
        if (!held.release.isCompleted) {
          held.release.complete();
        }
      }
      if (!disposed) {
        view.dispose();
      }
    });

    Future<void> expectStale(String query, FutureOr<void> Function() change) async {
      final held = pending[query] = (arrived: Completer<void>(), release: Completer<void>());
      view.setInput(TextEditingValue(text: query));
      final lookup = view.lookupSite();
      await held.arrived.future.timeout(const Duration(seconds: 3));
      await change();
      held.release.complete();
      await lookup;
      expect(view.matches.map((row) => row.match.tagData.key), isNot(contains('$query sample')));
    }

    await expectStale('paper', () async {
      view.setInput(const TextEditingValue(text: 'atlas'));
      await view.lookupSite();
      expect(view.matches.single.match.tagData.key, 'atlas sample');
    });
    expect(view.matches.single.match.tagData.key, 'atlas sample');
    await expectStale('brush', () {
      view.setInput(const TextEditingValue(text: 'brush', composing: TextRange(start: 0, end: 5)));
      expect(view.canLookupSite, isFalse);
    });
    await expectStale('frame', () {
      ehSetting.site.value = 'EX';
      ehSetting.site.value = 'EH';
    });
    await expectStale('graph', () => userSetting.ipbMemberId.value = 992);
    await expectStale('canvas', () async {
      view.clear();
      view.setInput(const TextEditingValue(text: 'canvas'));
      expect(view.canLookupSite, isFalse);
      await view.lookupSite();
    });
    expect(view.canLookupSite, isTrue);
    await expectStale('poster', () {
      view.dispose();
      disposed = true;
    });
    expect(site.requests, hasLength(7));
  });

  test('a missing library uses the existing debounce only in surfaces that allow the fallback', () async {
    _library(installed: false);
    final site = await FavoriteBrowseSite.start();
    addTearDown(site.close);
    final words = <String>[];
    site.tagSuggestions = (request, text) {
      words.add(text);
      _writeTags(request, [('artist', 'field notes')]);
      return false;
    };
    final search = MacosTagSuggestionsController(automaticSiteFallback: true);
    final dialog = MacosTagSuggestionsController(automaticSiteFallback: false);
    addTearDown(search.dispose);
    addTearDown(dialog.dispose);

    search.setInput(const TextEditingValue(text: 'fie'));
    search.setInput(const TextEditingValue(text: 'field', composing: TextRange(start: 0, end: 5)));
    dialog.setInput(const TextEditingValue(text: 'artist:'));
    expect(dialog.canLookupSite, isFalse);
    dialog.setInput(const TextEditingValue(text: 'field'));
    await Future<void>.delayed(const Duration(milliseconds: 330));
    expect(words, isEmpty);
    expect(search.canLookupSite, isFalse);
    expect(dialog.canLookupSite, isTrue);

    search.setInput(const TextEditingValue(text: 'field'));
    await _untilChanged(search, () => search.siteStatus == TagSuggestionSiteStatus.complete);
    expect(search.matches.single.source, TagSuggestionSource.site);
    await search.lookupSite();
    search.setInput(const TextEditingValue(text: 'field', selection: TextSelection.collapsed(offset: 3)));
    await Future<void>.delayed(const Duration(milliseconds: 330));
    expect(words, ['field']);
    expect(search.canLookupSite, isTrue);
  });
}

AppDb _library({_TagReads? reads, bool withFrequency = false, bool installed = true}) {
  final previousDb = appDb;
  final previousLocalConfig = localConfigService;
  final previousLog = log;
  final previousPreferences = preferenceSetting;
  final previousTranslation = tagTranslationService;
  final previousRanking = tagSearchOrderOptimizationService;
  final previousIsolate = isolateService;
  final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final native = NativeDatabase.memory();
  final db = appDb = AppDb.forTesting(reads == null ? native : native.interceptWith(reads));
  localConfigService = LocalConfigService(db);
  log = _QuietLog();
  isolateService = _InlineIsolate();
  preferenceSetting = PreferenceSetting()
    ..enableTagZHTranslation.value = installed
    ..enableTagZHSearchOrderOptimization.value = withFrequency;
  tagTranslationService = TagTranslationService()..loadingState.value = installed ? LoadingState.success : LoadingState.idle;
  tagSearchOrderOptimizationService = TagSearchOrderOptimizationService()..loadingState.value = LoadingState.success;
  addTearDown(() async {
    await db.close();
    appDb = previousDb;
    localConfigService = previousLocalConfig;
    log = previousLog;
    preferenceSetting = previousPreferences;
    tagTranslationService = previousTranslation;
    tagSearchOrderOptimizationService = previousRanking;
    isolateService = previousIsolate;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
  });
  return db;
}

void _writeTags(HttpRequest request, List<(String, String)> tags, {String? next}) {
  request.response
    ..headers.contentType = ContentType.json
    ..write(jsonEncode({
      'tags': {
        for (final (i, (namespace, key)) in tags.indexed) '$i': {'ns': namespace, 'tn': key}
      },
      if (next != null) 'next': next,
    }));
}

Future<void> _untilChanged(MacosTagSuggestionsController view, bool Function() done) async {
  if (done()) {
    return;
  }
  final change = Completer<void>();
  void check() {
    if (!change.isCompleted && done()) {
      change.complete();
    }
  }

  view.addListener(check);
  try {
    await change.future.timeout(const Duration(seconds: 3));
  } finally {
    view.removeListener(check);
  }
}

class _TagReads extends QueryInterceptor {
  int tags = 0;
  final count = <int>[];

  void reset() {
    tags = 0;
    count.clear();
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains('FROM "tag"')) {
      tags++;
    } else if (statement.contains('FROM "tag_count"')) {
      count.add(args.length);
    }
    return executor.runSelect(statement, args);
  }
}

class _InlineIsolate extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async => await callback(message);
}

class _QuietLog extends LogService {
  @override
  void info(Object message, [bool withStack = false]) {}

  @override
  void debug(Object message, [bool withStack = false]) {}

  @override
  void trace(Object message, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
