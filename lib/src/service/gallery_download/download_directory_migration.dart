import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart' show BooleanExpressionOperators, Value;
import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../database/dao/archive_dao.dart';
import '../../database/dao/gallery_dao.dart';
import '../../database/dao/gallery_image_dao.dart';
import '../../database/database.dart';
import '../../setting/download_setting.dart';
import '../../utils/darwin_file.dart';
import '../../utils/file_publication.dart';
import '../../utils/file_util.dart';
import '../archive_download_service.dart';
import '../log.dart';
import '../path_service.dart';
import 'download_path_resolver.dart';
import 'gallery_download_service.dart';

/// Copy first. A failed attempt may leave complete copies, never remove sources
/// or assume that an existing destination belongs to this installation.
class DownloadDirectoryMigration {
  final _settings = downloadSetting;
  final _galleries = galleryDownloadService;
  final _archives = archiveDownloadService;
  final _database = appDb;
  final _oldPath = downloadSetting.downloadPath.value;
  final _revision = galleryDownloadService.downloadPathRevision;
  static bool _changing = false;

  /// Older versions used hidden files. Treat a modern metadata file as
  /// authoritative, even when a previous upgrade left the old one in place.
  static Future<void> upgradeLegacyMetadata() async {
    final request = downloadSetting.downloadPath.value;
    final revision = galleryDownloadService.downloadPathRevision;
    final root = _directory(request);
    final copy = _DirectoryCopy(root, root);
    void check() {
      if (_changing || revision != galleryDownloadService.downloadPathRevision || request != downloadSetting.downloadPath.value) {
        throw StateError('Download directory changed during metadata upgrade');
      }
      copy.checkRoots();
    }

    await for (final entry in Directory(root).list(followLinks: false)) {
      if (entry is! Directory || p.basename(entry.path).startsWith('.jhentai-')) {
        continue;
      }
      for (final (old, current) in const [
        ('.metadata', GalleryDownloadService.metadataFileName),
        ('.archive.metadata', ArchiveDownloadService.metadataFileName),
      ]) {
        final input = p.join(entry.path, old);
        if (_DirectoryCopy._type(input) == FileSystemEntityType.notFound) {
          continue;
        }
        final output = p.join(entry.path, current);
        check();
        if (_DirectoryCopy._type(output) == FileSystemEntityType.notFound) {
          await copy._file(input, output, beforePublish: check);
        } else {
          _identity(output, singleLink: true);
        }
      }
    }
    await copy.verify();
    check();
  }

  /// The new root is durable on return. A false result means that refreshing
  /// the in-memory gallery pages after commit failed.
  Future<bool> change(String selected, {bool reset = false}) async {
    if (_changing || !identical(_settings, downloadSetting) || _revision != _galleries.downloadPathRevision || _settings.downloadPath.value != _oldPath) {
      throw StateError('Download directory change superseded');
    }
    _changing = true;
    try {
      final source = _directory(_oldPath);
      final destination = _directory(selected, resetFrom: reset && selected == _settings.defaultDownloadPath ? source : null);
      _outside(source, destination);
      _outside(destination, source);
      final copy = _DirectoryCopy(source, destination);
      var refreshed = true;
      await _galleries.runWithGalleryDownloadPathChange(() async {
        await _move(copy, selected);
        try {
          await _galleries.updateImagePathAfterDownloadPathChanged();
        } catch (error, stack) {
          log.error('Could not refresh relocated gallery pages', error, stack);
          refreshed = false;
        }
      });
      return refreshed;
    } finally {
      _changing = false;
    }
  }

