import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value, driftRuntimeOptions;
import 'package:drift/native.dart' show NativeDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/read_later_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/utils/convert_util.dart';

import 'fixtures/gallery_selection.dart';

const _gid = 900000001;
const _token = 'sample0001';
const _eh = 'https://e-hentai.org/g/$_gid/$_token/';
const _ex = 'https://exhentai.org/g/$_gid/$_token/';
const _otherToken = 'https://e-hentai.org/g/$_gid/sample0002/';

const _cover = 'https://ehgt.org/aa/aa/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-512-600-840-png_250.jpg';
const _anotherCover = 'https://ehgt.org/bb/bb/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-321-800-1200-jpg_250.jpg';
const _webp = 'https://ehgt.org/w/05/012/03456-g7h8j9k0.webp';

Gallery _source(String address, String cover) => selectionGallery(_gid).copyWith(galleryUrl: GalleryUrl.parse(address))..cover.url = cover;

void main() {
  setUp(() async {
    final root = await Directory.systemTemp.createTemp('jhentai-read-later-');
    final previousPathService = pathService;
    final previousDb = appDb;
    final previousLog = log;
    final previousDbWarningSetting = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    appDb = AppDb();
    log = _SilentLog();
    addTearDown(() async {
      await appDb.close();
      appDb = previousDb;
      pathService = previousPathService;
      log = previousLog;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousDbWarningSetting;
      await root.delete(recursive: true);
    });
  });

  test('the displayed title and canonical address survive reopening and duplicate adds', () async {
    const title = '  Synthetic title · 日本語  ';
    await ReadProgressService().updateReadProgress(_gid.toString(), 6);
    expect(await readLaterService.listEntries(), isEmpty);
    expect(
      await readLaterService.add(galleryUrl: 'https://E-HENTAI.ORG/g/0$_gid/$_token?p=2&source=test#section', title: title),
      isTrue,
    );
    expect(await readLaterService.add(galleryUrl: _eh, title: 'Changed title'), isFalse);

    await appDb.close();
    appDb = AppDb();
    final reopened = ReadLaterService(appDb);

    final entry = (await reopened.listEntries()).single;
    expect(entry.title, title);
    expect(entry.galleryUrl.url, _eh);
    expect(await reopened.remove('$_eh?source=test#details'), isTrue);
    expect(await reopened.remove(_eh), isFalse);
    expect(await reopened.listEntries(), isEmpty);
    expect(await ReadProgressService().getReadProgress(_gid), 6);
  });

  test('independent connections can add or remove galleries with the same gid', () async {
    final otherDb = AppDb();
    addTearDown(otherDb.close);
    final other = ReadLaterService(otherDb);

    expect(await readLaterService.listEntries(), isEmpty);
    expect(await other.listEntries(), isEmpty);
    expect(await readLaterService.add(galleryUrl: _eh, title: 'EH'), isTrue);
    expect(await other.add(galleryUrl: '$_eh#source', title: 'Duplicate EH'), isFalse);
    expect(await other.add(galleryUrl: _ex, title: 'EX'), isTrue);
    expect(await readLaterService.add(galleryUrl: _otherToken, title: 'Alternate token'), isTrue);

    expect({
      for (final entry in await other.listEntries()) entry.galleryUrl.url: entry.title
    }, {
      _eh: 'EH',
      _ex: 'EX',
      _otherToken: 'Alternate token',
    });
    expect(await other.remove(_ex), isTrue);
    expect((await readLaterService.listEntries()).map((entry) => entry.galleryUrl.url), unorderedEquals([_eh, _otherToken]));
  });

  test('entries order by first save time and break ties by canonical address', () async {
    for (final address in [_ex, _otherToken, _eh]) {
      await readLaterService.add(galleryUrl: address, title: 'Synthetic title');
    }
    await (appDb.update(appDb.localConfig)..where((row) => row.subConfigKey.equals(_otherToken))).write(
      const LocalConfigCompanion(utime: Value('9')),
    );
    await (appDb.update(appDb.localConfig)..where((row) => row.subConfigKey.isIn([_ex, _eh]))).write(
      const LocalConfigCompanion(utime: Value('10')),
    );

    expect(await readLaterService.add(galleryUrl: _otherToken, title: 'Duplicate'), isFalse);
    expect((await readLaterService.listEntries()).map((entry) => entry.galleryUrl.url), [_eh, _ex, _otherToken]);
  });

  test('only complete gallery addresses with nonblank titles can be saved', () async {
    const badAddresses = [
      'https://example.invalid/open?url=$_eh',
      'https://e-hentai.org.example.invalid/g/$_gid/$_token/',
      'https://reader@e-hentai.org/g/$_gid/$_token/',
      'https://e-hentai.org:8080/g/$_gid/$_token/',
      'http://e-hentai.org/g/$_gid/$_token/',
      'https://e-hentai.org/g/0/$_token/',
      'https://e-hentai.org/g/999999999999999999999/$_token/',
      'https://e-hentai.org/g/$_gid/invalid/',
      'https://e-hentai.org/g/$_gid/${_token}0/',
      '${_eh}extra',
      'See $_eh',
    ];
    for (final address in badAddresses) {
      await expectLater(readLaterService.add(galleryUrl: address, title: 'Synthetic title'), throwsArgumentError);
      await expectLater(readLaterService.contains(address), throwsArgumentError);
      await expectLater(readLaterService.remove(address), throwsArgumentError);
    }
    await expectLater(readLaterService.add(galleryUrl: _eh, title: ' \t'), throwsArgumentError);
    expect(await readLaterService.listEntries(), isEmpty);
    expect(GalleryUrl.tryParse('See $_eh')?.url, _eh);
    expect(GalleryUrl.parse('See $_eh').url, _eh);
  });

  test('noncanonical stored addresses are omitted and the list stays out of cloud read progress', () async {
    await readLaterService.add(galleryUrl: _eh, title: 'Local only');
    final row = await appDb.select(appDb.localConfig).getSingle();
    for (final address in [
      'https://example.invalid/?target=$_eh',
      'https://e-hentai.org/g/0/$_token/',
      'https://e-hentai.org/g/0$_gid/$_token/',
      'https://e-hentai.org/g/9223372036854775808/$_token/',
      'https://E-HENTAI.ORG/g/$_gid/$_token/',
      'https://e-hentai.org/g/$_gid/$_token',
      '$_eh?source=test',
      '${_eh}extra',
    ]) {
      await appDb.into(appDb.localConfig).insert(row.copyWith(subConfigKey: address));
    }

    expect((await readLaterService.listEntries()).single.galleryUrl.url, _eh);
    expect(await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.readIndexRecord), isNull);
  });

  test('an older plain title can acquire a cover without moving or changing, even through a duplicate', () async {
    const original = LocalConfigData(configKey: 'readLater', subConfigKey: _eh, value: '  [Field notes]  ', utime: '5');
    await appDb.into(appDb.localConfig).insert(original);
    await readLaterService.add(galleryUrl: _otherToken, title: original.value, gallery: _source(_otherToken, _anotherCover));
    final before = await readLaterService.listEntries();
    expect(before.map((book) => book.coverUrl), [_anotherCover, null]);
    expect(await readLaterService.add(galleryUrl: _eh, title: 'New name', gallery: _source(_eh, _cover)), isFalse);
    expect(await readLaterService.add(galleryUrl: _eh, title: 'No image'), isFalse);
    await appDb.close();
    appDb = AppDb();
    final books = await readLaterService.listEntries();
    expect(books.map((book) => book.galleryUrl.url), [_otherToken, _eh]);
    expect(books.map((book) => book.title), [original.value, original.value]);
    expect(books.map((book) => book.coverUrl), [_anotherCover, _cover]);
    final rows = await (appDb.select(appDb.localConfig)..where((row) => row.subConfigKey.equals(_eh))).get();
    expect(rows, contains(original));
    expect(rows.singleWhere((row) => row.configKey == 'readLaterCover').utime, original.utime);
    expect(await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.readIndexRecord), isNull);
    await readLaterService.remove(_eh);
    expect((await appDb.select(appDb.localConfig).get()).map((row) => row.subConfigKey), [_otherToken, _otherToken]);
    expect((await readLaterService.listEntries()).single.coverUrl, _anotherCover);
  });

  test('saved card metadata survives reopening without account-specific badges or tag state', () async {
    final gallery = _source(_eh, _cover)
      ..rating = 4.5
      ..language = 'chinese'
      ..pageCount = 52
      ..uploader = 'Paper Garden'
      ..favoriteTagIndex = 1
      ..favoriteTagName = 'Personal shelf';
    gallery.tags['other'] = [
      GalleryTag(tagData: const TagData(namespace: 'other', key: 'pencil', tagName: '铅笔', intro: 'Private note'), voteStatus: EHTagVoteStatus.up),
    ];
    await readLaterService.add(galleryUrl: _eh, title: 'Original name', gallery: gallery);
    await appDb.close();
    appDb = AppDb();
    final restored = (await readLaterService.listEntries()).single.gallery;
    expect(restored.title, 'Original name');
    expect(restored.cover.url, _cover);
    expect(restored.category, gallery.category);
    expect(restored.publishTime, '2026-01-01 10:00');
    expect(restored.pageCount, 52);
    expect(restored.language, 'chinese');
    expect(restored.uploader, 'Paper Garden');
    expect(restored.rating, 4.5);
    expect(restored.isFavorite || restored.hasRated, isFalse);
    expect(restored.tags['other']!.single.tagData.tagName, '铅笔');
    expect(restored.tags['other']!.single.voteStatus, isNull);
    final contents = (await appDb.select(appDb.localConfig).get()).map((item) => item.value).join();
    expect(contents, isNot(contains('Private note')));
    expect(contents, isNot(contains('Personal shelf')));
    gallery.hasRated = true;
    gallery.rating = 1.5;
    await readLaterService.add(galleryUrl: _eh, title: 'Duplicate', gallery: gallery);
    // A personal vote must neither overwrite the known public average nor
    // supply any stars for a new insertion without a known average.
    expect((await readLaterService.listEntries()).single.gallery.rating, 4.5);
    expect((await appDb.select(appDb.localConfig).get()).map((item) => item.value).join(), isNot(contains('"rating":1.5')));
    await readLaterService.remove(_eh);
    await readLaterService.add(galleryUrl: _eh, title: 'Personal vote only', gallery: gallery);
    expect((await readLaterService.listEntries()).single.gallery.rating, 0);
    final broken = _source(_otherToken, _anotherCover)
      ..publishTime = 'broken'
      ..pageCount = 0
      ..rating = double.nan;
    await readLaterService.add(galleryUrl: _otherToken, title: 'Damaged', gallery: broken);
    final sparse = (await readLaterService.listEntries()).first.gallery;
    expect(sparse.publishTime, isEmpty);
    expect(sparse.pageCount, isNull);
    expect(sparse.cover.url, _anotherCover);
  });

  test('EH history lends a cover, never an unattributed vote, and cannot mask a known average', () async {
    final rated = _source(_eh, _cover)
      ..pageCount = 76
      ..rating = 1.5
      ..hasRated = true;
    final history = gallery2GalleryHistoryModel(rated);
    await appDb.into(appDb.galleryHistoryV2).insert(GalleryHistoryV2Data(gid: _gid, jsonBody: jsonEncode(history), lastReadTime: gallerySelectionPublishTime));
    await readLaterService.add(galleryUrl: _eh, title: 'Legacy');
    final borrowed = (await readLaterService.listEntries()).single;
    expect(borrowed.coverUrl, _cover);
    expect(borrowed.gallery.pageCount, 76);
    expect(borrowed.gallery.rating, 0);
    expect(history.rating, 1.5);
    expect(galleryHistoryModel2Gallery(history).rating, 1.5);
    await readLaterService.rememberGallery(borrowed, _source(_eh, '')..rating = 4.5);
    final updated = (await readLaterService.listEntries()).single;
    expect(updated.coverUrl, _cover);
    expect(updated.gallery.rating, 4.5);
    expect(updated.gallery.pageCount, 76);
    final fromHistory = galleryHistoryModel2Gallery(history).copyWith();
    expect(fromHistory.toJson(), isNot(contains('ratingFromHistory')));
    await readLaterService.add(galleryUrl: _eh, title: 'Duplicate', gallery: fromHistory);
    expect((await readLaterService.listEntries()).single.gallery.rating, 4.5);
    expect((await appDb.select(appDb.galleryHistoryV2).getSingle()).jsonBody, jsonEncode(history));
  });

  test('an invalid duplicate retains the cover and sparse listings keep known public fields across restarts', () async {
    final first = _source(_eh, _cover)
      ..language = 'chinese'
      ..uploader = 'Paper Garden'
      ..pageCount = 76
      ..rating = 4.5;
    first.tags['other'] = [GalleryTag(tagData: const TagData(namespace: 'other', key: 'pencil', tagName: '铅笔'))];
    await readLaterService.add(galleryUrl: _eh, title: 'Original', gallery: first);
    await readLaterService.add(galleryUrl: _otherToken, title: 'Neighbor', gallery: _source(_otherToken, ''));
    final sparse = _source(_eh, '$_anotherCover?private=1')
      ..publishTime = ''
      ..category = ''
      ..rating = 0;
    var changes = 0;
    void countChange() => changes++;
    readLaterService.addListener(countChange);
    addTearDown(() => readLaterService.removeListener(countChange));
    expect(await readLaterService.add(galleryUrl: _eh, title: 'Changed', gallery: sparse), isFalse);
    expect(changes, 0);
    await appDb.close();
    appDb = AppDb();
    final books = await readLaterService.listEntries();
    expect(books.map((book) => book.title), ['Neighbor', 'Original']);
    expect(books.map((book) => book.coverUrl), [null, _cover]);
    final card = books.last.gallery;
    expect(card.category, first.category);
    expect(card.publishTime, first.publishTime);
    expect(card.uploader, 'Paper Garden');
    expect(card.pageCount, 76);
    expect(card.rating, 4.5);
    expect(card.language, 'chinese');
    expect(card.tags['other']!.single.tagData.tagName, '铅笔');
    expect((await appDb.select(appDb.localConfig).get()).map((row) => row.value).join(), isNot(contains('private=1')));
    await readLaterService.add(galleryUrl: _eh, title: 'Changed', gallery: _source(_eh, _anotherCover)..pageCount = 89);
    final latest = (await readLaterService.listEntries()).last.gallery;
    expect(latest.cover.url, _anotherCover);
    expect(latest.pageCount, 89);
    expect(latest.uploader, 'Paper Garden');
    expect(latest.rating, 3);
    expect(latest.tags['other']!.single.tagData.tagName, '铅笔');
    expect(changes, 1);
    final revised = _source(_eh, _anotherCover);
    revised.tags['other'] = [GalleryTag(tagData: const TagData(namespace: 'other', key: 'pastel'))];
    await readLaterService.rememberGallery(books.last, revised);
    final snapshot = (await appDb.select(appDb.localConfig).get()).singleWhere((row) => row.configKey == 'readLaterCover' && row.subConfigKey == _eh);
    expect(jsonDecode(snapshot.value), isNot(contains('tagNames')));
    expect((await readLaterService.listEntries()).last.gallery.tags['other']!.single.tagData.key, 'pastel');
  });

  test('an empty detail image keeps the latest committed cover, not the one on the opened row', () async {
    await readLaterService.add(galleryUrl: _eh, title: 'Original', gallery: _source(_eh, _cover));
    final opened = (await readLaterService.listEntries()).single;
    final secondDb = AppDb();
    try {
      await ReadLaterService(secondDb).add(galleryUrl: _eh, title: 'Duplicate', gallery: _source(_eh, _anotherCover));
    } finally {
      await secondDb.close();
    }
    await readLaterService.rememberGallery(opened, _source(_eh, _cover));
    expect((await readLaterService.listEntries()).single.coverUrl, _anotherCover);
    await readLaterService.rememberGallery(opened, _source(_eh, '')..pageCount = 71);
    await appDb.close();
    appDb = AppDb();
    final saved = (await readLaterService.listEntries()).single;
    expect(saved.coverUrl, _anotherCover);
    expect(saved.gallery.pageCount, 71);
    expect(saved.title, 'Original');
    await readLaterService.rememberGallery(saved, _source(_eh, _cover));
    expect((await readLaterService.listEntries()).single.coverUrl, _cover);
    await readLaterService.remove(_eh);
    await readLaterService.add(galleryUrl: _eh, title: 'Re-added', gallery: _source(_eh, ''));
    await readLaterService.rememberGallery(saved, _source(_eh, _anotherCover));
    expect((await readLaterService.listEntries()).single.coverUrl, isNull);
  });

  test('an invalid image cannot inherit a mismatched or stale database snapshot', () async {
    await readLaterService.add(galleryUrl: _eh, title: 'Original');
    final book = await appDb.select(appDb.localConfig).getSingle();
    for (final (time, address) in [('old', _eh), (book.utime, _otherToken), (book.utime, _ex)]) {
      final data = jsonEncode({'galleryUrl': address, 'coverUrl': _cover, 'pageCount': 82});
      await appDb.into(appDb.localConfig).insertOnConflictUpdate(book.copyWith(configKey: 'readLaterCover', utime: time, value: data));
      await readLaterService.add(galleryUrl: _eh, title: 'Duplicate', gallery: _source(_eh, ''));
      final saved = (await readLaterService.listEntries()).single;
      expect(saved.coverUrl, isNull);
      expect(saved.gallery.pageCount, isNull);
      expect(saved.title, book.value);
    }
  });

  test('only the matching insertion can receive a late detail cover', () async {
    await readLaterService.add(galleryUrl: _eh, title: 'Original');
    final original = (await readLaterService.listEntries()).single;
    await readLaterService.rememberGallery(original, _source(_ex, _cover));
    await readLaterService.rememberGallery(original, _source(_otherToken, _cover));
    expect((await readLaterService.listEntries()).single.coverUrl, isNull);
    await readLaterService.rememberGallery(original, _source(_eh, _cover));
    expect((await readLaterService.listEntries()).single.coverUrl, _cover);
    await readLaterService.remove(_eh);
    await readLaterService.rememberGallery(original, _source(_eh, _cover));
    expect(await appDb.select(appDb.localConfig).get(), isEmpty);
    await readLaterService.add(galleryUrl: _eh, title: 'Original', gallery: _source(_eh, _anotherCover));
    await readLaterService.rememberGallery(original, _source(_eh, _cover));
    expect((await readLaterService.listEntries()).single.coverUrl, _anotherCover);
  });

  test('legacy covers use exact addresses, tolerate damaged neighbors and never migrate the list on read', () async {
    final other = GalleryUrl.parse(_eh).copyWith(gid: _gid + 1);
    for (final address in [_eh, _ex, _otherToken, other.url]) {
      await appDb.into(appDb.localConfig).insert(LocalConfigData(configKey: 'readLater', subConfigKey: address, value: 'Original', utime: '5'));
    }
    Future<void> history(int gid, String body) async {
      await appDb.into(appDb.galleryHistoryV2).insertOnConflictUpdate(GalleryHistoryV2Data(gid: gid, jsonBody: body, lastReadTime: '2026-01-01 09:00:00'));
    }

    Future<Map<String, String?>> covers() async => {for (final entry in await readLaterService.listEntries()) entry.galleryUrl.url: entry.coverUrl};
    await history(_gid, jsonEncode({'galleryUrl': _eh, 'coverUrl': _webp}));
    await history(other.gid, '{broken');
    expect(await covers(), {_eh: _webp, _ex: null, _otherToken: null, other.url: null});
    await history(_gid, jsonEncode({'galleryUrl': other.url, 'coverUrl': _anotherCover}));
    expect((await covers()).values, everyElement(isNull));
    await history(_gid, jsonEncode({'galleryUrl': _ex, 'coverUrl': _webp}));
    await appDb.into(appDb.archiveDownloaded).insert(ArchiveDownloadedCompanion.insert(
          gid: const Value(_gid),
          token: GalleryUrl.parse(_otherToken).token,
          galleryUrl: _otherToken,
          coverUrl: _anotherCover,
          title: 'Archive',
          category: 'Non-H',
          pageCount: 3,
          size: 100,
          publishTime: '2026-01-01 09:00:00',
          archiveStatusCode: 0,
          archivePageUrl: 'https://example.invalid/archive',
          isOriginal: false,
          insertTime: '2026-01-01 10:00:00',
          groupName: 'default',
        ));
    expect(await covers(), {_eh: null, _ex: null, _otherToken: _anotherCover, other.url: null});
    expect(await appDb.select(appDb.localConfig).get(), hasLength(4));
    await appDb.customStatement('DROP TABLE gallery_history_v2');
    await appDb.customStatement('DROP TABLE archive_downloaded_v2');
    expect((await covers()).values, everyElement(isNull));
  });

  test('long lists query archives only for addresses still missing after every history batch', () async {
    final reads = _LaterReads();
    final db = AppDb.forTesting(NativeDatabase.memory().interceptWith(reads));
    addTearDown(db.close);
    final service = ReadLaterService(db);
    final galleries = List.generate(401, (i) => GalleryUrl(isEH: true, gid: _gid + i, token: _token));
    LocalConfigData book(String key) => LocalConfigData(configKey: 'readLater', subConfigKey: key, value: 'Saved $key', utime: '10');
    await db.batch((batch) {
      batch.insert(db.localConfig, book('invalid').copyWith(utime: '11'));
      batch.insert(db.localConfig, book(_ex));
      for (final gallery in galleries) {
        batch.insert(db.localConfig, book(gallery.url));
        batch.insert(
          db.galleryHistoryV2,
          GalleryHistoryV2Data(
            gid: gallery.gid,
            jsonBody: jsonEncode({'galleryUrl': gallery.url, 'coverUrl': _webp, 'pageCount': gallery.gid - _gid + 1}),
            lastReadTime: gallerySelectionPublishTime,
          ),
        );
      }
    });

    final first = await service.listEntries();
    expect(first.map((e) => e.galleryUrl.url), [...galleries.map((g) => g.url), _ex]);
    expect(first.last.coverUrl, isNull);
    expect(first.take(galleries.length).map((e) => e.coverUrl), everyElement(_webp));
    expect(first[400].gallery.pageCount, 401);
    expect(reads.history.map((ids) => ids.length), [400, 1]);
    expect(reads.archives, isEmpty);

    reads.history.clear();
    await db.into(db.localConfig).insert(book(_otherToken).copyWith(utime: '9'));
    final second = await service.listEntries();
    expect(second.last.galleryUrl.url, _otherToken);
    expect(second.last.coverUrl, isNull);
    expect(second.first.coverUrl, _webp);
    expect(reads.history.expand((ids) => ids), galleries.map((g) => g.gid));
    expect(reads.archives.single, [_gid]);
  });

  test('a sparse snapshot keeps its own fields when history supplies metadata and an archive supplies the cover', () async {
    const book = LocalConfigData(configKey: 'readLater', subConfigKey: _eh, value: 'Saved', utime: '7');
    final snapshot = jsonEncode({
      'galleryUrl': _eh,
      'rating': 4.5,
      'pageCount': 82,
      'tags': ['other:map, ink:blue'],
      'tagNames': {'other:map, ink:blue': '地图'},
    });
    final history = jsonEncode({
      'galleryUrl': _eh,
      'coverUrl': '$_webp?private=1',
      'rating': 1,
      'pageCount': 2,
      'language': 'English',
      'category': 'Other',
      'uploader': 'Studio',
      'publishTime': '2026-01-02T12:34:56',
      'isExpunged': true,
      'tags': ['other:discarded'],
      'favoriteTagName': 'Personal',
    });
    await appDb.into(appDb.localConfig).insert(book);
    await appDb.into(appDb.localConfig).insert(book.copyWith(configKey: 'readLaterCover', value: snapshot));
    await appDb.into(appDb.galleryHistoryV2).insert(GalleryHistoryV2Data(gid: _gid, jsonBody: history, lastReadTime: gallerySelectionPublishTime));
    await appDb.into(appDb.archiveDownloaded).insert(ArchiveDownloadedCompanion.insert(
          gid: const Value(_gid),
          token: GalleryUrl.parse(_otherToken).token,
          galleryUrl: _eh,
          coverUrl: _cover,
          title: 'Archive',
          category: 'Non-H',
          pageCount: 3,
          size: 100,
          publishTime: gallerySelectionPublishTime,
          archiveStatusCode: 0,
          archivePageUrl: 'https://example.invalid/archive',
          isOriginal: false,
          insertTime: '2026-01-01 10:00:00',
          groupName: 'default',
        ));
    final before = (await readLaterService.listEntries()).single;
    expect(before.coverUrl, isNull);
    expect(before.gallery.uploader, 'Studio');
    await appDb.update(appDb.archiveDownloaded).write(const ArchiveDownloadedCompanion(token: Value(_token)));
    final card = (await readLaterService.listEntries()).single.gallery;
    expect(card.title, 'Saved');
    expect(card.cover.url, _cover);
    expect(card.pageCount, 82);
    expect(card.rating, 4.5);
    expect(card.tags['other']!.single.tagData.tagName, '地图');
    expect(card.language, 'english');
    expect(card.category, 'Other');
    expect(card.uploader, 'Studio');
    expect(card.publishTime, '2026-01-02 12:34');
    expect(card.isExpunged, isTrue);
    expect(card.hasRated || card.isFavorite, isFalse);
    expect(before.coverUrl, isNull);
  });

  test('untrusted or stale covers never become image requests or hide their book', () async {
    for (final value in [
      'file:///private/cover.jpg',
      'https://127.0.0.1/cover.jpg',
      'https://example.invalid/cover.jpg',
      'invalid',
      _cover.replaceFirst('ehgt.org', 'ehgt.org.invalid'),
      _cover.replaceFirst('ehgt.org', 'user:pass@ehgt.org'),
      _cover.replaceFirst('ehgt.org', 'ehgt.org:8888'),
      _cover.replaceFirst('https:', 'http:'),
      _cover.replaceFirst('ehgt.org/', 's.exhentai.org/t/'),
      '$_cover?private=1',
      '$_cover#private',
      _webp.replaceFirst('https:', 'http:'),
      _webp.replaceFirst('ehgt.org', 's.exhentai.org'),
      _webp.replaceFirst('ehgt.org', 'ehgt.org.invalid'),
      _webp.replaceFirst('ehgt.org', 'user:pass@ehgt.org'),
      _webp.replaceFirst('ehgt.org', 'ehgt.org:443'),
      _webp.replaceFirst('/w/', '/other/'),
      _webp.replaceFirst('/w/', '/t/w/'),
      _webp.replaceFirst('/w/', '/%77/'),
      _webp.replaceFirst('/w/', '/w/../w/'),
      _webp.replaceFirst('/012/', '%2F012/'),
      _webp.replaceFirst('/012/', '/12/'),
      _webp.replaceFirst('03456', '003456'),
      _webp.replaceFirst('g7', 'G7'),
      _webp.replaceFirst('g7', 'g'),
      _webp.replaceFirst('.webp', '.jpg'),
      '$_webp?private=1',
      '$_webp#private',
    ]) {
      await readLaterService.add(galleryUrl: _eh, title: 'Keep', gallery: _source(_eh, value));
      expect((await readLaterService.listEntries()).single.coverUrl, isNull);
      expect((await appDb.select(appDb.localConfig).get()).map((item) => item.value).join(), isNot(contains(value)));
    }
    final row = await (appDb.select(appDb.localConfig)..where((row) => row.configKey.equals('readLater'))).getSingle();
    expect(row.value, 'Keep');
    for (final (time, value) in [
      (row.utime, 'bad json'),
      (row.utime, jsonEncode({'galleryUrl': _eh, 'coverUrl': 'file:///tmp/cover.jpg'})),
      ('old', jsonEncode({'galleryUrl': _eh, 'coverUrl': _cover})),
    ]) {
      await appDb.into(appDb.localConfig).insertOnConflictUpdate(row.copyWith(configKey: 'readLaterCover', value: value, utime: time));
      expect((await readLaterService.listEntries()).single.coverUrl, isNull);
    }
    await readLaterService.add(galleryUrl: _eh, title: 'Keep', gallery: _source(_eh, _cover));
    expect((await readLaterService.listEntries()).single.coverUrl, _cover);
  });

  test('cover write and delete failures roll back the associated title', () async {
    await appDb.customStatement(
        "CREATE TRIGGER reject_image BEFORE INSERT ON local_config WHEN NEW.config_key = 'readLaterCover' BEGIN SELECT RAISE(ABORT, 'image'); END");
    await expectLater(readLaterService.add(galleryUrl: _eh, title: 'Rejected', gallery: _source(_eh, _cover)), throwsA(isA<Exception>()));
    expect(await appDb.select(appDb.localConfig).get(), isEmpty);
    await appDb.customStatement('DROP TRIGGER reject_image');
    await readLaterService.add(galleryUrl: _eh, title: 'Keep', gallery: _source(_eh, _cover));
    await appDb.customStatement(
        "CREATE TRIGGER reject_delete BEFORE DELETE ON local_config WHEN OLD.config_key = 'readLaterCover' BEGIN SELECT RAISE(ABORT, 'image'); END");
    await expectLater(readLaterService.remove(_eh), throwsA(isA<Exception>()));
    expect((await readLaterService.listEntries()).single.coverUrl, _cover);
    await appDb.customStatement('DROP TRIGGER reject_delete');
    expect(await readLaterService.remove(_eh), isTrue);
    expect(await appDb.select(appDb.localConfig).get(), isEmpty);
  });

  test('database failures propagate to both writes and reads', () async {
    await readLaterService.add(galleryUrl: _eh, title: 'Kept');
    await appDb.customStatement('PRAGMA query_only = ON');
    final readOnly = isA<Exception>().having((e) => e.toString(), 'message', contains('readonly database'));
    await expectLater(readLaterService.add(galleryUrl: _ex, title: 'Rejected write'), throwsA(readOnly));
    await expectLater(readLaterService.remove(_eh), throwsA(readOnly));
    expect((await readLaterService.listEntries()).single.title, 'Kept');

    await appDb.customStatement('PRAGMA query_only = OFF');
    await appDb.customStatement('DROP TABLE local_config');
    final missingTable = isA<Exception>().having((e) => e.toString(), 'message', contains('no such table: local_config'));
    await expectLater(readLaterService.listEntries(), throwsA(missingTable));
  });
}

class _LaterReads extends QueryInterceptor {
  final history = <List<Object?>>[];
  final archives = <List<Object?>>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains('gallery_history_v2')) {
      history.add(args);
    } else if (statement.contains('archive_downloaded_v2')) {
      archives.add(args);
    }
    return executor.runSelect(statement, args);
  }
}

class _SilentLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
