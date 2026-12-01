import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../../../model/gallery_image.dart';
import '../../../../model/read_page_info.dart';
import '../../../../service/gallery_download/download_path_resolver.dart';
import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../service/macos_reader_page_files.dart';
import '../../../../service/path_service.dart';
import '../../read_page_state.dart';
import 'reader_cache_snapshot.dart';
import 'single_image_save.dart';

enum ReaderOriginalPageStatus { ready, unavailable, changed, cancelled, unsupported, failed }

enum ReaderPageCopyStatus { copied, empty, unavailable, changed, cancelled, tooLarge, unsupported, failed }

enum ReaderPageCropStatus { cropped, unchanged, unavailable, changed, cancelled, unsupported, failed }

typedef _PageSource = ({GalleryImage image, ReadMode mode, String path, String name, String? cacheRevision});

/// A particular original page and file revision in one reader session.
class ReaderOriginalPage {
  ReaderOriginalPage._(this._owner, this.index, this._source, this._revision);

  final ReaderOriginalPages _owner;
  final int index;
  final _PageSource _source;
  final String _revision;

  int get pageNumber => index + 1;
  File get file => File(_source.path);
  String get revision => _revision;
  Object get identity => (_owner, index, _source, _revision);

  /// The in-memory page mapping. The file itself is verified on use.
  bool get isCurrent => _source == _owner._sourceAt(index);

