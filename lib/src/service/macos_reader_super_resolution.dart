import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';

const _channel = MethodChannel('jhentai/reader_super_resolution');

enum ReaderUpscaleStatus {
  ready,
  widthLimit,
  unsupportedImage,
  missingSource,
  sourceChanged,
  resourceLimit,
  cancelled,
  busy,
  modelUnavailable,
  unsupportedPlatform,
  failed,
}

class ReaderUpscaleResult {
  const ReaderUpscaleResult._(
    this.status, {
    this.file,
    this.width,
    this.height,
    this.sourceDigest,
    this.modelId,
    this.cacheHit = false,
  });

  final ReaderUpscaleStatus status;
  final File? file;
  final int? width;
  final int? height;
  final String? sourceDigest;
  final String? modelId;
  final bool cacheHit;
}

class ReaderUpscaleRequest {
  const ReaderUpscaleRequest._(this._id, this.result);

  final int? _id;
  final Future<ReaderUpscaleResult> result;

  /// Discard this request when its source or reading session is no longer current.
  Future<void> cancel() => _command('cancel');

  /// Make a request for an already prefetched neighbor a foreground request.
  Future<void> promote() => _command('promote');

  Future<void> _command(String method) async {
    final id = _id;
    if (id == null) {
      return;
    }
    try {
      await _channel.invokeMethod<void>(method, {'id': id});
    } on MissingPluginException {
      // An application engine may have detached while the reader was closing.
    } on PlatformException {
      // The reader still discards the result when the page or session changes.
    }
  }
}

/// Process a file the reader already has, using the bundled 2× model.
abstract final class MacosReaderSuperResolution {
  static const defaultWidthLimit = 720;
  static const widthLimits = [540, 720, 1080, 1440, 2160];
  static final _statuses = ReaderUpscaleStatus.values.asNameMap();
  static int _nextId = 0;

  static bool get isSupported =>
      Platform.isMacOS && Abi.current() == Abi.macosArm64;

  /// Call only while automatic enhancement is enabled. Keep displaying the source
  /// until a ready result arrives for this same page and source.
  static ReaderUpscaleRequest request(
    File source, {
    required String revision,
    int widthLimit = defaultWidthLimit,
    bool foreground = true,
  }) {
    if (!isSupported) {
      return ReaderUpscaleRequest._(
        null,
        Future.value(
          const ReaderUpscaleResult._(ReaderUpscaleStatus.unsupportedPlatform),
        ),
      );
    }
    final id = ++_nextId;
    return ReaderUpscaleRequest._(
      id,
      _request(id, source, revision, widthLimit, foreground),
    );
  }

  static Future<ReaderUpscaleResult> _request(
    int id,
    File source,
    String revision,
    int widthLimit,
    bool foreground,
  ) async {
    try {
      final response = await _channel
          .invokeMapMethod<String, Object?>('request', {
            'id': id,
            'path': source.absolute.path,
            'revision': revision,
            'widthLimit': widthLimit,
            'foreground': foreground,
          });
      final status =
          _statuses[response?['status']] ?? ReaderUpscaleStatus.failed;
      if (status != ReaderUpscaleStatus.ready) {
        return ReaderUpscaleResult._(status);
      }
      final path = response?['path'];
      final width = response?['width'];
      final height = response?['height'];
      final digest = response?['sourceDigest'];
      final modelId = response?['modelId'];
      if (path is String &&
          width is int &&
          height is int &&
          digest is String &&
          modelId is String) {
        return ReaderUpscaleResult._(
          status,
          file: File(path),
          width: width,
          height: height,
          sourceDigest: digest,
          modelId: modelId,
          cacheHit: response?['cacheHit'] == true,
        );
      }
    } on MissingPluginException {
      return const ReaderUpscaleResult._(
        ReaderUpscaleStatus.unsupportedPlatform,
      );
    } on PlatformException {
      return const ReaderUpscaleResult._(ReaderUpscaleStatus.failed);
    }
    return const ReaderUpscaleResult._(ReaderUpscaleStatus.failed);
  }
}