  Future<void> _move(_DirectoryCopy copy, String selected) async {
    final revision = _galleries.downloadPathRevision;
    void checkRoot() {
      if (!identical(downloadSetting, _settings) ||
          !identical(galleryDownloadService, _galleries) ||
          !identical(archiveDownloadService, _archives) ||
          !identical(appDb, _database) ||
          _settings.downloadPath.value != _oldPath ||
          _galleries.downloadPathRevision != revision) {
        throw StateError('Download root changed while copying');
      }
      copy.checkRoots();
    }

    checkRoot();
    await Future.wait([_galleries.pauseAllDownloadGallery(), _archives.pauseAllDownloadArchive()]);
    checkRoot();
    final archiveChange = await _archives.prepareArchivePathChange(selected);
    checkRoot();
    final galleries = Map.of(_galleries.galleryDownloadInfos);
    final archives = {for (final row in _archives.archives) row.gid: _archiveKey(row)};
    final archiveTasks = Map.of(_archives.archiveDownloadInfos);
    void validate() {
      checkRoot();
      if (!mapEquals(galleries, _galleries.galleryDownloadInfos) ||
          !mapEquals(archives, {for (final row in _archives.archives) row.gid: _archiveKey(row)}) ||
          !mapEquals(archiveTasks, _archives.archiveDownloadInfos) ||
          galleries.values.any((g) => g.downloadProgress.downloadStatus == DownloadStatus.downloading) ||
          archives.keys.any(_archives.isDeletingArchive) ||
          archiveTasks.values.any((task) => task.archiveStatus.code > ArchiveStatus.paused.code && task.archiveStatus != ArchiveStatus.completed)) {
        throw StateError('Download tasks changed while copying');
      }
    }

    validate();
    if (galleries.values.any((row) => row.sanitizedTitle == null) || _archives.archives.any((row) => row.sanitizedTitle == null)) {
      throw StateError('Missing download directory name');
    }
    final folders = <String, _Album>{
      for (final gallery in galleries.values)
        '${gallery.gid} - ${gallery.sanitizedTitle}': (
          token: gallery.token,
          archive: null,
          completed: gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded,
        ),
      for (final row in _archives.archives)
        ArchiveDownloadFiles.directoryName(row): (
          token: row.token,
          archive: row,
          completed: archiveTasks[row.gid]?.archiveStatus == ArchiveStatus.completed,
        ),
    };
    final zips = [for (final row in _archives.archives) ArchiveDownloadFiles.zipName(row)];
    // The downloader opens .jdcopy destructively before renaming it to
    // the ZIP. Never inherit an unfinished copy or a foreign target.
    void checkFinalCopies() {
      for (final zip in zips) {
        _DirectoryCopy._checkName(zip);
        for (final root in [copy.source, copy.destination]) {
          final name = p.join(root, '$zip.jdcopy');
          if (_DirectoryCopy._type(name) != FileSystemEntityType.notFound) {
            _unsafe(name);
          }
        }
      }
    }

    checkFinalCopies();
    await copy.transfer(folders, zips, checkRoot);
    await archiveChange.verifyCopies();
    validate();
    await _settings.saveDownloadPath(
      selected,
      prepare: () async {
        await archiveChange.write(_database);
        await _prepareRecords(copy, selected, galleries, archives);
      },
      validate: () async {
        await copy.verify();
        checkFinalCopies();
        if (_directory(_oldPath) != copy.source || _directory(selected) != copy.destination) {
          _unsafe(selected);
        }
        validate();
      },
    );
    archiveChange.publish();
  }

  Future<void> _prepareRecords(_DirectoryCopy copy, String selected, Map<int, GalleryDownloadInfo> galleries, Map<int, Object> archives) async {
    final counts = await _database
        .customSelect(
          'SELECT (SELECT COUNT(*) FROM gallery_downloaded_v2) AS galleries, (SELECT COUNT(*) FROM archive_downloaded_v2) AS archives',
        )
        .getSingle();
    if (counts.read<int>('galleries') != galleries.length || counts.read<int>('archives') != archives.length) {
      throw StateError('Stored download tasks changed while copying');
    }
    for (final ids in archives.keys.slices(400)) {
      final rows = await ArchiveDao.selectArchivesByGid(ids, database: _database);
      if (rows.length != ids.length ||
          rows.values
              .any((row) => _archiveKey(row) != archives[row.gid] || row.archiveStatusCode != _archives.archiveDownloadInfos[row.gid]?.archiveStatus.code)) {
        throw StateError('Archive task changed while copying');
      }
    }
    for (final ids in galleries.keys.slices(400)) {
      final rows = await GalleryDao.selectQueueEntries(_database, gids: ids);
      if (rows.length != ids.length) {
        throw StateError('Missing gallery identity');
      }
      for (final entry in rows) {
        final gallery = galleries[entry.gallery.gid]!;
        if (gallery.taskId != entry.taskId ||
            gallery.sanitizedTitle != entry.gallery.sanitizedTitle ||
            gallery.token != entry.gallery.token ||
            gallery.downloadOriginalImage != entry.gallery.downloadOriginalImage ||
            entry.gallery.downloadStatusIndex == DownloadStatus.downloading.index) {
          throw StateError('Gallery task changed while copying');
        }
        await _rebaseImages(entry.gallery, copy, selected);
      }
    }
  }

