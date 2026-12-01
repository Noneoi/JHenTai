import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/search_tag.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('browses only a page from the installed SQLite library and reads replacements', () async {
    final previousDb = appDb;
    final previousLog = log;
    final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    log = _QuietLog();
    final reads = _TagReads();
    final db = appDb = AppDb.forTesting(NativeDatabase.memory().interceptWith(reads));
    addTearDown(() async {
      await db.close();
      appDb = previousDb;
      log = previousLog;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
    });

    final library = TagTranslationService();
    expect(library.isReady, isFalse);
    expect(await library.browseTagNamespaces(), isEmpty);
    final empty = await library.browseTagPage(namespace: 'artist');
    expect(empty.tags, isEmpty);
    expect(empty.nextKey, isNull);

    await db.batch((batch) => batch.insertAll(db.tag, const [
          TagData(namespace: 'artist', key: 'river view', tagName: '河景'),
          TagData(namespace: 'artist', key: 'shared', tagName: 'Élan'),
          TagData(namespace: 'artist', key: 'map sketch', tagName: '河流_100%', intro: 'long description', links: 'link'),
          TagData(namespace: 'artist', key: 'book', tagName: '书', translatedNamespace: '作者'),
          TagData(namespace: 'artist', key: 'atlas'),
          TagData(namespace: 'group', key: 'shared'),
          TagData(namespace: 'rows', key: 'artist', tagName: '作者'),
        ]));

    expect(await library.browseTagNamespaces(), ['artist', 'group']);
    final first = await library.browseTagPage(namespace: 'artist', pageSize: 2);
    expect(first.tags.map((tag) => tag.key), ['atlas', 'book']);
    expect(first.nextKey, 'book');
    expect(reads.last.rows, 3);
    expect(reads.last.statement, isNot(contains('"intro"')));
    expect(reads.last.statement, isNot(contains('"links"')));
    final second = await library.browseTagPage(namespace: 'artist', pageSize: 2, afterKey: first.nextKey);
    final last = await library.browseTagPage(namespace: 'artist', pageSize: 2, afterKey: second.nextKey);
    expect(second.tags.map((tag) => tag.key), ['map sketch', 'river view']);
    expect(last.tags.map((tag) => tag.key), ['shared']);
    expect(last.nextKey, isNull);
    final group = (await library.browseTagPage(namespace: 'group')).tags.single;
    expect({first.tags.first.libraryIdentity, last.tags.single.libraryIdentity, group.libraryIdentity}, hasLength(3));

    expect((await library.browseTagPage(namespace: 'artist', text: 'RIV')).tags.single.key, 'river view');
    final translated = await library.browseTagPage(namespace: 'artist', text: '河', pageSize: 1);
    expect(translated.tags.single.key, 'map sketch');
    expect((await library.browseTagPage(namespace: 'artist', text: '河', afterKey: translated.nextKey)).tags.single.key, 'river view');
    expect((await library.browseTagPage(namespace: 'artist', text: '_100%')).tags.single.key, 'map sketch');
    expect((await library.browseTagPage(namespace: 'artist', text: 'Élan')).tags.single.key, 'shared');

    await db.transaction(() async {
      await db.delete(db.tag).go();
      await db.into(db.tag).insert(const TagData(namespace: 'language', key: 'sample'));
    });
    expect(await library.browseTagNamespaces(), ['language']);
    expect((await library.browseTagPage(namespace: 'artist')).tags, isEmpty);
    expect((await library.browseTagPage(namespace: 'language')).tags.single.key, 'sample');
  });
}

class _TagReads extends QueryInterceptor {
  late ({String statement, int rows}) last;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    final result = await executor.runSelect(statement, args);
    last = (statement: statement, rows: result.length);
    return result;
  }
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
