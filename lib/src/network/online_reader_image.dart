import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart';
// The concrete IO provider exposes the same codec hook as the existing reader gate.
// ignore: implementation_imports
import 'package:extended_image_library/src/network/network_image_io.dart' as network_image_io;
import 'package:flutter/foundation.dart' show DiagnosticsNode, InformationCollector, debugPrint;
import 'package:flutter/painting.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../service/macos_reader_page_files.dart';
import 'online_reader_http.dart';
import 'online_reader_limits.dart';

part 'online_reader_image_request.dart';

/// One explicit refresh of an original page. Mounts of that page can share it,
/// and a mount interrupted before decoding can resume it with a new load.
class OnlineReaderImageRefresh {
  bool _satisfied = false;
}

/// The lifetime of a resolved online reader image at one original page index.
class OnlineReaderImageLoad {
  OnlineReaderImageLoad({
    bool visible = false,
    this.idleTimeout = const Duration(seconds: 25),
    this.refresh,
    this.onCacheReady,
    this.limits,
    this.redirectedSite,
    this.isCurrent,
    this.onInvalidated,
    this.allowNetwork,
  })
      : assert(idleTimeout > Duration.zero),
        _visible = visible;

  final Duration idleTimeout;
  final OnlineReaderLimits? limits;
  final OnlineReaderLimits? redirectedSite;
  final bool Function()? isCurrent;
  final void Function()? onInvalidated;

  void _checkSource() {
    if (!_cancelled && isCurrent?.call() == false) {
      cancel();
      if (_visible && onInvalidated != null) {
        scheduleMicrotask(onInvalidated!);
      }
    }
  }

  final bool Function()? allowNetwork;
  final OnlineReaderImageRefresh? refresh;
  final void Function(String url, File file, ReaderPageFileStamp stamp)? onCacheReady;
  bool _visible;
  bool _cancelled = false;
  _OnlineReaderImageEntry? _pending;
  _ReaderImageStreamCompleter? _resolved;

  bool get isCancelled => _cancelled;
  bool _deferred = false;
  bool get isDeferred => _deferred;

  /// The disk file belonging to these decoded pixels. A displaced stream may
  /// keep painting its own pixels after another page refreshed the same URL.
  File? get decodedCacheFile {
    final entry = _resolved?.entry;
    return !_cancelled && entry != null && entry._settled && entry._canPublishCache ? entry._decodedCacheFile : null;
  }

  bool get hasMultipleFrames => _resolved?.entry._hasMultipleFrames ?? false;

  ReaderDecodedFile? get decodedFile {
    final file = decodedCacheFile;
    final stamp = _resolved?.entry._decodedCacheStamp;
    return file == null || stamp == null ? null : (path: file.path, revision: stamp.revision);
  }

  void _reportCache() {
    final file = decodedCacheFile;
    final entry = _resolved?.entry;
    final stamp = entry?._decodedCacheStamp;
    if (file != null && entry != null && stamp != null) {
      onCacheReady?.call(entry.provider.url, file, stamp);
    }
  }

  bool get hasSingleFrame {
    final entry = _resolved?.entry;
    return entry != null && entry._settled && !entry._hasMultipleFrames;
  }

  /// Neighbors can finish preloading until they first enter the viewport.
  void setVisible(bool visible) {
    if (_cancelled || visible == _visible) {
      return;
    }
    _visible = visible;
    if (visible) {
      _pending?.updateObservation();
    } else if (_pending != null) {
      cancel();
    }
  }

  /// Invalidate deferred resolves and release pending work, including prefetch
  /// that has never been visible. Keep already resolved pixels on screen.
  void cancelUnfinished() {
    if (_pending != null || _resolved?._disposed != false) {
      cancel();
    }
  }

