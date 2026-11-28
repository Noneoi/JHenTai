import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/page_bookmark_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';

void main() {
  const int gid = 73;
  const int pageCount = 12;
  const bookmarks = pageBookmarkService;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('jhentai-page-bookmarks-');
    final previousPathService = pathService;
    final previousDb = appDb;
    final previousLog = log;
    final previousDbWarningSetting = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    // The fixture opens its own connections while the lazy app singleton still exists.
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

  test('online, regular downloads and unpacked archives use the same stable gallery ID', () async {
    final online = PageBookmarkService.galleryIdFor(_reader(ReadMode.online, gid));
    final download = PageBookmarkService.galleryIdFor(_reader(ReadMode.downloaded, gid));
    final archive = PageBookmarkService.galleryIdFor(_reader(ReadMode.archive, gid));

    expect([online, download, archive], [gid, gid, gid]);
    expect(PageBookmarkService.galleryIdFor(_reader(ReadMode.local, null)), isNull);
    expect(PageBookmarkService.galleryIdFor(_reader(ReadMode.local, gid)), isNull);
    expect(PageBookmarkService.galleryIdFor(_reader(ReadMode.online, null)), isNull);
    expect(PageBookmarkService.galleryIdFor(_reader(ReadMode.archive, 0)), isNull);
    expect(PageBookmarkService.galleryIdFor(_reader(ReadMode.downloaded, -gid)), isNull);

    await bookmarks.addPage(online!, 10, pageCount: pageCount);
    await bookmarks.addPage(download!, 2, pageCount: pageCount);
    expect(await bookmarks.getPages(archive!, pageCount: pageCount), [2, 10]);
    await bookmarks.removePage(archive, 2, pageCount: pageCount);
    expect(await bookmarks.getPages(online, pageCount: pageCount), [10]);
  });

  test('bookmarks survive a database reopen and stay separate from read progress and its reset', () async {
    final progress = ReadProgressService();
    await progress.updateReadProgress(gid.toString(), 6);
    expect(await bookmarks.getPages(gid, pageCount: pageCount), isEmpty);
    await bookmarks.addPage(gid, 11, pageCount: pageCount);
    await bookmarks.addPage(gid, 0, pageCount: pageCount);
    await bookmarks.addPage(gid, 3, pageCount: pageCount);
    await bookmarks.removePage(gid, 3, pageCount: pageCount);

    await appDb.close();
    appDb = AppDb();

    final reopenedProgress = ReadProgressService();
    expect(await reopenedProgress.getReadProgress(gid), 6);
    expect(await bookmarks.getPages(gid, pageCount: pageCount), [0, 11]);
    await reopenedProgress.deleteReadProgress(gid.toString());
    expect(await reopenedProgress.getReadProgress(gid), 0);
    expect(await bookmarks.getPages(gid, pageCount: pageCount), [0, 11]);
  });

  test('reader subscriptions observe changes only to their own visible bookmarks', () async {
    const int otherGid = 734;
    final first = StreamIterator(bookmarks.watchPages(gid, pageCount: pageCount));
    final second = StreamIterator(bookmarks.watchPages(gid, pageCount: pageCount));
    final other = StreamIterator(bookmarks.watchPages(otherGid, pageCount: pageCount));
    addTearDown(first.cancel);
    addTearDown(second.cancel);
    addTearDown(other.cancel);

    expect(await Future.wait([_next(first), _next(second), _next(other)]), [[], [], []]);
    await bookmarks.addPage(gid, 10, pageCount: pageCount);
    expect(await Future.wait([_next(first), _next(second)]), [
      [10],
      [10],
    ]);
    await bookmarks.addPage(gid, 10, pageCount: pageCount);
    await bookmarks.removePage(gid, 0, pageCount: pageCount);
    await ReadProgressService().updateReadProgress(gid.toString(), 5);
    await bookmarks.addPage(otherGid, 2, pageCount: pageCount);
    expect(await _next(other), [2]);

    await bookmarks.addPage(gid, 2, pageCount: pageCount);
    expect(await Future.wait([_next(first), _next(second)]), [
      [2, 10],
      [2, 10],
    ]);
    await bookmarks.removePage(gid, 10, pageCount: pageCount);
    expect(await Future.wait([_next(first), _next(second)]), [
      [2],
      [2],
    ]);
    expect(await bookmarks.getPages(otherGid, pageCount: pageCount), [2]);
  });

  test('concurrent edits from two database connections preserve all unrelated rows', () async {
    const int otherGid = 734;
    await bookmarks.addPage(gid, 0, pageCount: pageCount);
    await bookmarks.addPage(otherGid, 0, pageCount: pageCount);
    final secondDb = AppDb();
    addTearDown(secondDb.close);
    final second = PageBookmarkService(secondDb);
    expect(await second.getPages(gid, pageCount: pageCount), [0]);

    await Future.wait([
      bookmarks.addPage(gid, 10, pageCount: pageCount),
      second.addPage(gid, 2, pageCount: pageCount),
      bookmarks.removePage(gid, 0, pageCount: pageCount),
      second.addPage(gid, 10, pageCount: pageCount),
    ]);

    expect(await bookmarks.getPages(gid, pageCount: pageCount), [2, 10]);
    expect(await second.getPages(gid, pageCount: pageCount), [2, 10]);
    expect(await second.getPages(otherGid, pageCount: pageCount), [0]);
  });

  test('invalid arguments and a reader with fewer available pages cannot damage stored bookmarks', () async {
    await bookmarks.addPage(gid, 0, pageCount: pageCount);
    await bookmarks.addPage(gid, 10, pageCount: pageCount);
    expect(await bookmarks.getPages(gid, pageCount: 0), isEmpty);
    expect(await bookmarks.watchPages(gid, pageCount: 2).first, [0]);
    expect(await bookmarks.getPages(gid, pageCount: 2), [0]);

    await expectLater(bookmarks.addPage(0, 0, pageCount: pageCount), throwsArgumentError);
    await expectLater(bookmarks.getPages(-gid, pageCount: pageCount), throwsArgumentError);
    expect(() => bookmarks.watchPages(gid, pageCount: -1), throwsRangeError);
    await expectLater(bookmarks.addPage(gid, -1, pageCount: pageCount), throwsRangeError);
    await expectLater(bookmarks.addPage(gid, 0, pageCount: 0), throwsRangeError);
    await expectLater(bookmarks.addPage(gid, pageCount, pageCount: pageCount), throwsRangeError);
    await expectLater(bookmarks.removePage(gid, 10, pageCount: 2), throwsRangeError);
    expect(await bookmarks.getPages(gid, pageCount: pageCount), [0, 10]);
  });

  test('database errors propagate to reads and writes without presenting false success', () async {
    await bookmarks.addPage(gid, 0, pageCount: pageCount);
    await appDb.customStatement('PRAGMA query_only = ON');
    final readOnly = isA<Exception>().having((e) => e.toString(), 'message', contains('readonly database'));
    await expectLater(bookmarks.addPage(gid, 2, pageCount: pageCount), throwsA(readOnly));
    await expectLater(bookmarks.removePage(gid, 0, pageCount: pageCount), throwsA(readOnly));
    expect(await bookmarks.getPages(gid, pageCount: pageCount), [0]);

    await appDb.customStatement('PRAGMA query_only = OFF');
    await appDb.customStatement('DROP TABLE local_config');
    final missingTable = isA<Exception>().having((e) => e.toString(), 'message', contains('no such table: local_config'));
    await expectLater(bookmarks.getPages(gid, pageCount: pageCount), throwsA(missingTable));
    await expectLater(bookmarks.watchPages(gid, pageCount: pageCount), emitsError(missingTable));
  });
}

Future<List<int>> _next(StreamIterator<List<int>> reader) async {
  expect(await reader.moveNext(), isTrue);
  return reader.current;
}

ReadPageInfo _reader(ReadMode mode, int? gid) => ReadPageInfo(
      mode: mode,
      gid: gid,
      galleryTitle: 'Synthetic gallery',
      initialIndex: 0,
      pageCount: 12,
      readProgressRecordStorageKey: 'fixture-${mode.name}',
      useSuperResolution: false,
    );

class _SilentLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
