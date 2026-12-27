import 'dart:async';
import 'dart:io';

import 'package:extended_image/extended_image.dart' show cacheImageFolderName;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/schedule_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:path/path.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory cache;
  late ScheduleService schedule;
  late _CleanupLog messages;
  final old = DateTime(2020);

  setUp(() async {
    final previousPaths = PathProviderPlatform.instance;
    final previousSettings = networkSetting;
    final previousLog = log;
    root = await Directory.systemTemp.createTemp('jhentai-scheduled-cache-');
    cache = Directory(join(root.path, cacheImageFolderName));
    PathProviderPlatform.instance = _Paths(root.path);
    networkSetting = NetworkSetting()..cacheImageExpireDuration.value = const Duration(days: 3);
    log = messages = _CleanupLog();
    schedule = ScheduleService();
    addTearDown(() async {
      PathProviderPlatform.instance = previousPaths;
      networkSetting = previousSettings;
      log = previousLog;
      await root.delete(recursive: true);
    });
  });

  Future<File> expired(Directory directory, String name) async {
    final file = await File(join(directory.path, name)).writeAsString('original $name');
    await file.setLastAccessed(old);
    return file;
  }

  Future<int> scan(Stream<FileSystemEntity> entries) => IOOverrides.runWithIOOverrides(
        schedule.clearOutdatedImageCache,
        _CacheListing(cache.path, entries),
      );

  test('only expired direct files are removed and can be restored from an isolated backup', () async {
    await cache.create();
    final backup = await File(join(root.path, 'backup')).writeAsBytes([0, 1, 2, 255]);
    final victim = await backup.copy(join(cache.path, 'expired'));
    await victim.setLastAccessed(old);
    final fresh = await expired(cache, 'recent');
    await fresh.setLastModified(old);
    await fresh.setLastAccessed(DateTime.now());
    final nested = await Directory(join(cache.path, 'nested')).create();
    final nestedFile = await expired(nested, 'nested-file');
    final outside = await expired(root, 'outside');
    final links = [
      await Link(join(cache.path, 'file-link')).create(outside.path),
      await Link(join(cache.path, 'directory-link')).create(root.path),
      await Link(join(cache.path, 'broken')).create(join(root.path, 'missing')),
    ];

    expect(await schedule.clearOutdatedImageCache(), 1);
    expect(await victim.exists(), isFalse);
    expect(await fresh.readAsString(), 'original recent');
    expect(await nestedFile.readAsString(), 'original nested-file');
    expect(await outside.readAsString(), 'original outside');
    for (final link in links) {
      expect(await FileSystemEntity.type(link.path, followLinks: false), FileSystemEntityType.link);
    }
    expect(messages.warnings, isEmpty);
    expect(await schedule.clearOutdatedImageCache(), 0);
    final restored = await backup.copy(victim.path);
    expect(await restored.readAsBytes(), [0, 1, 2, 255]);
  });

  test('unavailable paths and a symlink at either directory cannot redirect cleanup', () async {
    final outside = await Directory(join(root.path, 'outside')).create();
    final sentinel = await expired(outside, 'keep');
    expect(await schedule.clearOutdatedImageCache(), 0);
    expect(await cache.exists(), isFalse);
    await Link(cache.path).create(outside.path);
    expect(await schedule.clearOutdatedImageCache(), 0);
    expect(await sentinel.readAsString(), 'original keep');

    final otherCache = await Directory(join(outside.path, cacheImageFolderName)).create();
    final second = await expired(otherCache, 'second');
    final alias = await Link(join(root.path, 'alias')).create(outside.path);
    PathProviderPlatform.instance = _Paths(alias.path);
    expect(await schedule.clearOutdatedImageCache(), 0);
    expect(await second.readAsString(), 'original second');
    PathProviderPlatform.instance = _Paths(null);
    expect(await schedule.clearOutdatedImageCache(), 0);
  });

  test('a cache directory replaced by a link after enumeration cannot redirect a pending delete', () async {
    await cache.create();
    final victim = await expired(cache, 'entry');
    final outside = await Directory(join(root.path, 'other')).create();
    final sentinel = await expired(outside, 'entry');
    Stream<FileSystemEntity> renamed() async* {
      await cache.rename(join(root.path, 'moved'));
      await Link(cache.path).create(outside.path);
      yield victim;
    }

    expect(await scan(renamed()), 0);
    expect(await sentinel.readAsString(), 'original entry');
    expect(await File(join(root.path, 'moved', 'entry')).readAsString(), 'original entry');
  });

  test('an access, replacement or disappearance after stat protects the new file and other entries still run', () async {
    await cache.create();
    final touched = await expired(cache, 'touched');
    final replaced = await expired(cache, 'replaced');
    final missing = await expired(cache, 'missing');
    final target = await expired(root, 'target');
    final linked = await expired(cache, 'linked');
    final expiredFile = await expired(cache, 'expired');

    final count = await scan(Stream.fromIterable([
      _CacheFile(touched, afterStat: () async {
        await touched.setLastAccessed(DateTime.now());
      }),
      _CacheFile(replaced, afterStat: () async {
        final replacement = await expired(root, 'different-size');
        await replacement.rename(replaced.path);
      }),
      _CacheFile(missing, afterStat: () async {
        await missing.delete();
      }),
      _CacheFile(linked, afterStat: () async {
        await linked.delete();
        await Link(linked.path).create(target.path);
      }),
      target,
      expiredFile,
    ]));
    expect(count, 1);
    expect(await touched.readAsString(), 'original touched');
    expect(await replaced.readAsString(), 'original different-size');
    expect(await missing.exists(), isFalse);
    expect(await Link(linked.path).target(), target.path);
    expect(await target.readAsString(), 'original target');
    expect(await expiredFile.exists(), isFalse);
  });

  test('cleanup waits for deletion, contains stat, listing and delete errors and counts only successes', () async {
    await cache.create();
    final delayed = await expired(cache, 'slow');
    final denied = await expired(cache, 'denied');
    final unreadable = await expired(cache, 'unreadable');
    final last = await expired(cache, 'last');
    final entered = Completer<void>();
    final release = Completer<void>();
    final entries = StreamController<FileSystemEntity>();
    entries.add(_CacheFile(delayed, beforeDelete: () async {
      entered.complete();
      await release.future;
    }));
    entries.add(_CacheFile(denied, beforeDelete: () async => throw const FileSystemException('delete failed')));
    entries.addError(const FileSystemException('listing interrupted'));
    entries.add(_CacheFile(unreadable, afterStat: () async => throw const FileSystemException('stat failed')));
    entries.add(last);
    unawaited(entries.close());

    var finished = false;
    final pending = scan(entries.stream).whenComplete(() => finished = true);
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      expect(messages.infoMessages, isEmpty);
    } finally {
      release.complete();
    }
    expect(await pending, 2);
    expect(await delayed.exists(), isFalse);
    expect(await last.exists(), isFalse);
    expect(await denied.exists(), isTrue);
    expect(await unreadable.exists(), isTrue);
    expect(messages.infoMessages.single, endsWith('count: 2'));
    expect(messages.warnings, hasLength(1));
  });
}