  /// Invalidate a replaced or unmounted owner. Only its own completed cache
  /// entry can be evicted, and other listeners can keep displaying it.
  void cancel({bool evictCompleted = false}) {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    if (evictCompleted) {
      _resolved?.entry.evictCompleted();
    }
    _resolved = null;
    final pending = _pending;
    _pending = null;
    pending?.detach(this);
  }
}

/// Supplies cancellable loading to online reader body images. The inherited
/// codec hook still supports resizing and the reader's animation gate.
class OnlineReaderImageProvider extends network_image_io.ExtendedNetworkImageProvider {
  OnlineReaderImageProvider(
    super.url, {
    this.load,
    super.headers,
    super.cache,
    super.printError,
  });

  final OnlineReaderImageLoad? load;

  // A shared in-flight stream must have a single site's permission to send.
  // ExtendedResizeImage uses this key as well. Disk files remain URL based.
  @override
  bool operator ==(covariant Object other) =>
      other is OnlineReaderImageProvider &&
      identical(load?.limits, other.load?.limits) &&
      identical(load?.redirectedSite, other.load?.redirectedSite) &&
      super == other;

  @override
  int get hashCode => Object.hash(super.hashCode, load?.limits, load?.redirectedSite);

  // Index only the reader's live/cache-retained streams so an explicit refresh
  // can also invalidate other decode sizes for the same on-disk image.
  static final _images = <String, Map<Object, _OnlineReaderImageEntry>>{};

  /// Keeps the existing resize/codec behavior and observes the actual key
  /// inserted into the shared Flutter image cache.
  ImageProvider<Object> imageProvider({int? maxBytes}) {
    final resized = ExtendedResizeImage.resizeIfNeeded(provider: this, maxBytes: maxBytes);
    return load != null && !identical(resized, this) ? _ResizedOnlineReaderImage(this, resized) : resized;
  }

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    ExtendedNetworkImageProvider key,
    ImageErrorListener handleError,
  ) {
    if (load == null) {
      super.resolveStreamForKey(configuration, stream, key, handleError);
      return;
    }
    _resolveReaderImage(stream, key, handleError, (decode) => loadImage(key, decode));
  }

  @override
  ImageStreamCompleter loadImage(ExtendedNetworkImageProvider key, ImageDecoderCallback decode) {
    return load?._pending?.start(decode) ?? super.loadImage(key, decode);
  }

  void _resolveReaderImage(
    ImageStream stream,
    Object key,
    ImageErrorListener onError,
    ImageStreamCompleter Function(ImageDecoderCallback) create,
  ) {
    final owner = load!;
    owner._checkSource();
    if (owner.isCancelled || stream.completer != null) {
      // ScrollAwareImageProvider may resolve a previously obtained key later.
      // An invalidated owner must never insert an error under that shared key.
      return;
    }

    final resolved = owner._resolved;
    if (resolved != null && !resolved._disposed && resolved.entry.cacheKey == key) {
      // A neighbor already listening to a displaced generation keeps it, even
      // if ExtendedImage resolves again after an inherited widget changes.
      stream.setCompleter(resolved);
      return;
    }

    final previous = owner._pending;
    if (previous != null && previous.cacheKey != key) {
      // A warm resize variant may not have a pending entry to take ownership.
      owner._pending = null;
      previous.detach(owner);
    }

    final refresh = owner.refresh?._satisfied == false ? owner.refresh : null;
    var entry = _images[url]?[key];
    if (entry != null && !entry._settled) {
      entry._releaseStaleOwners();
      if (entry._cancelled) {
        entry = null;
      }
    }
    if (refresh != null && !identical(entry?.refresh, refresh)) {
      _supersede(url);
      if (entry == null) {
        imageCache.evict(key);
      }
      entry = null;
    }

    final pending = entry?._settled == false ? entry : null;
    pending?.attach(owner);
    final completer = imageCache.putIfAbsent(
      key,
      () {
        if (pending != null) {
          return pending.completer!;
        }
        final entries = _images.putIfAbsent(url, () => {});
        final canPublish = refresh != null || !entries.values.any((entry) => entry.refresh != null && !entry._settled);
        final next = entries[key] = _OnlineReaderImageEntry(this, key, refresh, canPublish: canPublish);
        next.attach(owner);
        try {
          return next.completer = create(PaintingBinding.instance.instantiateImageCodecWithSize);
        } catch (_) {
          next.finish(succeeded: false);
          rethrow;
        }
      },
      onError: onError,
    );
    owner._resolved = completer is _ReaderImageStreamCompleter ? completer : null;
    owner._reportCache();
    if (completer != null) {
      stream.setCompleter(completer);
    }
  }

  static void _supersede(String url, {_OnlineReaderImageEntry? keep}) {
    final entries = _images[url];
    if (entries == null) {
      return;
    }
    for (final entry in entries.values.toList()) {
      if (!identical(entry, keep)) {
        entry._canPublishCache = false;
        entry._forget(evict: true);
      }
    }
  }
}

