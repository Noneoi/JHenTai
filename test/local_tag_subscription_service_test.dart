import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/local_tag_subscription_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/read_later_service.dart';

const _artist = TagData(namespace: 'artist', key: 'sample ink', translatedNamespace: '作者', tagName: '示例画师');
const _group = TagData(namespace: 'group', key: 'sample ink', translatedNamespace: '团队', tagName: '示例团队');

void main() {
  setUp(() async {
    final root = await Directory.systemTemp.createTemp('jhentai-local-tags-');
    final oldPaths = pathService;
    final oldDb = appDb;
    final oldLog = log;
    final oldDbWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    appDb = AppDb();
    log = _SilentLog();
    addTearDown(() async {
      await appDb.close();
      appDb = oldDb;
      pathService = oldPaths;
      log = oldLog;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = oldDbWarning;
      await root.delete(recursive: true);
    });
  });

  test('reopened SQLite stores full tag identities and translation snapshots', () async {
    const circle = TagData(namespace: 'circle', key: 'sample ink', translatedNamespace: '社团', tagName: '示例社团');
    expect(await localTagSubscriptionService.listTags(), isEmpty);
    expect(await localTagSubscriptionService.add(_artist), isTrue);
    expect(await localTagSubscriptionService.add(_group), isTrue);
    expect(await localTagSubscriptionService.add(circle), isTrue);
    expect(
      await localTagSubscriptionService.add(const TagData(namespace: 'a', key: ' sample ink ', tagName: 'Alternate label')),
      isFalse,
    );
    await appDb.close();
    appDb = AppDb();
    final reopened = LocalTagSubscriptionService(appDb);
    expect(await reopened.contains(_artist), isTrue);
    expect(await reopened.contains(_group), isTrue);
    expect(await reopened.contains(circle), isTrue);
    expect(await reopened.listTags(), unorderedEquals([_artist, _group, circle]));
    expect(await reopened.remove(circle), isTrue);
    expect(await reopened.contains(circle), isFalse);
    expect(await reopened.contains(_group), isTrue);
    expect(await reopened.remove(_artist), isTrue);
    expect(await reopened.remove(_artist), isFalse);
    expect(await reopened.contains(_artist), isFalse);
    expect(await reopened.listTags(), [_group]);
  });

  test('separate SQLite connections see commits and other local and cloud keys stay independent', () async {
    final otherDb = AppDb();
    addTearDown(otherDb.close);
    final other = LocalTagSubscriptionService(otherDb);
    const gallery = 'https://e-hentai.org/g/991/fixture001/';
    const savedSearches = '[]';
    await readLaterService.add(galleryUrl: gallery, title: 'Synthetic gallery');
    await localConfigService.write(configKey: ConfigEnum.quickSearch, value: savedSearches);

    expect(await other.listTags(), isEmpty);
    expect(await localTagSubscriptionService.add(_artist), isTrue);
    expect(await other.add(_artist), isFalse);
    expect(await other.add(_group), isTrue);
    expect(await localTagSubscriptionService.listTags(), unorderedEquals([_group, _artist]));
    expect(await other.remove(_artist), isTrue);
    expect(await localTagSubscriptionService.listTags(), [_group]);
    expect((await readLaterService.listEntries()).single.galleryUrl.url, gallery);
    expect((await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.quickSearch))?.config, savedSearches);
    expect(await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.readIndexRecord), isNull);
  });

  test('uses exact qualified terms in the regular gallery query and keeps all selected namespaces', () {
    final result = localTagSubscriptionService.buildSearch([
      _artist,
      const TagData(namespace: ' A ', key: ' sample ink '),
      _group,
      const TagData(namespace: 'c', key: 'sample-person v.2', tagName: '第二版'),
    ]);
    expect(result.issue, isNull);
    final config = result.config!;
    expect(config.searchType, SearchType.gallery);
    expect(config.tags?.length, 3);
    expect(config.tags?.first.tagName, _artist.tagName);
    expect(config.toQueryParameters(), {
      'f_search': r'artist:"sample ink$" group:"sample ink$" character:"sample-person v.2$"',
      'f_cats': 0,
    });
  });

  test('reports empty, unsupported, long and excessive selections without returning a partial query', () async {
    expect(localTagSubscriptionService.buildSearch([]), (config: null, issue: LocalTagSearchIssue.emptySelection));
    for (final tag in [
      const TagData(namespace: '', key: 'artist:"example"'),
      const TagData(namespace: 'artist', key: '  \t  '),
      const TagData(namespace: 'artist', key: 'ink" group:"sample'),
      const TagData(namespace: 'artist', key: 'sample\nink'),
      const TagData(namespace: '~artist', key: 'sample ink'),
    ]) {
      expect(localTagSubscriptionService.buildSearch([_artist, tag]), (config: null, issue: LocalTagSearchIssue.invalidTag));
      await expectLater(localTagSubscriptionService.add(tag), throwsArgumentError);
    }
    expect(await localTagSubscriptionService.listTags(), isEmpty);

    final many = List.generate(6, (index) => TagData(namespace: 'artist', key: 'sample $index'));
    expect(localTagSubscriptionService.buildSearch(many).issue, LocalTagSearchIssue.tooManyTags);
    expect(localTagSubscriptionService.buildSearch(many.take(5)).config?.tags?.length, 5);

    const maxKeyLength = LocalTagSubscriptionService.maxSearchLength - r'artist:"$"'.length;
    final max = TagData(namespace: 'artist', key: 'a' * maxKeyLength);
    final tooLong = TagData(namespace: 'artist', key: 'a' * (maxKeyLength + 1));
    expect(localTagSubscriptionService.buildSearch([max]).config?.computeFullKeywords().length, 200);
    expect(localTagSubscriptionService.buildSearch([tooLong]), (config: null, issue: LocalTagSearchIssue.queryTooLong));
    expect(await localTagSubscriptionService.add(tooLong), isTrue);
  });
}

class _SilentLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