  Future<bool> isFileCurrent() async {
    try {
      return await _owner._verify(this, null) == null;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Map<String, Object> get _fileArguments => {'path': _source.path, 'revision': _revision};
}

class ReaderOriginalPageResult {
  const ReaderOriginalPageResult(this.status, {this.page});

  final ReaderOriginalPageStatus status;
  final ReaderOriginalPage? page;
}

class ReaderOriginalPageStageResult<T> {
  const ReaderOriginalPageStageResult(this.status, {this.value});

  final ReaderOriginalPageStatus status;
  final T? value;
}

class ReaderPageCopyResult {
  const ReaderPageCopyResult(this.status, {this.copiedCount = 0, this.pageIndex});

  final ReaderPageCopyStatus status;
  final int copiedCount;
  final int? pageIndex;
}

class ReaderPageCropResult {
  const ReaderPageCropResult(this.status, {this.bounds, this.pixelWidth, this.pixelHeight});

  final ReaderPageCropStatus status;

  /// The retained rectangle in upright image coordinates, normalized to 0–1
  /// with the origin at the top left. Only present when a crop was detected.
  final Rect? bounds;
  final int? pixelWidth;
  final int? pixelHeight;
}

/// Resolves only the files already belonging to this reader's original pages.
class ReaderOriginalPages {
  ReaderOriginalPages(this._reader, {required bool Function() isOpen}) : _isOpen = isOpen;

  static bool get isSupported => Platform.isMacOS && Abi.current() == Abi.macosArm64;

  final ReadPageState _reader;
  final bool Function() _isOpen;
  final _online = <int, ({GalleryImage image, String url, File file, String revision})>{};
  final _crops = <Object, Future<ReaderPageCropResult>>{};

  void rememberOnline(int index, GalleryImage image, String url, File file, ReaderPageFileStamp stamp) {
    if (_isOpen() &&
        _reader.readPageInfo.mode == ReadMode.online &&
        identical(_reader.images.elementAtOrNull(index), image) &&
        galleryImageDisplayUrl(image.url) == url) {
      _online[index] = (image: image, url: url, file: file, revision: stamp.revision);
    }
  }

  void forgetOnline(int index) => _online.remove(index);

  void dispose() {
    _online.clear();
    _crops.clear();
  }

  _PageSource? _sourceAt(int index) {
    final info = _reader.readPageInfo;
    if (!_isOpen() || index < 0 || index >= info.pageCount) {
      return null;
    }
    final image = _reader.images.elementAtOrNull(index);
    if (image == null) {
      return null;
    }

    if (info.mode == ReadMode.online) {
      final cached = _online[index];
      if (cached == null || !identical(cached.image, image) || cached.url != galleryImageDisplayUrl(image.url)) {
        return null;
      }
      return (
        image: image,
        mode: info.mode,
        path: cached.file.path,
        name: p.basename(Uri.parse(cached.url).path),
        cacheRevision: cached.revision,
      );
    }

    final path = image.path;
    if (path == null || path.isEmpty) {
      return null;
    }
    if (info.mode == ReadMode.downloaded && (_reader.currentDownload == null || image.downloadStatus != DownloadStatus.downloaded)) {
      return null;
    }
    final absolutePath = DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(path);
    return (image: image, mode: info.mode, path: absolutePath, name: p.basename(path), cacheRevision: null);
  }

  Future<ReaderOriginalPageResult> inspect(int index) async => (await available([index]))[index]!;

  /// Bind the displayed stream to its original without opening a path during build.
  ReaderOriginalPage? fromDecoded(int index, GalleryImage image, ReaderDecodedFile decoded) {
    final source = _sourceAt(index);
    if (source == null || !identical(source.image, image) || source.path != decoded.path ||
        (source.cacheRevision != null && source.cacheRevision != decoded.revision)) {
      return null;
    }
    return ReaderOriginalPage._(this, index, source, decoded.revision);
  }

  /// Checks the requested indices in batches without listing download or cache directories.
  Future<Map<int, ReaderOriginalPageResult>> available(Iterable<int> indices, {bool Function()? isCancelled}) async {
    final supported = isSupported;
    final requested = {for (final index in indices) index: supported ? _sourceAt(index) : null};
    final results = <int, ReaderOriginalPageResult>{};
    final candidates = requested.keys.where((index) => requested[index] != null).toList();
    const batchSize = 48;
    for (var start = 0; start < candidates.length && isCancelled?.call() != true; start += batchSize) {
      final batch = candidates.sublist(start, (start + batchSize).clamp(0, candidates.length));
      final List<ReaderPageFileStamp?> versions;
      try {
        versions = await readReaderPageFileStamps([for (final index in batch) requested[index]!.path]);
      } on MissingPluginException {
        return {for (final index in requested.keys) index: const ReaderOriginalPageResult(ReaderOriginalPageStatus.unsupported)};
      } on PlatformException {
        return {for (final index in requested.keys) index: const ReaderOriginalPageResult(ReaderOriginalPageStatus.failed)};
      }
      for (var offset = 0; offset < batch.length; offset++) {
        final index = batch[offset];
        final candidate = requested[index]!;
        final version = versions.elementAtOrNull(offset);
        if (_sourceAt(index) != candidate) {
          results[index] = const ReaderOriginalPageResult(ReaderOriginalPageStatus.changed);
        } else if (version == null) {
          results[index] = const ReaderOriginalPageResult(ReaderOriginalPageStatus.unavailable);
        } else if (candidate.cacheRevision != null && candidate.cacheRevision != version.revision) {
          results[index] = const ReaderOriginalPageResult(ReaderOriginalPageStatus.changed);
        } else {
          results[index] = ReaderOriginalPageResult(
            ReaderOriginalPageStatus.ready,
            page: ReaderOriginalPage._(this, index, candidate, version.revision),
          );
        }
      }
    }
    if (isCancelled?.call() == true) {
      return {for (final index in requested.keys) index: const ReaderOriginalPageResult(ReaderOriginalPageStatus.cancelled)};
    }
    return {
      for (final index in requested.keys)
        index: results[index]?.page?.isCurrent == false
            ? const ReaderOriginalPageResult(ReaderOriginalPageStatus.changed)
            : results[index] ?? ReaderOriginalPageResult(supported ? ReaderOriginalPageStatus.unavailable : ReaderOriginalPageStatus.unsupported),
    };
  }

  ReaderOriginalPageStatus? _guard(ReaderOriginalPage page, bool Function()? isCancelled) {
    if (isCancelled?.call() == true) {
      return ReaderOriginalPageStatus.cancelled;
    }
    if (!identical(page._owner, this) || !page.isCurrent) {
      return ReaderOriginalPageStatus.changed;
    }
    return null;
  }

  Future<ReaderOriginalPageStatus?> _verify(ReaderOriginalPage page, bool Function()? isCancelled) async {
    final pending = _guard(page, isCancelled);
    if (pending != null) {
      return pending;
    }
    final stamp = (await readReaderPageFileStamps([page._source.path])).firstOrNull;
    final current = _guard(page, isCancelled);
    if (current != null) {
      return current;
    }
    if (stamp == null) {
      return ReaderOriginalPageStatus.unavailable;
    }
    return stamp.revision == page._revision ? null : ReaderOriginalPageStatus.changed;
  }

  /// Supplies a disposable snapshot of the selected original to local readers
  /// such as OCR, even if the reader's cache is evicted while they are working.
  Future<ReaderOriginalPageStageResult<T>> withStaged<T>(
    ReaderOriginalPage page,
    Future<T> Function(File file) use, {
    bool Function()? isCancelled,
  }) async {
    Directory? directory;
    try {
      final before = await _verify(page, isCancelled);
      if (before != null) {
        return ReaderOriginalPageStageResult(before);
      }

      directory = await pathService.tempDir.createTemp('jhentai-original-page-');
      final source = File(p.join(directory.path, 'source'));
      final staged = await stageReaderCacheImage(page.file, source);
      final after = await _verify(page, isCancelled);
      if (after != null || !staged) {
        return ReaderOriginalPageStageResult(after ?? ReaderOriginalPageStatus.unavailable);
      }

      final image = await prepareLocalSingleImageSave(source, fileNameStem: 'page', sourceName: page._source.name);
      final file = await source.rename(p.join(directory.path, image.fileName));
      final beforeUse = _guard(page, isCancelled);
      if (beforeUse != null) {
        return ReaderOriginalPageStageResult(beforeUse);
      }
      final value = await use(file);
      final afterUse = await _verify(page, isCancelled);
      return afterUse == null ? ReaderOriginalPageStageResult(ReaderOriginalPageStatus.ready, value: value) : ReaderOriginalPageStageResult(afterUse);
    } on FormatException {
      return const ReaderOriginalPageStageResult(ReaderOriginalPageStatus.unsupported);
    } on MissingPluginException {
      return const ReaderOriginalPageStageResult(ReaderOriginalPageStatus.unsupported);
    } on PlatformException {
      return const ReaderOriginalPageStageResult(ReaderOriginalPageStatus.failed);
    } on FileSystemException {
      return ReaderOriginalPageStageResult(_guard(page, isCancelled) ?? ReaderOriginalPageStatus.failed);
    } finally {
      try {
        await directory?.delete(recursive: true);
      } on FileSystemException {
        // A purge may have removed the temporary directory while it was in use.
      }
    }
  }

  static final _copyStatuses = ReaderPageCopyStatus.values.asNameMap();
  static final _cropStatuses = ReaderPageCropStatus.values.asNameMap();

  /// Writes exactly the indicated revisions, sorted in original page order.
  Future<ReaderPageCopyResult> copy(Iterable<ReaderOriginalPage> pages, {bool Function()? isCancelled}) async {
    final selected = <int, ReaderOriginalPage>{};
    for (final page in pages) {
      final previous = selected[page.index];
      if (!identical(page._owner, this) || (previous != null && previous.identity != page.identity)) {
        return ReaderPageCopyResult(ReaderPageCopyStatus.changed, pageIndex: page.index);
      }
      selected[page.index] = page;
    }
    if (selected.isEmpty) {
      return const ReaderPageCopyResult(ReaderPageCopyStatus.empty);
    }
    if (selected.length > 32) {
      return const ReaderPageCopyResult(ReaderPageCopyStatus.tooLarge);
    }

    final ordered = selected.values.toList()..sort((a, b) => a.index.compareTo(b.index));
    final nameWidth = _reader.readPageInfo.pageCount.toString().length.clamp(4, 12);
    String? preparation;
    try {
      final inputs = <Map<String, Object>>[];
      for (final page in ordered) {
        final invalid = _guard(page, isCancelled);
        if (invalid != null) {
          return ReaderPageCopyResult(_copyStatuses[invalid.name]!, pageIndex: page.index);
        }
        PreparedSingleImageSave prepared;
        try {
          prepared = await prepareLocalSingleImageSave(
            page.file,
            fileNameStem: 'page-${page.pageNumber.toString().padLeft(nameWidth, '0')}',
            sourceName: page._source.name,
          );
        } on FileSystemException {
          final status = await _verify(page, isCancelled);
          return ReaderPageCopyResult(_copyStatuses[status?.name] ?? ReaderPageCopyStatus.failed, pageIndex: page.index);
        } on FormatException {
          final status = await _verify(page, isCancelled);
          return ReaderPageCopyResult(_copyStatuses[status?.name] ?? ReaderPageCopyStatus.unsupported, pageIndex: page.index);
        }
        inputs.add({...page._fileArguments, 'index': page.index, 'name': prepared.fileName});
      }

      if (isCancelled?.call() == true) {
        return const ReaderPageCopyResult(ReaderPageCopyStatus.cancelled);
      }
      final prepared = await macosReaderPageOperations.invokeMapMethod<String, Object?>('prepareClipboard', inputs);
      preparation = prepared?['id'] as String?;
      if (preparation == null) {
        return _copyResult(prepared);
      }

      // Once commit is sent the OS may publish the batch immediately. Model
      // identity and explicit cancellation are checked before that boundary.
      for (final page in ordered) {
        final invalid = _guard(page, isCancelled);
        if (invalid != null) {
          return ReaderPageCopyResult(_copyStatuses[invalid.name]!, pageIndex: page.index);
        }
      }
      final result = await macosReaderPageOperations.invokeMapMethod<String, Object?>('commitClipboard', preparation);
      if (result?['status'] == 'copied') {
        preparation = null;
      }
      return _copyResult(result);
    } on MissingPluginException {
      return const ReaderPageCopyResult(ReaderPageCopyStatus.unsupported);
    } on PlatformException {
      return const ReaderPageCopyResult(ReaderPageCopyStatus.failed);
    } finally {
      if (preparation != null) {
        await macosReaderPageOperations
            .invokeMethod<void>('discardClipboard', preparation)
            .onError<PlatformException>((_, __) {})
            .onError<MissingPluginException>((_, __) {});
      }
    }
  }

  ReaderPageCopyResult _copyResult(Map<String, Object?>? result) => ReaderPageCopyResult(
        _copyStatuses[result?['status']] ?? ReaderPageCopyStatus.failed,
        copiedCount: result?['count'] as int? ?? 0,
        pageIndex: result?['index'] as int?,
      );

  Future<ReaderPageCropResult> detectWhiteMargins(ReaderOriginalPage page, {bool Function()? isCancelled}) async {
    final before = _guard(page, isCancelled);
    if (before != null) {
      return ReaderPageCropResult(_cropStatuses[before.name]!);
    }
    final result = await _crops.putIfAbsent(page.identity, () => _detect(page).whenComplete(() {
          _crops.remove(page.identity);
        }));
    final after = _guard(page, isCancelled);
    return after == null ? result : ReaderPageCropResult(_cropStatuses[after.name]!);
  }

  Future<ReaderPageCropResult> _detect(ReaderOriginalPage page) async {
    try {
      final result = await macosReaderPageOperations.invokeMapMethod<String, Object?>('detectWhiteMargins', page._fileArguments);
      final status = _cropStatuses[result?['status']] ?? ReaderPageCropStatus.failed;
      final bounds = result?['bounds'];
      return ReaderPageCropResult(
        status,
        bounds: switch (bounds) {
          [num left, num top, num right, num bottom] => Rect.fromLTRB(left.toDouble(), top.toDouble(), right.toDouble(), bottom.toDouble()),
          _ => null,
        },
        pixelWidth: result?['width'] as int?,
        pixelHeight: result?['height'] as int?,
      );
    } on MissingPluginException {
      return const ReaderPageCropResult(ReaderPageCropStatus.unsupported);
    } on PlatformException {
      return const ReaderPageCropResult(ReaderPageCropStatus.failed);
    }
  }
}
