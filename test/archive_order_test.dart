import 'dart:io';
import 'dart:ui' show Locale;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/download_setting.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ArchiveDownloadService service;
  late bool started;

  setUp(() async {
    final previousDb = appDb;
    final previousLog = log;
    final previousDownloads = downloadSetting;
    final previousLocale = Get.locale;
    final translations = Map.of(Get.translations);
    final warnings = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    final root = await Directory.systemTemp.createTemp('jhentai-archive-order-');
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    log = _QuietLog();
    appDb = AppDb.forTesting(NativeDatabase.memory());
    downloadSetting = DownloadSetting()..downloadPath = root.path.obs;
    Get.addTranslations({
      'en_US': {'default': 'Default'},
      'zh_CN': {'default': '默认'},
    });
    Get.locale = const Locale('en', 'US');
    service = ArchiveDownloadService();
    started = false;
    addTearDown(() async {
      if (started) {
        await Get.delete<ArchiveDownloadService>(force: true);
      }
      Get.reset();
      Get.locale = previousLocale;
      Get.addTranslations(translations);
      await appDb.close();
      appDb = previousDb;
      log = previousLog;
      downloadSetting = previousDownloads;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warnings;
      await root.delete(recursive: true);
    });
  });

  Future<List<ArchiveDownloadedData>> load(List<_Book> rows) async {
    final groups = rows.map((row) => row.groupName).toSet();
    await appDb.batch((batch) {
      batch.insertAll(appDb.archiveGroup, [for (final (i, name) in groups.indexed) ArchiveGroupData(groupName: name, sortOrder: i)]);
      batch.insertAll(appDb.archiveDownloaded, rows);
    });
    final input = await ArchiveDao.selectArchives();
    await service.doInitBean();
    started = true;
    return input;
  }

  void expectOriginalOrder(List<ArchiveDownloadedData> input) {
    input.sort((a, b) {
      final left = service.archiveDownloadInfos[a.gid]!;
      final right = service.archiveDownloadInfos[b.gid]!;
      if (!(left.group == 'default'.tr && right.group == 'default'.tr)) {
        if (left.group == 'default'.tr) {
          return 1;
        }
        if (right.group == 'default'.tr) {
          return -1;
        }
      }
      final groups = left.group.compareTo(right.group);
      if (groups != 0) {
        return groups;
      }
      final order = left.sortOrder - right.sortOrder;
      if (order != 0) {
        return order;
      }
      final first = DateFormat('yyyy-MM-dd HH:mm:ss').parse(a.insertTime);
      final second = DateFormat('yyyy-MM-dd HH:mm:ss').parse(b.insertTime);
      return second.difference(first).inMilliseconds;
    });
    expect(service.archives.map((row) => row.gid), input.map((row) => row.gid));
  }

  test('default-order timestamps and same-second ties match the original SQLite queue sort', () async {
    final input = await load([
      for (var i = 0; i < 64; i++) _Book(i + 1, DateTime(2026, 12, 23, 15, i % 3, (i * 17) % 7, i * 13, i).toString()),
    ]);
    expectOriginalOrder(input);
  });

  test('mixed legacy widths, overflow fields and trailing text keep the original local second', () async {
    final input = await load([
      _Book(1, '2024-2-9 1:2:3'),
      _Book(2, '2024-02-09 01:02:03.999999'),
      _Book(3, '2024-02-09 01:02:030'),
      _Book(4, '2024-02-09 01:02:04+08:00'),
      _Book(5, '2024-02-09 01:02:02Z'),
      _Book(6, '2024-02-29 23:59:60'),
      _Book(7, '2024-03-01 00:00:00'),
      _Book(8, '2024-02-10 00:00:00'),
      _Book(9, '2024-02-09 01:02:03.000'),
      _Book(10, '10000-01-01 00:00:00'),
    ]);
    expectOriginalOrder(input);
  });

  test('a move and a drag use live groups and order after a language change', () async {
    final input = await load([
      _Book(1, '2026-02-01 00:00:00', group: 'Default'),
      _Book(2, '2026-02-02 00:00:00', group: '默认'),
      _Book(3, '2026-02-03 00:00:00', group: 'Z'),
      _Book(4, '2026-02-04 00:00:00', group: '龍'),
      _Book(5, '2026-02-05 00:00:00', group: 'default'),
    ]);
    expectOriginalOrder(input);
    expect(service.archives.last.gid, 1);
    Get.locale = const Locale('zh', 'CN');
    final beforeMove = service.archives.toList();
    expect(await service.updateArchiveGroup(5, 'Z'), isTrue);
    expectOriginalOrder(beforeMove);
    expect(service.archives.last.gid, 2);
    final moved = service.groupArchives()['Z']!;
    expect(moved.map((row) => row.gid), [5, 3]);
    final beforeDrag = service.archives.toList();
    expect(await service.updateArchiveOrder(moved, 0, 1), isTrue);
    expectOriginalOrder(beforeDrag);
    expect(service.groupArchives()['Z']!.map((row) => row.gid), [3, 5]);
  });

  test('unreadable dates follow valid dates within the same group and order only', () async {
    await load([
      _Book(1, 'broken'),
      _Book(2, '1900-01-01 00:00:00'),
      _Book(3, ''),
      _Book(4, '275761-01-01 00:00:00'),
      _Book(5, '922337203685477580712345-01-01 00:00:00'),
      _Book(6, '2026-01-01 00:00:00'),
      _Book(7, '2030-01-01 00:00:00', order: 1),
      _Book(8, '2040-01-01 00:00:00', group: 'Z'),
    ]);
    expect(await service.completed, isTrue);
    final ids = service.archives.map((row) => row.gid).toList();
    expect(ids.take(2), [6, 2]);
    expect(ids.sublist(2, 6), unorderedEquals([1, 3, 4, 5]));
    expect(ids.skip(6), [7, 8]);
  });

  test('the full SQLite order range compares without wrapping', () async {
    const max = 0x7fffffffffffffff;
    await load([
      _Book(1, '2026-01-01 00:00:00', order: max),
      _Book(2, '2026-01-01 00:00:00', order: -max - 1),
    ]);
    expect(service.archives.map((row) => row.gid), [2, 1]);
  });

  test('a tied group reads each time once and skips distinct ranks', () async {
    final books = [
      for (var i = 1; i <= 24; i++) _Book(i, DateTime(2026, 1, 1, 12, 0, (i * 13) % 19, i).toString()),
      _Book(25, '2026-1-1 12:0:4', group: 'Z'),
      _Book(26, '2026-1-1 12:0:4', order: 3),
    ];
    await load(books);
    // Count reads during a real re-sort, excluding row creation and SQLite.
    service.archives.setAll(0, books.reversed);
    for (final book in books) {
      book.reads = 0;
    }
    expect(await service.updateArchiveGroup(25, 'A'), isTrue);
    expect(books.last.reads, 0);
    expect(books.take(25).map((row) => row.reads), everyElement(1));
    expectOriginalOrder(books.reversed.toList());
  });
}

class _Book extends ArchiveDownloadedData {
  _Book(int id, String time, {String group = 'A', int order = 0})
      : super(
          gid: id,
          token: 'token-$id',
          title: 'Book $id',
          category: 'Manga',
          pageCount: 1,
          galleryUrl: 'https://example.invalid/gallery/$id',
          coverUrl: 'https://example.invalid/cover/$id',
          size: 1,
          publishTime: '2026-01-01 00:00:00',
          archiveStatusCode: ArchiveStatus.completed.code,
          archivePageUrl: 'https://example.invalid/archive/$id',
          isOriginal: false,
          insertTime: time,
          sortOrder: order,
          groupName: group,
          tags: '',
          parseSource: 0,
          sanitizedTitle: 'book-$id',
        );

  int reads = 0;

  @override
  String get insertTime {
    reads++;
    return super.insertTime;
  }
}

class _QuietLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}
}
