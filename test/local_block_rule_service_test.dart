import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/config.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_comment.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/service/built_in_blocked_user_service.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

typedef _Field = LocalBlockAttributeEnum;
typedef _Op = LocalBlockPatternEnum;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LocalBlockRuleService service;

  setUp(() async {
    final previousDb = appDb;
    final previousLog = log;
    final previousService = localBlockRuleService;
    final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    log = _QuietLog();
    final db = appDb = AppDb.forTesting(NativeDatabase.memory());
    service = localBlockRuleService = LocalBlockRuleService();
    addTearDown(() async {
      await db.close();
      appDb = previousDb;
      log = previousLog;
      localBlockRuleService = previousService;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
    });
    await service.doInitBean();
  });

  Future<void> save(String group, List<LocalBlockRule> rules) async {
    final result = await service.replaceBlockRulesByGroup(group, rules);
    expect(result.success, isTrue, reason: result.msg);
  }

  test('no rules and unknown targets return independent growable copies', () async {
    final items = [_gallery(3), _gallery(1)];
    final results = await service.executeRules(items);
    expect(results, items);
    results.add(_gallery(2));
    final filter = await service.watchGalleryRules().first;
    filter(items).clear();
    expect(items.map((g) => g.gid), [3, 1]);
    final unknown = <Object>[items.first];
    (await service.executeRules(unknown)).clear();
    expect(unknown, hasLength(1));
  });

  test('all 23 original field and operator pairs retain their matching and serialization semantics', () async {
    final galleries = [
      _gallery(42, title: 'Atlas 1', uploader: 'Quill', tags: [const TagData(namespace: 'artist', key: 'ink')]),
      _gallery(7, title: 'atlas 1', uploader: 'quill', tags: [const TagData(namespace: 'group', key: 'Ink')]),
    ];
    final comments = [
      _comment(1, userId: 42, name: 'Reader', score: '+1.5', body: 'See <b>Map</b>'),
      _comment(2, userId: 7, name: 'reader', score: '-0.5', body: 'See map'),
    ];
    // The last column identifies the one input that should remain visible.
    final cases = <(_Field, _Op, String, int)>[
      (_Field.tag, _Op.equal, 'artist:ink', 1),
      (_Field.uploader, _Op.equal, 'Quill', 1),
      (_Field.gid, _Op.equal, '42', 1),
      (_Field.userName, _Op.equal, 'Reader', 1),
      (_Field.userId, _Op.equal, '42', 1),
      (_Field.score, _Op.gt, '-0.5', 1),
      (_Field.score, _Op.gte, '1.5', 1),
      (_Field.score, _Op.st, '1.5', 0),
      (_Field.score, _Op.ste, '-0.5', 0),
      (_Field.title, _Op.like, 'At', 1),
      (_Field.tag, _Op.like, 't:in', 1),
      (_Field.uploader, _Op.like, 'Qu', 1),
      (_Field.userName, _Op.like, 'Re', 1),
      (_Field.content, _Op.like, 'Map', 1),
      (_Field.title, _Op.notContain, 'At', 0),
      (_Field.tag, _Op.notContain, 't:in', 0),
      (_Field.uploader, _Op.notContain, 'Qu', 0),
      (_Field.userName, _Op.notContain, 'Re', 0),
      (_Field.title, _Op.regex, r'^Atlas \d$', 1),
      (_Field.tag, _Op.regex, r'^artist:i.k$', 1),
      (_Field.uploader, _Op.regex, r'^Q\w+$', 1),
      (_Field.userName, _Op.regex, r'^R\w+$', 1),
      (_Field.content, _Op.regex, r'^See M.p$', 1),
    ];
    expect(
        cases.map((row) => (row.$1, row.$2)),
        unorderedEquals([
          for (final op in _Op.values)
            for (final field in op.attributes) (field, op),
        ]));
    for (final (field, op, expression, visible) in cases) {
      final rule = _rule(field, expression, op);
      await save('pair', [LocalBlockRule.fromJson(rule.toJson())]);
      if (field.target == LocalBlockTargetEnum.gallery) {
        expect(await service.executeRules(galleries), [galleries[visible]], reason: rule.toString());
      } else {
        expect(await service.executeRules(comments), [comments[visible]], reason: rule.toString());
      }
    }
  });

  test('single equalities are alternatives, with exact spelling, stable order and repeated items', () async {
    final input = [for (var i = 101; i >= 1; i--) _gallery(i, uploader: i.isEven ? 'Ink' : 'ink')];
    input.add(input.first);
    await appDb.batch((batch) {
      for (var i = 3; i <= 101; i += 3) {
        batch.insert(appDb.blockRule, _row('id-$i', 30, 0, '$i'));
      }
      batch.insert(appDb.blockRule, _row('duplicate', 30, 0, '3'));
      batch.insert(appDb.blockRule, _row('padded', 30, 0, '001'));
      batch.insert(appDb.blockRule, _row('author', 20, 0, 'Ink'));
    });
    final expected = [
      for (var i = 101; i > 0; i -= 2)
        if (i % 3 != 0) i,
      101
    ];
    final direct = await service.executeRules(input);
    final filter = await service.watchGalleryRules().first;
    expect(direct.map((g) => g.gid), expected);
    expect(filter(input), direct);
    expect(direct.last, same(input.first));
    expect(input, hasLength(102));
  });

  test('a group needs every condition, and negated tags include all raw and complete translated names', () async {
    const ink = TagData(namespace: 'artist', key: 'ink', translatedNamespace: '作者', tagName: '墨');
    const blue = TagData(namespace: 'color', key: 'blue', translatedNamespace: '颜色', tagName: '蓝');
    const partial = TagData(namespace: 'artist', key: 'other', tagName: '墨');
    final input = [
      _gallery(1, title: 'Atlas 1', tags: [ink]),
      _gallery(2, title: 'Atlas 2', tags: [ink, blue]),
      _gallery(3, title: 'atlas 3', tags: [ink]),
      _gallery(4, title: 'Atlas 4', tags: [partial]),
      _gallery(5, title: 'Atlas 5', uploader: 'Ada'),
      _gallery(6, title: 'Atlas 6', uploader: 'adam'),
    ];
    await save('translated', [
      _rule(_Field.title, r'^Atlas \d$', _Op.regex),
      _rule(_Field.tag, '作者:墨'),
      _rule(_Field.tag, '蓝', _Op.notContain),
    ]);
    await save('uploader', [_rule(_Field.uploader, 'Ada'), _rule(_Field.gid, '5')]);
    expect((await service.executeRules(input)).map((g) => g.gid), [2, 3, 4, 6]);
    await save('translated', [_rule(_Field.tag, 'artist:ink'), _rule(_Field.tag, r'^颜色:蓝$', _Op.regex)]);
    await save('uploader', [_rule(_Field.uploader, 'ad', _Op.like), _rule(_Field.title, '6', _Op.like)]);
    expect((await service.executeRules(input)).map((g) => g.gid), [1, 3, 4, 5]);
    await save('translated', [_rule(_Field.tag, '作者:墨')]);
    await save('uploader', [_rule(_Field.tag, 'null:墨')]);
    expect((await service.executeRules(input)).map((g) => g.gid), [4, 5, 6]);
  });

  test('missing attributes have no positive matches and satisfy not-contain', () async {
    final galleries = [_gallery(1), _gallery(2, uploader: 'Ada'), _gallery(3, uploader: 'other')];
    await save('author', [_rule(_Field.uploader, 'Ada', _Op.notContain), _rule(_Field.tag, 'x', _Op.notContain)]);
    expect(await service.executeRules(galleries), [galleries[1]]);
    final comments = [
      _comment(1),
      _comment(2, name: 'Ada', body: 'see <b>map</b>'),
      _comment(3, name: 'Ada', body: 'link'),
      _comment(4, name: 'adam', body: 'see map'),
    ];
    await save('name', [_rule(_Field.userName, 'Ada', _Op.notContain)]);
    await save('text', [_rule(_Field.content, r'^see map$', _Op.regex), _rule(_Field.userName, 'da', _Op.like)]);
    expect(await service.executeRules(comments), [comments[2]]);
    await save('name', [_rule(_Field.userId, '0')]);
    await save('text', [_rule(_Field.content, '<b>', _Op.like)]);
    expect(await service.executeRules(comments), comments);
  });

  test('score operators respect boundaries and an unreadable score only fails its condition', () async {
    final input = [
      _comment(1, score: '-2.5'),
      _comment(2, score: 'bad'),
      _comment(3, score: '+1'),
      _comment(4, score: '1.5'),
      _comment(5),
      _comment(6, score: 'NaN'),
      _comment(7, score: 'Infinity'),
      _comment(8, name: 'skip'),
    ];
    await save('name', [_rule(_Field.userName, 'skip')]);
    for (final entry in {
      _Op.gt: [1, 2, 3, 5, 6, 7],
      _Op.gte: [1, 2, 5, 6, 7],
      _Op.st: [2, 3, 4, 5, 6, 7],
      _Op.ste: [2, 4, 5, 6, 7],
    }.entries) {
      await save('score', [_rule(_Field.score, '1', entry.key)]);
      expect((await service.executeRules(input)).map((c) => c.id), entry.value, reason: entry.key.name);
    }
  });

  test('Drift snapshots keep their own indexes, while providers are read live and keep independent groups', () async {
    final input = [_gallery(1), _gallery(2), _gallery(3)];
    final stream = StreamIterator(service.watchGalleryRules());
    addTearDown(stream.cancel);
    Future<GalleryBlockFilter> next() async {
      expect(await stream.moveNext(), isTrue);
      return stream.current;
    }

    final empty = await next();
    await save('same', [_rule(_Field.gid, '1')]);
    final first = await next();
    await save('other target', [_rule(_Field.userId, '3')]);
    final rule = (await service.getBlockRules()).firstWhere((rule) => rule.groupId == 'same');
    rule.expression = '2';
    expect((await service.upsertBlockRule(rule)).success, isTrue);
    final second = await next();
    expect(empty(input), input);
    expect(first(input), input.skip(1));
    expect(second(input), [input.first, input.last]);

    final extra = _GalleryRules({
      'same': [_rule(_Field.gid, '3')],
      'empty': [],
      'invalid': [_rule(_Field.gid, '1'), _rule(_Field.title, '[', _Op.regex)],
      'mixed': [_rule(_Field.gid, '1'), _rule(_Field.userId, '1')],
    });
    service.registerExtraBlockRuleProvider(extra);
    expect(second(input), [input.first]);
    extra.extraGroupedRules['same']!.single.expression = '1';
    expect(second(input), [input.last]);
    service.unregisterExtraBlockRuleProvider(extra);
    expect(second(input), [input.first, input.last]);
    await service.removeLocalBlockRulesByGroupId('same');
    expect((await next())(input), input);
    expect(second(input), [input.first, input.last]);
  });

  test('bad codes, combinations, patterns and mixed targets disable their entire group only', () async {
    await appDb.batch((batch) {
      for (final row in [
        _row('unknown', 999, 0, 'x'),
        _row('unknown pattern', 0, 999, 'x'),
        _row('invalid pattern', 0, 0, 'x'),
        _row('wrong attribute', 100, 0, 'x'),
        _row('bad regex', 0, 70, '['),
        _row('empty', 0, 50, ''),
        _row('mixed', 110, 0, '1', target: 1),
        _row('unknown target', 30, 0, '1', target: 999),
      ]) {
        batch.insert(appDb.blockRule, _row(row.groupId.value, 30, 0, '1'));
        batch.insert(appDb.blockRule, row);
      }
      batch.insert(appDb.blockRule, _row('score', 120, 10, 'oops', target: 1));
      batch.insert(appDb.blockRule, _row('score', 110, 0, '1', target: 1));
      batch.insert(appDb.blockRule, _row('valid', 30, 0, '2'));
      batch.insert(appDb.blockRule, _row('valid user', 110, 0, '2', target: 1));
    });
    final galleries = [_gallery(1), _gallery(2)];
    final comments = [_comment(1, userId: 1), _comment(2, userId: 2)];
    expect(await service.executeRules(galleries), [galleries.first]);
    expect((await service.watchGalleryRules().first)(galleries), [galleries.first]);
    expect(await service.executeRules(comments), [comments.first]);
    expect((await service.getBlockRules()).map((rule) => rule.groupId), containsAll(['valid', 'valid user']));
  });

  test('built-in users match by ID or exact name across toggles, replacement and clearing', () async {
    final previousPreferences = preferenceSetting;
    preferenceSetting = PreferenceSetting()..useBuiltInBlockedUsers.value = true;
    addTearDown(() => preferenceSetting = previousPreferences);
    final provider = BuiltInBlockedUserService();
    await provider.doInitBean();
    final comments = [
      _comment(1, userId: 10, name: 'Renamed'),
      _comment(2, userId: 99, name: 'One'),
      _comment(3, name: 'Two'),
      _comment(4, userId: 20),
      _comment(5, name: 'one'),
      _comment(6, name: 'Two more'),
      _comment(7),
      _comment(8, name: ''),
    ];
    Future<Iterable<int>> visible() async => (await service.executeRules(comments)).map((comment) => comment.id);

    expect(await service.executeRules(comments), comments);
    const one = {'userId': 10, 'name': 'One'};
    const two = {'userId': 20, 'name': 'Two'};
    provider.applyBeanConfig(jsonEncode([one]));
    expect(await visible(), [3, 4, 5, 6, 7, 8]);
    provider.applyBeanConfig(jsonEncode([one, two, one]));
    expect(await visible(), [5, 6, 7, 8]);
    expect(jsonDecode(provider.toConfigString()), [one, two, one]);
    preferenceSetting.useBuiltInBlockedUsers.value = false;
    await save('local', [_rule(_Field.userName, 'one')]);
    expect(await visible(), [1, 2, 3, 4, 6, 7, 8]);
    await service.removeLocalBlockRulesByGroupId('local');
    provider.applyBeanConfig(jsonEncode([two]));
    preferenceSetting.useBuiltInBlockedUsers.value = true;
    expect(await visible(), [1, 2, 5, 6, 7, 8]);
    provider.applyBeanConfig('[{"userId":20,"name":""}]');
    expect(await visible(), [1, 2, 3, 5, 6, 7, 8]);
    provider.applyBeanConfig('[]');
    expect(provider.blockedUsers, isEmpty);
    expect(provider.extraGroupedRules, isEmpty);
    expect(await service.executeRules(comments), comments);
  });

  test('quick-add blocks a title independently of a narrower group and leaves that group intact', () async {
    await save('pair', [_rule(_Field.title, 'Atlas', _Op.like), _rule(_Field.uploader, 'X')]);
    final original = await appDb.select(appDb.blockRule).get();
    final input = [
      _gallery(1, title: 'Atlas 1', uploader: 'X'),
      _gallery(2, title: 'Atlas 2', uploader: 'Y'),
      _gallery(3, title: 'atlas 3', uploader: 'X'),
      _gallery(4, title: 'Map', uploader: 'X'),
    ];
    final snapshots = StreamIterator(service.watchGalleryRules());
    addTearDown(snapshots.cancel);
    expect(await snapshots.moveNext(), isTrue);
    expect(snapshots.current(input), input.skip(1));
    expect(await service.executeRules(input), input.skip(1));

    final title = _rule(_Field.title, 'Atlas', _Op.like)..groupId = 'standalone';
    expect(await service.insertBlockRuleIfAbsent(title), (success: true, inserted: true, msg: null));
    expect(await snapshots.moveNext(), isTrue);
    expect(snapshots.current(input), input.skip(2));
    expect(await service.executeRules(input), input.skip(2));
    final saved = await appDb.select(appDb.blockRule).get();
    expect(saved.take(2), original);
    expect(saved.singleWhere((row) => row.groupId == 'standalone').expression, 'Atlas');

    title.groupId = 'retry';
    expect(await service.insertBlockRuleIfAbsent(title), (success: true, inserted: false, msg: null));
    expect(await appDb.select(appDb.blockRule).get(), saved);
    await service.removeLocalBlockRulesByGroupId('standalone');
    // Removal should be the next snapshot, with only the original AND group.
    expect(await snapshots.moveNext(), isTrue);
    expect(snapshots.current(input), input.skip(1));
    expect(await appDb.select(appDb.blockRule).get(), original);
  });

  test('unusable groups cannot suppress a quick-add, and concurrent retries insert just once', () async {
    await appDb.batch((batch) {
      for (final group in ['', 'mixed', 'unknown', 'regex']) {
        batch.insert(appDb.blockRule, _row(group, 0, 50, 'Atlas'));
      }
      batch.insert(appDb.blockRule, _row('mixed', 110, 0, '1', target: 1));
      batch.insert(appDb.blockRule, _row('unknown', 999, 0, 'x'));
      batch.insert(appDb.blockRule, _row('regex', 0, 70, '['));
      batch.insert(appDb.blockRule, _row('other field', 20, 50, 'Atlas'));
      batch.insert(appDb.blockRule, _row('other case', 0, 50, 'atlas'));
    });
    final original = await appDb.select(appDb.blockRule).get();
    final input = [_gallery(1, title: 'Atlas'), _gallery(2, title: 'Map')];
    expect(await service.executeRules(input), input);
    final adds = await Future.wait([
      for (final group in ['first', 'second'])
        service.insertBlockRuleIfAbsent(_rule(_Field.title, 'Atlas', _Op.like)..groupId = group),
    ]);
    expect(adds, unorderedEquals([(success: true, inserted: true, msg: null), (success: true, inserted: false, msg: null)]));
    expect(await service.executeRules(input), [input.last]);
    final saved = await appDb.select(appDb.blockRule).get();
    expect(saved, hasLength(original.length + 1));
    expect(saved.take(original.length), original);
  });

  test('a quick-add reports group ID collisions and failed writes without altering existing conditions', () async {
    await save('taken', [_rule(_Field.uploader, 'X')]);
    final original = await appDb.select(appDb.blockRule).get();
    final title = _rule(_Field.title, 'Atlas', _Op.like)..groupId = 'taken';
    final conflict = await service.insertBlockRuleIfAbsent(title);
    expect(conflict.success, isFalse);
    expect(conflict.inserted, isFalse);
    expect(await appDb.select(appDb.blockRule).get(), original);

    title.groupId = 'new';
    await appDb.customStatement('''
      CREATE TRIGGER stop_quick_add BEFORE INSERT ON block_rule
      BEGIN SELECT RAISE(ABORT, 'quick-add rejected'); END
    ''');
    await expectLater(service.insertBlockRuleIfAbsent(title), throwsA(predicate<Object>((error) => error.toString().contains('quick-add rejected'))));
    expect(await appDb.select(appDb.blockRule).get(), original);
    await appDb.customStatement('DROP TRIGGER stop_quick_add');
    expect((await service.insertBlockRuleIfAbsent(title)).inserted, isTrue);
  });

  test('writes reject invalid groups and duplicate quick-adds without changing the saved rule', () async {
    final initial = _rule(_Field.title, 'Atlas', _Op.like)..groupId = 'one';
    expect((await service.insertBlockRuleIfAbsent(initial)).inserted, isTrue);
    final duplicate = _rule(_Field.title, 'Atlas', _Op.like)..groupId = 'two';
    expect(await service.insertBlockRuleIfAbsent(duplicate), (success: true, inserted: false, msg: null));
    expect(await service.existsGroup('two'), isFalse);
    for (final invalid in <List<LocalBlockRule>>[
      [],
      [_rule(_Field.gid, '1'), _rule(_Field.userId, '1')],
      [_rule(_Field.title, 'bad combination')],
      [_rule(_Field.title, '', _Op.like)],
      [_rule(_Field.title, '[', _Op.regex)],
      [_rule(_Field.score, 'oops', _Op.gte)],
      [_rule(_Field.score, 'NaN', _Op.gt)],
    ]) {
      final result = await service.replaceBlockRulesByGroup('one', invalid);
      expect(result.success, isFalse);
      expect(result.msg, isNotEmpty);
    }
    expect((await service.getBlockRules()).single.expression, 'Atlas');
  });

  group('block rule imports', () {
    setUp(() {
      final previousIsolate = isolateService;
      isolateService = _InlineJson();
      addTearDown(() => isolateService = previousIsolate);
    });

    test('file import waits for other writes, skips existing groups and assigns fresh local IDs', () async {
      final ready = Completer<void>();
      final release = Completer<void>();
      final writer = appDb.transaction(() async {
        await appDb.into(appDb.blockRule).insert(_row('local', 30, 0, '1'));
        ready.complete();
        await release.future;
      });
      await ready.future;
      final config = _config([
        _wire('local', 30, 0, '999'),
        _wire('new', 20, 0, 'Ada'),
        _wire('comment', 120, 40, '-1', target: 1),
        _wire('new', 0, 50, 'Map'),
      ]);
      var finished = false;
      final importing = cloudConfigService.importFile(jsonEncode([config])).whenComplete(() => finished = true);
      await Future<void>.delayed(Duration.zero);
      final returnedWhileLocked = finished;
      release.complete();
      await writer;
      await importing;
      expect(returnedWhileLocked, isFalse);
      final saved = await appDb.select(appDb.blockRule).get();
      expect(saved.map((row) => row.expression), ['1', 'Ada', 'Map', '-1']);
      expect(saved.map((row) => row.id).toSet(), hasLength(4));
      expect(saved.first.id, 1);
      final exported = (await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.blockRules))!;
      expect(exported.version, '1.0.0');
      expect(exported.type.code, 3);
      expect(jsonDecode(exported.config), saved.map((row) => row.toJson()).toList());
      await cloudConfigService.importConfig(config);
      await cloudConfigService.importConfig(_config([]));
      expect(await appDb.select(appDb.blockRule).get(), saved);
    });

    test('overlapping imports never merge or replace conditions of a competing group', () async {
      await appDb.customStatement('''
        CREATE TRIGGER no_replacement BEFORE DELETE ON block_rule
        BEGIN SELECT RAISE(ABORT, 'unexpected deletion'); END
      ''');
      await Future.wait([
        for (final label in ['first', 'second'])
          cloudConfigService.importConfig(_config([
            _wire('shared', 20, 0, label),
            _wire('shared', 0, 50, '$label title'),
            _wire(label, 0, 50, '$label own rule'),
          ])),
      ]);
      final rows = await service.getBlockRules();
      final shared = rows.where((rule) => rule.groupId == 'shared').map((rule) => rule.expression).toList();
      expect(shared, anyOf(equals(['first', 'first title']), equals(['second', 'second title'])));
      expect(rows.map((rule) => rule.groupId), unorderedEquals(['first', 'second', 'shared', 'shared']));
    });

    test('malformed input reports a validation error without applying earlier groups', () async {
      await save('local', [_rule(_Field.gid, '3')]);
      final original = await appDb.select(appDb.blockRule).get();
      final valid = _wire('new', 30, 0, '1');
      for (final invalid in [
        null,
        {...valid, 'groupId': null},
        {...valid, 'expression': 2},
        {...valid, 'attribute': 999},
        _wire('invalid', 0, 0, 'wrong operator'),
        _wire('invalid', 0, 70, '['),
        _wire('invalid', 120, 10, 'not a score', target: 1),
        _wire('new', 110, 0, '1', target: 1),
      ]) {
        await expectLater(cloudConfigService.importConfig(_config([valid, invalid])), throwsFormatException);
        expect(await appDb.select(appDb.blockRule).get(), original);
      }
      await expectLater(cloudConfigService.importConfig(_config({'rules': []})), throwsFormatException);
    });

    test('a failure during batch insertion rolls back both imports and local replacements', () async {
      await save('local', [_rule(_Field.gid, '3')]);
      final original = await appDb.select(appDb.blockRule).get();
      await appDb.customStatement('''
        CREATE TRIGGER stop_insert BEFORE INSERT ON block_rule WHEN NEW.expression = 'stop'
        BEGIN SELECT RAISE(ABORT, 'injected insert failure'); END
      ''');
      final rejected = throwsA(predicate<Object>((error) => error.toString().contains('injected insert failure')));
      final config = _config([_wire('first', 30, 0, '1'), _wire('last', 20, 0, 'stop')]);
      await expectLater(cloudConfigService.importConfig(config), rejected);
      expect(await appDb.select(appDb.blockRule).get(), original);
      final replacement = [_rule(_Field.gid, '2'), _rule(_Field.uploader, 'stop')];
      await expectLater(service.replaceBlockRulesByGroup('local', replacement), rejected);
      expect(await appDb.select(appDb.blockRule).get(), original);
      await appDb.customStatement('DROP TRIGGER stop_insert');
      await cloudConfigService.importConfig(config);
      expect((await service.getBlockRules()).map((rule) => rule.expression), ['3', '1', 'stop']);
    });
  });
}