class _Paths extends PathProviderPlatform {
  _Paths(this.directory);

  final String? directory;

  @override
  Future<String?> getTemporaryPath() async => directory;
}

class _CleanupLog extends LogService {
  final infoMessages = <String>[];
  final warnings = <String>[];

  @override
  void info(Object msg, [bool withStack = false]) => infoMessages.add(msg.toString());

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) => warnings.add(msg.toString());
}

final class _CacheListing extends IOOverrides {
  _CacheListing(this.path, this.entries);

  final String path;
  final Stream<FileSystemEntity> entries;
  final _filesystem = Zone.current;

  @override
  Directory createDirectory(String path) => path == this.path ? _Directory(path, entries) : super.createDirectory(path);

  // Only the listing is scripted. Use the real no-follow path checks.
  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) =>
      _filesystem.run(() => FileSystemEntity.type(path, followLinks: followLinks));
}

class _Directory implements Directory {
  _Directory(this.path, this.entries);

  @override
  final String path;
  final Stream<FileSystemEntity> entries;

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) {
    expect(recursive, isFalse);
    expect(followLinks, isFalse);
    return entries;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CacheFile implements File {
  _CacheFile(this.file, {this.afterStat, this.beforeDelete});

  final File file;
  Future<void> Function()? afterStat;
  final Future<void> Function()? beforeDelete;

  @override
  String get path => file.path;

  @override
  Future<FileStat> stat() async {
    final result = await file.stat();
    final step = afterStat;
    afterStat = null;
    await step?.call();
    return result;
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    expect(recursive, isFalse);
    await beforeDelete?.call();
    return file.delete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
