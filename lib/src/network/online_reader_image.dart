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

part 'online_reader_image_request.dart';

/// The lifetime of a resolved online reader image at one original page index.
class OnlineReaderImageLoad {
  OnlineReaderImageLoad({bool visible = false, this.idleTimeout = const Duration(seconds: 25)})
      : assert(idleTimeout > Duration.zero),
        _visible = visible;

  final Duration idleTimeout;
  bool _visible;
  bool _cancelled = false;
  _PendingOnlineReaderImage? _pending;

  bool get isCancelled => _cancelled;

  /// Neighbors can finish preloading until they first enter the viewport.
  void setVisible(bool visible) {
    if (_cancelled || visible == _visible) {
      return;
    }
    _visible = visible;
    if (visible) {
      _pending?.updateObservation();
    } else if (_pending != null) {
      _cancel(wasVisible: true);
    }
  }

  void cancel() => _cancel(wasVisible: _visible);

  void _cancel({required bool wasVisible}) {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    final pending = _pending;
    _pending = null;
    pending?.detach(this, wasVisible: wasVisible);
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

  static final _pendingImages = <Object, _PendingOnlineReaderImage>{};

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
    if (owner.isCancelled) {
      // ScrollAwareImageProvider may resolve a previously obtained key later.
      // An invalidated owner must never insert an error under that shared key.
      return;
    }

    _pendingImages[key]?.attach(owner);
    final completer = imageCache.putIfAbsent(
      key,
      () {
        final existing = stream.completer;
        if (existing != null) {
          return existing;
        }
        final pending = _pendingImages.putIfAbsent(key, () => _PendingOnlineReaderImage(this, key));
        pending.attach(owner);
        try {
          return pending.completer ??= create(PaintingBinding.instance.instantiateImageCodecWithSize);
        } catch (_) {
          pending.finish(evict: false);
          rethrow;
        }
      },
      onError: onError,
    );
    if (completer != null && stream.completer == null) {
      stream.setCompleter(completer);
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

class _PendingOnlineReaderImage {
  _PendingOnlineReaderImage(this.provider, this.cacheKey);

  final OnlineReaderImageProvider provider;
  final Object cacheKey;
  final _owners = <OnlineReaderImageLoad>{};
  final _cancelError = OperationCanceledError('Reader image load cancelled');

  ImageStreamCompleter? completer;
  _OnlineReaderImageRequest? _request;
  bool _cancelled = false;

  void attach(OnlineReaderImageLoad owner) {
    if (_owners.add(owner)) {
      final previous = owner._pending;
      if (previous != null && !identical(previous, this)) {
        previous.detach(owner, wasVisible: owner._visible);
      }
      owner._pending = this;
      updateObservation();
    }
  }

  void detach(OnlineReaderImageLoad owner, {required bool wasVisible}) {
    _owners.remove(owner);
    if (_owners.isEmpty || (wasVisible && _visibleIdleTimeout == null)) {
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
    }
    finish(evict: true);
  }

  void finish({required bool evict}) {
    for (final owner in _owners) {
      owner._pending = null;
    }
    _owners.clear();
    final pending = OnlineReaderImageProvider._pendingImages;
    if (identical(pending[cacheKey], this)) {
      pending.remove(cacheKey);
      if (evict) {
        provider.imageCache.evict(cacheKey);
      }
    }
  }

  void _checkActive() {
    if (_cancelled) {
      throw _cancelError;
    }
  }

  ImageStreamCompleter start(ImageDecoderCallback decode) {
    final chunks = StreamController<ImageChunkEvent>(sync: true);
    return _ReaderImageStreamCompleter(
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
          if (cacheFile.existsSync()) {
            final data = await cacheFile.readAsBytes();
            _checkActive();
            codec = await provider.instantiateImageCodec(data, decode);
          }
        } on OperationCanceledError {
          rethrow;
        } catch (error) {
          _log(error);
        }
      }

      _checkActive();
      if (codec == null) {
        final request = _request = _OnlineReaderImageRequest(
          provider,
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

        final staging = cacheFile == null ? null : _stageCacheFile(cacheFile, bytes);
        try {
          codec = await provider.instantiateImageCodec(bytes, decode);
        } finally {
          if (staging != null) {
            final file = await staging;
            if (file != null) {
              await _finishCacheFile(file, cacheFile!, decoded: codec != null);
            }
          }
        }
      }
      _checkActive();
      succeeded = true;
      return codec;
    } on OperationCanceledError {
      rethrow;
    } catch (error) {
      _checkActive();
      _log(error);
      throw StateError('Failed to load ${provider.url}.');
    } finally {
      if (!succeeded) {
        codec?.dispose();
      }
      _request = null;
      finish(evict: !succeeded);
      unawaited(chunks.close());
    }
  }

  Future<File?> _stageCacheFile(File destination, Uint8List bytes) async {
    final directory = destination.parent;
    // Stage beside cacheimage while the codec checks the image header. Cache
    // scans and readers only see files that this generation has published.
    final staging = File(path.join(directory.parent.path, 'jhentai-reader-${const Uuid().v4()}.part'));
    try {
      if (!directory.existsSync()) {
        await directory.create(recursive: true);
        if (_cancelled) {
          return null;
        }
      }
      await staging.writeAsBytes(bytes);
      return staging;
    } on FileSystemException catch (error) {
      _log(error);
      await _removeStagingFile(staging);
      return null;
    }
  }

  Future<void> _finishCacheFile(File staging, File destination, {required bool decoded}) async {
    if (!_cancelled && decoded) {
      try {
        // A cancellation cannot interleave with this same-volume atomic rename.
        staging.renameSync(destination.path);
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
  _ReaderImageStreamCompleter({required super.codec, required super.scale, super.chunkEvents, super.debugLabel});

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