// ExtendedResizeImage loads its child directly. Keep the ownership check on the
// outer provider so a cache hit and a deferred resolve use the very same key.
class _ResizedOnlineReaderImage extends ImageProvider<Object> {
  const _ResizedOnlineReaderImage(this.network, this.resized);

  final OnlineReaderImageProvider network;
  final ImageProvider<Object> resized;

  @override
  Future<Object> obtainKey(ImageConfiguration configuration) => resized.obtainKey(configuration);

  @override
  void resolveStreamForKey(ImageConfiguration configuration, ImageStream stream, Object key, ImageErrorListener handleError) =>
      network._resolveReaderImage(stream, key, handleError, (decode) => loadImage(key, decode));

  @override
  ImageStreamCompleter loadImage(Object key, ImageDecoderCallback decode) => resized.loadImage(key, decode);

  @override
  bool operator ==(Object other) => other is _ResizedOnlineReaderImage && other.resized == resized;

  @override
  int get hashCode => resized.hashCode;
}

class _OnlineReaderImageEntry {
  _OnlineReaderImageEntry(this.provider, this.cacheKey, this.refresh, {required bool canPublish}) : _canPublishCache = canPublish;

  final OnlineReaderImageProvider provider;
  final Object cacheKey;
  final OnlineReaderImageRefresh? refresh;
  final _owners = <OnlineReaderImageLoad>{};
  final _cancelError = OperationCanceledError('Reader image load cancelled');

  ImageStreamCompleter? completer;
  _OnlineReaderImageRequest? _request;
  bool _canPublishCache;
  File? _decodedCacheFile;
  ReaderPageFileStamp? _decodedCacheStamp;
  bool _hasMultipleFrames = false;
  bool _settled = false;
  bool _cancelled = false;

  void attach(OnlineReaderImageLoad owner) {
    if (_owners.add(owner)) {
      owner._pending?.detach(owner);
      owner._pending = this;
      updateObservation();
    }
  }

  void detach(OnlineReaderImageLoad owner) {
    _owners.remove(owner);
    if (_owners.isEmpty) {
      _cancel();
    } else {
      updateObservation();
    }
  }

  Duration? get _visibleIdleTimeout {
    for (final owner in _owners) {
      if (owner._visible) {
        return owner.idleTimeout;
      }
    }
    return null;
  }

  void updateObservation() => _request?.setIdleTimeout(_visibleIdleTimeout);