Map<String, Object?> _wire(String group, int field, int pattern, String value, {int target = 0}) =>
    {'id': 1, 'groupId': group, 'target': target, 'attribute': field, 'pattern': pattern, 'expression': value};

CloudConfig _config(Object data) => CloudConfig(
      id: 5,
      shareCode: 'sample',
      identificationCode: 'sample',
      type: CloudConfigTypeEnum.blockRules,
      version: '1.0.0',
      config: jsonEncode(data),
      ctime: DateTime.utc(2024),
    );

class _InlineJson extends IsolateService {
  @override
  Future<dynamic> jsonDecodeAsync(String string) async => jsonDecode(string);

  @override
  Future<String> jsonEncodeAsync(Object object) async => jsonEncode(object);
}

LocalBlockRule _rule(_Field field, String value, [_Op pattern = _Op.equal]) =>
    LocalBlockRule(target: field.target, attribute: field, pattern: pattern, expression: value);

BlockRuleCompanion _row(String group, int field, int pattern, String value, {int target = 0}) =>
    BlockRuleCompanion.insert(groupId: group, target: target, attribute: field, pattern: pattern, expression: value);

Gallery _gallery(int id, {String title = '', String? uploader, List<TagData> tags = const []}) => Gallery(
      galleryUrl: GalleryUrl(isEH: true, gid: id, token: '0123456789'),
      title: title,
      uploader: uploader,
      category: 'sample',
      cover: GalleryImage(url: ''),
      rating: 0,
      hasRated: false,
      publishTime: '',
      isExpunged: false,
      tags: LinkedHashMap.of({
        for (final tag in tags) tag.namespace: [GalleryTag(tagData: tag)],
      }),
    );

GalleryComment _comment(int id, {int? userId, String? name, String score = '', String body = ''}) => GalleryComment(
      id: id,
      userId: userId,
      username: name,
      score: score,
      scoreDetails: [],
      content: html.parseFragment('<p>$body</p>').children.single,
      time: '',
      fromMe: false,
      votedUp: false,
      votedDown: false,
    );

class _GalleryRules implements ExtraBlockRuleProvider {
  _GalleryRules(this.extraGroupedRules);

  @override
  final Map<String, List<LocalBlockRule>> extraGroupedRules;

  @override
  LocalBlockTargetEnum get target => LocalBlockTargetEnum.gallery;
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