  static Object _archiveKey(ArchiveDownloadedData row) =>
      (row.token, row.title, row.galleryUrl, row.insertTime, row.isOriginal, row.pageCount, row.sanitizedTitle);

  // Commit all path rows with the config. Do not hold SQLite's writer lock
  // while waiting for the gallery service's per-task queues.
  Future<void> _rebaseImages(GalleryDownloadedData gallery, _DirectoryCopy copy, String destination) async {
    final album = p.basename(DownloadPathResolver.computeGalleryDownloadAbsolutePath(gallery));
    final base = pathService.getVisibleDir().path;
    final images = await GalleryImageDao.selectImagesByGalleryId(gallery.gid);
    final expected = <int, String>{};
    await _database.batch((batch) {
      for (final image in images) {
        final url = gallery.downloadOriginalImage ? image.originalImageUrl ?? image.url : image.url;
        final old = DownloadPathResolver.computeImageDownloadRelativePath(gallery, url, image.serialNo, storedPath: image.path);
        final name = p.basename(old);
        if (image.downloadStatusIndex == DownloadStatus.downloaded.index && !copy.hasPage(album, name)) {
          _unsafe(old);
        }
        final next = p.relative(p.join(destination, album, name), from: base);
        expected[image.serialNo] = next;
        batch.update(_database.image, ImageCompanion(path: Value(next)), where: (row) => row.gid.equals(gallery.gid) & row.serialNo.equals(image.serialNo));
      }
    });
    final moved = await GalleryImageDao.selectImagesByGalleryId(gallery.gid);
    if (moved.length != expected.length || moved.any((row) => expected[row.serialNo] != row.path)) {
      throw StateError('Incomplete gallery path update');
    }
  }
}

Never _unsafe(String path) => throw FileSystemException('Unsafe or changed download entry', path);

String _directory(String path, {String? resetFrom}) {
  if (!p.isAbsolute(path) || p.split(path).contains('..') || path.contains('\x00')) {
    _unsafe(path);
  }
  final root = p.normalize(path);
  if (p.dirname(root) == root || FileUtil.hasLinkedParent(root)) {
    _unsafe(root);
  }
  final dir = Directory(root);
  if (resetFrom != null && FileSystemEntity.typeSync(root, followLinks: false) == FileSystemEntityType.notFound) {
    _outside(resetFrom, dir.parent.resolveSymbolicLinksSync());
    dir.createSync();
  }
  if (FileSystemEntity.typeSync(root, followLinks: false) != FileSystemEntityType.directory || GalleryBatchDiskScope.capture(root, 0, const []) == null) {
    _unsafe(root);
  }
  return dir.resolveSymbolicLinksSync();
}

void _outside(String root, String child) {
  // Compare actual directories as well as names (case-insensitive volumes,
  // system aliases such as /var, and different spellings of the same path).
  for (var path = child; path != p.dirname(path); path = p.dirname(path)) {
    if (FileSystemEntity.identicalSync(root, path)) {
      _unsafe(path);
    }
  }
}

typedef _Album = ({String token, ArchiveDownloadedData? archive, bool completed});

class _DirectoryCopy {
  _DirectoryCopy(this.source, this.destination)
      : sourceId = _identity(source, directory: true),
        destinationId = _identity(destination, directory: true);

  final String source, destination;
  final Object sourceId, destinationId;
  final _directories = <String, Object>{};
  final _files = <String, Object>{};
  final _read = Uint8List(128 * 1024);
  final _compare = Uint8List(128 * 1024);

  bool hasPage(String album, String name) => _files.containsKey(p.join(destination, album, name));

  void checkRoots() {
    if (FileUtil.hasLinkedParent(source) ||
        FileUtil.hasLinkedParent(destination) ||
        _identity(source, directory: true) != sourceId ||
        _identity(destination, directory: true) != destinationId) {
      _unsafe(destination);
    }
  }

