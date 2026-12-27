import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/utils/convert_util.dart';

void main() {
  test('download tags keep the rest of a key, skip broken fields and preserve duplicates', () {
    const raw = ',, artist : A:B:C ,bad,:none,other: , :empty,other:webtoon,,artist:A:B:C,';
    expect(tagDataString2TagDataList(raw), const [
      TagData(namespace: 'artist', key: 'A:B:C'),
      TagData(namespace: 'other', key: 'webtoon'),
      TagData(namespace: 'artist', key: 'A:B:C'),
    ]);
    expect(tagDataString2TagDataList(''), isEmpty);
    expect(tagDataString2TagDataList(',,bad,:'), isEmpty);
    expect(isWebtoonGalleryFromTagString(raw), isTrue);
    expect(isWebtoonGalleryFromTagString('bad,other:webtoon:extra,artist:webtoon'), isFalse);
  });

  test('a full download search pool keeps parsing later tags without retaining new fields', () {
    final pool = <String, TagData>{};
    final raw = ['bad', ':empty', for (var i = 0; i < sharedDownloadTagLimit; i++) 'other:$i'].join(',');
    final first = tagDataString2TagDataList(raw, sharedTags: pool);
    expect(first, hasLength(sharedDownloadTagLimit));
    expect(pool, hasLength(sharedDownloadTagLimit));
    const tail = 'artist:last:key, other : 0 ,other:0,artist:last:key';
    final later = tagDataString2TagDataList(tail, sharedTags: pool);
    expect(later, tagDataString2TagDataList(tail));
    expect(later[2], same(first.first));
    expect(pool, hasLength(sharedDownloadTagLimit));
    expect(pool.containsKey('artist:last:key'), isFalse);
  });

  test('history entries have their own boundaries even with embedded commas and damaged neighbors', () {
    final json = GalleryHistoryModel(
      galleryUrl: const GalleryUrl(isEH: true, gid: 1, token: '1234567890'),
      title: 'Fixture',
      category: 'Misc',
      coverUrl: '',
      pageCount: 1,
      rating: 0,
      language: 'English',
      uploader: '',
      publishTime: '',
      isExpunged: false,
      tags: [],
    ).toJson();
    json['tags'] = ['artist:A:B, C', 'bad', null, ':none', 'group:shared', 2, 'artist:A:B, C', 'artist:'];
    final gallery = galleryHistoryModel2Gallery(GalleryHistoryModel.fromJson(json));
    expect(gallery.tags.keys, ['artist', 'group']);
    expect(gallery.tags['artist']!.map((tag) => tag.tagData.key), ['A:B, C', 'A:B, C']);
    expect(gallery2GalleryHistoryModel(gallery).tags, ['artist:A:B, C', 'artist:A:B, C', 'group:shared']);
    json['tags'] = null;
    expect(galleryHistoryModel2Gallery(GalleryHistoryModel.fromJson(json)).tags, isEmpty);
  });
}
