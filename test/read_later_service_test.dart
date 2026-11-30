import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/read_later_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';

const _gid = 900000001;
const _token = 'sample0001';
const _eh = 'https://e-hentai.org/g/$_gid/$_token/';
const _ex = 'https://exhentai.org/g/$_gid/$_token/';
const _otherToken = 'https://e-hentai.org/g/$_gid/sample0002/';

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

class _SilentLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