  // In-place file changes don't update parent directory timestamps. Check
  // both copies again before committing, yielding between groups of stats.
  Future<void> verify() async {
    checkRoots();
    var checked = 0;
    for (final (entries, directory) in [(_files, false), (_directories, true)]) {
      for (final entry in entries.entries) {
        if (entry.value != _identity(entry.key, directory: directory, version: true)) {
          _unsafe(entry.key);
        }
        if (++checked % 256 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }
    }
    checkRoots();
  }

  Future<void> transfer(Map<String, _Album> folders, List<String> zips, void Function() check) async {
    // Probe a unique empty directory, never a fixed filename in a user's folder.
    final probe = Directory(destination).createTempSync('.jhentai-check-');
    probe.deleteSync();
    _directories[source] = _identity(source, directory: true, version: true);
    await _addRestorableFolders(folders);
    final absent = <String>[];
    for (final file in [
      '.nomedia',
      for (final zip in zips) ...[zip, '$zip.jdtemp']
    ]) {
      check();
      _checkName(file);
      final input = p.join(source, file);
      final output = p.join(destination, file);
      if (_type(input) == FileSystemEntityType.notFound) {
        if (file != '.nomedia') {
          absent.add(output);
        } else if (_type(output) != FileSystemEntityType.notFound) {
          _identity(output, singleLink: true);
        }
        continue;
      }
      await _file(input, output);
    }
    for (final entry in folders.entries) {
      check();
      _checkName(entry.key);
      final input = p.join(source, entry.key);
      final output = p.join(destination, entry.key);
      if (!entry.value.completed && _type(input) == FileSystemEntityType.notFound) {
        absent.add(output);
        continue;
      }
      await _folder(input, output, check);
    }
    _directories[destination] = _identity(destination, directory: true, version: true);
    // A resume file or an album can arrive after we passed its original slot.
    for (final path in absent) {
      if (_type(path) != FileSystemEntityType.notFound) {
        _unsafe(path);
      }
    }
  }

  // Retain restore-only albums, but a numeric substring in an arbitrary path
  // or a ZIP filename alone is not evidence of an application download.
  Future<void> _addRestorableFolders(Map<String, _Album> folders) async {
    final pattern = RegExp(r'^(Archive - )?([1-9][0-9]*) - ');
    await for (final child in Directory(source).list(followLinks: false)) {
      final name = p.basename(child.path);
      final match = pattern.firstMatch(name);
      if (child is! Directory || match == null) {
        continue;
      }
      final isArchive = match.group(1) != null;
      final marker = p.join(child.path, isArchive ? ArchiveDownloadFiles.metadataName : GalleryDownloadService.metadataFileName);
      if (_type(marker) != FileSystemEntityType.file) {
        continue;
      }
      final known = folders[name];
      final before = _identity(marker);
      final handle = _open(marker);
      try {
        final length = handle.lengthSync();
        if (length > 64 * 1024 * 1024) {
          throw const FormatException('Oversized download metadata');
        }
        final data = jsonDecode(utf8.decode(await handle.read(length)));
        final row = !isArchive && data is Map ? data['gallery'] : data;
        final archive = known?.archive;
        if (row is! Map ||
            row['gid'] != int.tryParse(match.group(2)!) ||
            row['token'] is! String ||
            (row['token'] as String).isEmpty ||
            (known != null && known.token != row['token']) ||
            (archive != null &&
                ((row['isOriginal'] ?? archive.isOriginal) != archive.isOriginal || (row['insertTime'] ?? archive.insertTime) != archive.insertTime))) {
          throw const FormatException('Metadata does not match this album');
        }
        _files[marker] = before;
        folders[name] ??= (token: row['token'] as String, archive: null, completed: true);
      } on FormatException {
        if (known != null) {
          _unsafe(marker);
        }
      } finally {
        await handle.close();
      }
    }
  }

  static FileSystemEntityType _type(String path) => FileSystemEntity.typeSync(path, followLinks: false);

  static void _checkName(String name) {
    if (name.isEmpty || name == '.' || name == '..' || name.contains(RegExp(r'[/\\\x00\uFFFD]'))) {
      _unsafe(name);
    }
  }

  Future<void> _folder(String input, String output, void Function() check) async {
    final sourceStamp = _identity(input, directory: true, version: true);
    _directories[input] = sourceStamp;
    final reuse = _type(output) != FileSystemEntityType.notFound;
    if (!reuse) {
      Directory(output).createSync();
    }
    final targetStamp = _identity(output, directory: true);
    void current() {
      check();
      if (_identity(input, directory: true, version: true) != sourceStamp || _identity(output, directory: true) != targetStamp) {
        _unsafe(output);
      }
    }

    if (reuse) {
      // A retry may share a previously copied subtree, not an unrelated album.
      await for (final child in Directory(output).list(followLinks: false)) {
        current();
        final original = p.join(input, p.basename(child.path));
        if (child is Link || _type(original) != _type(child.path)) {
          _unsafe(child.path);
        }
      }
    }
    await for (final child in Directory(input).list(followLinks: false)) {
      current();
      final name = p.basename(child.path);
      _checkName(name);
      final target = p.join(output, name);
      if (child is Directory) {
        await _folder(child.path, target, current);
      } else if (child is File && FileUtil.isJHenTaiFile(child)) {
        await _file(child.path, target);
      } else if (child is! File) {
        _unsafe(child.path);
      }
    }
    current();
    _directories[output] = _identity(output, directory: true, version: true);
    await for (final child in Directory(output).list(followLinks: false)) {
      if (!_files.containsKey(child.path) && !_directories.containsKey(child.path)) {
        _unsafe(child.path);
      }
    }
  }

  Future<void> _file(String input, String output, {void Function()? beforePublish}) async {
    final before = _files.putIfAbsent(input, () => _identity(input));
    if (_type(output) != FileSystemEntityType.notFound) {
      final existing = _identity(output, singleLink: true);
      if (FileSystemEntity.identicalSync(input, output)) {
        _unsafe(output);
      }
      await _stream(input, output, compare: true);
      if (existing != _identity(output) || before != _identity(input)) {
        _unsafe(output);
      }
      _files[output] = existing;
      return;
    }

    final folder = p.dirname(output);
    final parent = _identity(folder, directory: true);
    final stage = p.join(folder, '${FileUtil.galleryDownloadStagingPrefix}${const Uuid().v4()}.part');
    final file = File(stage)..createSync(exclusive: true);
    final id = _identity(stage, writable: true);
    try {
      await _stream(input, stage, compare: false);
      final staged = _identity(stage);
      await _stream(input, stage, compare: true);
      checkRoots();
      if (staged != _identity(stage) || before != _identity(input) || parent != _identity(folder, directory: true) || id != _identity(stage, writable: true)) {
        _unsafe(output);
      }
      beforePublish?.call();
      publishFileExclusively(stage, output);
      if (Platform.isMacOS && _identity(output, writable: true) != id) {
        _unsafe(output);
      }
    } finally {
      if (_type(stage) == FileSystemEntityType.file &&
          !FileUtil.hasLinkedParent(stage) &&
          parent == _identity(folder, directory: true) &&
          id == _identity(stage, writable: true)) {
        file.deleteSync();
      }
    }
    _files[output] = _identity(output, singleLink: true);
  }

  Future<void> _stream(String input, String output, {required bool compare}) async {
    final from = _open(input);
    try {
      final to = _open(output, write: !compare);
      try {
        final size = from.lengthSync();
        if (to.lengthSync() != (compare ? size : 0)) {
          _unsafe(output);
        }
        for (var offset = 0; offset < size;) {
          final count = await from.readInto(_read);
          if (count == 0) {
            _unsafe(input);
          }
          if (compare) {
            if (await to.readInto(_compare, 0, count) != count ||
                !listEquals(Uint8List.sublistView(_read, 0, count), Uint8List.sublistView(_compare, 0, count))) {
              _unsafe(output);
            }
          } else {
            await to.writeFrom(_read, 0, count);
          }
          offset += count;
        }
        if (!compare) {
          await to.flush();
        }
      } finally {
        await to.close();
      }
    } finally {
      await from.close();
    }
  }
}

Object _identity(String path, {bool directory = false, bool writable = false, bool version = false, bool singleLink = false}) {
  if (Platform.isMacOS) {
    final file = DarwinFile.stamp(path, directory: directory, singleLink: singleLink);
    return (directory && !version) || writable ? file.id : file;
  }
  if (FileSystemEntity.typeSync(path, followLinks: false) != (directory ? FileSystemEntityType.directory : FileSystemEntityType.file)) {
    _unsafe(path);
  }
  if ((directory && !version) || writable) {
    return File(path).resolveSymbolicLinksSync();
  }
  final stat = FileStat.statSync(path);
  return (stat.size, stat.changed, stat.modified);
}

RandomAccessFile _open(String path, {bool write = false}) {
  final mode = write ? FileMode.append : FileMode.read;
  if (!Platform.isMacOS) {
    if (FileUtil.hasLinkedParent(path) || FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) {
      _unsafe(path);
    }
    return File(path).openSync(mode: mode);
  }
  return DarwinFile.withFile(path, write ? 2 : 0, (fd) => File('/dev/fd/$fd').openSync(mode: mode));
}