  void _cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    _request?.cancel(_cancelError);
    for (final owner in _owners) {
      owner._cancelled = true;
      owner._resolved = null;
    }
    finish(succeeded: false);
  }

  void finish({required bool succeeded}) {
    _settled = true;
    for (final owner in _owners) {
      owner._pending = null;
      if (succeeded) {
        owner._reportCache();
      } else if (identical(owner._resolved?.entry, this)) {
        // A retry on the same mounted preview needs a new completer.
        owner._resolved = null;
      }
    }
    _owners.clear();
    if (!succeeded) {
      _forget(evict: true);
    }
  }

  bool get _ownsCacheKey => identical(OnlineReaderImageProvider._images[provider.url]?[cacheKey], this);

  void evictCompleted() {
    final cache = provider.imageCache;
    if (_settled && _ownsCacheKey && cache.statusForKey(cacheKey).keepAlive) {
      cache.evict(cacheKey, includeLive: false);
    }
  }

  void _forget({required bool evict}) {
    final images = OnlineReaderImageProvider._images[provider.url];
    if (!identical(images?[cacheKey], this)) {
      return;
    }
    images!.remove(cacheKey);
    if (images.isEmpty) {
      OnlineReaderImageProvider._images.remove(provider.url);
    }
    if (evict) {
      provider.imageCache.evict(cacheKey);
    }
  }

  void streamDisposed() {
    _forget(evict: false);
    if (!_settled) {
      _cancel();
    }
  }

  void _releaseStaleOwners() {
    if (_owners.length == 1) {
      _owners.first._checkSource();
    } else {
      for (final owner in _owners.toList()) {
        owner._checkSource();
      }
    }
  }

  void _checkActive() {
    _releaseStaleOwners();
    if (_cancelled) {
      throw _cancelError;
    }
  }

  ImageStreamCompleter start(ImageDecoderCallback decode) {
    final chunks = StreamController<ImageChunkEvent>(sync: true);
    return _ReaderImageStreamCompleter(
      entry: this,
      codec: _loadCodec(decode, chunks),
      scale: provider.scale,
      chunkEvents: chunks.stream,
      debugLabel: provider.url,
    );
  }

  Future<ui.Codec> _loadCodec(ImageDecoderCallback decode, StreamController<ImageChunkEvent> chunks) async {
    ui.Codec? codec;
    bool succeeded = false;
    try {
      File? cacheFile;
      if (provider.cache) {
        try {
          final directory = Directory(path.join((await getTemporaryDirectory()).path, cacheImageFolderName));
          _checkActive();
          cacheFile = File(path.join(directory.path, keyToMd5(provider.url)));
          if (refresh == null && cacheFile.existsSync()) {
            _decodedCacheFile = cacheFile;
            final Uint8List data;
            if (_owners.any((owner) => owner.onCacheReady != null)) {
              final decoded = await readReaderPageForDecode(cacheFile);
              data = decoded.bytes;
              _decodedCacheStamp = decoded.stamp;
            } else {
              data = await cacheFile.readAsBytes();
            }
            _checkActive();
            codec = await provider.instantiateImageCodec(data, decode);
          }
        } on OperationCanceledError {
          rethrow;
        } catch (error) {
          _decodedCacheFile = null;
          _decodedCacheStamp = null;
          _log(error);
        }
      }

      _checkActive();
      if (codec == null) {
        final request = _request = _OnlineReaderImageRequest(
          this,
          (event) {
            if (!_cancelled) {
              chunks.add(event);
            }
          },
        );
        updateObservation();
        final bytes = await request.fetch();
        _request = null;
        _checkActive();

        final staging = cacheFile == null || !_canPublishCache ? null : _stageCacheFile(cacheFile, bytes);
        try {
          codec = await provider.instantiateImageCodec(bytes, decode);
        } finally {
          if (staging != null) {
            final prepared = await staging;
            if (prepared != null) {
              await _finishCacheFile(prepared, cacheFile!, decoded: codec != null);
            }
          }
        }
      }
      _checkActive();
      _hasMultipleFrames = codec.frameCount > 1;
      final completedRefresh = refresh;
      if (completedRefresh != null) {
        completedRefresh._satisfied = true;
        if (_canPublishCache) {
          // Other resize variants may have read the previous disk entry while
          // the refresh was fetching. Existing listeners keep those pixels.
          OnlineReaderImageProvider._supersede(provider.url, keep: this);
        }
      }
      succeeded = true;
      return codec;
    } on OperationCanceledError {
      rethrow;
    } catch (error) {
      _checkActive();
      for (final owner in _owners) {
        // A failed unseen prefetch can try the same URL after entering the
        // viewport, without forcing a page refresh or bypassing disk.
        if (!owner._visible && owner.allowNetwork != null) {
          owner._cancelled = true;
          owner._resolved = null;
        }
      }
      _log(error);
      throw StateError('Failed to load ${provider.url}.');
    } finally {
      if (!succeeded) {
        codec?.dispose();
      }
      _request = null;
      finish(succeeded: succeeded);
      unawaited(chunks.close());
    }
  }

  Future<({File file, ReaderPageFileStamp? stamp})?> _stageCacheFile(File destination, Uint8List bytes) async {
    final directory = destination.parent;
    // Stage beside cacheimage while the codec checks the image header. Cache
    // scans and readers only see files that this generation has published.
    final staging = File(path.join(directory.parent.path, 'jhentai-reader-${const Uuid().v4()}.part'));
    try {
      if (!directory.existsSync()) {
        await directory.create(recursive: true);
        if (_cancelled || !_canPublishCache) {
          return null;
        }
      }
      await staging.writeAsBytes(bytes);
      final stamp = _owners.any((owner) => owner.onCacheReady != null) ? await tryReadReaderPageFileStamp(staging) : null;
      return (file: staging, stamp: stamp);
    } on FileSystemException catch (error) {
      _log(error);
      await _removeStagingFile(staging);
      return null;
    }
  }

  Future<void> _finishCacheFile(
    ({File file, ReaderPageFileStamp? stamp}) prepared,
    File destination, {
    required bool decoded,
  }) async {
    final staging = prepared.file;
    _releaseStaleOwners();
    if (!_cancelled && _canPublishCache && decoded) {
      try {
        // A cancellation cannot interleave with this same-volume atomic rename.
        staging.renameSync(destination.path);
        // Another decode size for this URL can still be showing earlier bytes.
        for (final entry in OnlineReaderImageProvider._images[provider.url]?.values ?? const <_OnlineReaderImageEntry>[]) {
          entry._decodedCacheFile = null;
          entry._decodedCacheStamp = null;
        }
        _decodedCacheFile = destination;
        final stagedStamp = prepared.stamp;
        if (stagedStamp != null) {
          final finalStamp = await tryReadReaderPageFileStamp(destination);
          if (identical(_decodedCacheFile, destination) && finalStamp?.contentId == stagedStamp.contentId) {
            _decodedCacheStamp = finalStamp;
          }
        }
        return;
      } on FileSystemException catch (error) {
        _log(error);
      }
    }
    await _removeStagingFile(staging);
  }

  Future<void> _removeStagingFile(File staging) async {
    if (staging.existsSync()) {
      try {
        await staging.delete();
      } on FileSystemException catch (error) {
        _log(error);
      }
    }
  }

  void _log(Object error) {
    if (provider.printError) {
      debugPrint(error.toString());
    }
  }
}

class _ReaderImageStreamCompleter extends MultiFrameImageStreamCompleter {
  _ReaderImageStreamCompleter({required this.entry, required super.codec, required super.scale, super.chunkEvents, super.debugLabel});

  final _OnlineReaderImageEntry entry;
  bool _disposed = false;

  @override
  void onDisposed() {
    _disposed = true;
    entry.streamDisposed();
    super.onDisposed();
  }

  @override
  void reportError({
    DiagnosticsNode? context,
    required Object exception,
    StackTrace? stack,
    InformationCollector? informationCollector,
    bool silent = false,
  }) {
    if (exception is OperationCanceledError && !hasListeners) {
      return;
    }
    super.reportError(context: context, exception: exception, stack: stack, informationCollector: informationCollector, silent: silent);
  }
}
