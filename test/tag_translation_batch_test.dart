import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_logic.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/tag_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const artist = TagData(namespace: 'artist', key: 'shared', tagName: '甲', translatedNamespace: '作者');
  const group = TagData(namespace: 'group', key: 'shared', tagName: '乙', translatedNamespace: '社团');
  const alias = TagData(namespace: 'a', key: 'shared', tagName: '丙');
  const missing = TagData(namespace: 'artist', key: 'Shared', tagName: 'existing');

  test('a page uses the outer namespace across rows and keeps individual tag metadata and misses', () async {
    final reads = useTestTagLibrary();
    await appDb.batch((batch) => batch.insertAll(appDb.tag, [artist, group, alias]));
    final page = GalleryPageLogic();
    addTearDown(page.state.scrollController.dispose);
    final first = selectionGallery(1);
    final second = selectionGallery(2);
    final voted = GalleryTag(tagData: alias, voteStatus: EHTagVoteStatus.up);
    first.tags['artist'] = [voted, GalleryTag(tagData: missing), GalleryTag(tagData: alias)];
    second.tags['group'] = [GalleryTag(tagData: alias)];
    second.tags['artist'] = [GalleryTag(tagData: alias)];
    final result = await page.postHandleNewGalleries([first, second]);
    expect(result, [first, second]);
    expect(first.tags['artist']!.first, same(voted));
    expect(voted.voteStatus, EHTagVoteStatus.up);
    expect(first.tags['artist']!.map((tag) => tag.tagData), [artist, missing, artist]);
    expect(second.tags['group']!.single.tagData, group);
    expect(second.tags['artist']!.single.tagData, artist);
    expect(reads.arguments, [
      ['artist', 'shared', 'Shared'],
      ['group', 'shared'],
    ]);
  });

  test('raw library aliases stay distinct and disabling translation makes no lookups', () async {
    final reads = useTestTagLibrary();
    await appDb.batch((batch) => batch.insertAll(appDb.tag, [artist, group, alias]));
    final service = tagTranslationService;
    final input = [group, alias, artist, missing, alias];
    final originals = [for (final tag in input) await service.getTagTranslation(tag.namespace, tag.key) ?? tag];
    expect(reads.arguments, hasLength(5));
    reads.arguments.clear();
    expect(await service.translateTagDatasIfNeeded(input), originals);
    expect(reads.arguments, hasLength(3));

    reads.arguments.clear();
    preferenceSetting.enableTagZHTranslation.value = false;
    final tag = GalleryTag(tagData: alias);
    await service.translateTagsIfNeeded({
      'artist': [tag]
    });
    expect(tag.tagData, same(alias));
    expect(await service.translateTagDatasIfNeeded(input), isEmpty);
    expect(reads.arguments, isEmpty);
  });

  for (final count in [499, 500, 501]) {
    test('splits $count distinct keys per namespace after deduplication', () async {
      final reads = useTestTagLibrary();
      final keys = List.generate(count, (i) => TagData(namespace: 'artist', key: 'key-$i'));
      final rows = [for (final item in keys) TagData(namespace: item.namespace, key: item.key, tagName: 'name-${item.key}')];
      await appDb.batch((batch) => batch.insertAll(appDb.tag, rows));
      final input = [keys.last, ...keys, keys.first, keys.last];
      expect(await tagTranslationService.translateTagDatasIfNeeded(input), [rows.last, ...rows, rows.first, rows.last]);
      expect(reads.arguments.map((args) => args.length - 1), count == 501 ? [500, 1] : [count]);
      expect(reads.arguments.expand((args) => args.skip(1)).toSet(), keys.map((tag) => tag.key).toSet());
    });
  }

  test('a replacement during the first batch cannot partially translate a page', () async {
    final reads = useTestTagLibrary();
    await appDb.batch((batch) => batch.insertAll(appDb.tag, [artist, group]));
    reads.onTagRead = () async {
      tagTranslationService.timeStamp.value = 'replacement';
    };
    final first = GalleryTag(tagData: alias);
    final second = GalleryTag(tagData: alias);
    await tagTranslationService.translateTagsIfNeeded({
      'artist': [first],
      'group': [second]
    });
    expect(reads.arguments, hasLength(1));
    expect([first.tagData, second.tagData], [alias, alias]);
  });
}
