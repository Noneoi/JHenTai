import 'dart:io';

import 'package:extended_image/extended_image.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../../service/macos_reader_page_files.dart';
import '../../setting/advanced_setting.dart';
import '../../setting/read_setting.dart';

/// Keep only completed, single-frame local previews alive while the reader's
/// much larger originals rotate through Flutter's image cache.
class ReaderFilePreviews with WidgetsBindingObserver {
  static const _maxBytes = 8 * 1024 * 1024;
  static const _maxEntries = 32;
  final _held = <ImageStreamCompleter, int>{};
  final _listener = ImageStreamListener((info, _) => info.dispose());
  int _bytes = 0;
  late final Worker _settings;

  ReaderFilePreviews() {
    WidgetsBinding.instance.addObserver(this);
    _settings = everAll([readSetting.showThumbnails, advancedSetting.inNoImageMode], (_) => clear());
  }

  Widget? remember(ExtendedImageState state) {
    final stream = state.imageStreamKey;
    final bytes = state.extendedImageInfo?.sizeBytes;
    if (stream is! ImageStreamCompleter || bytes == null || bytes > _maxBytes || _held.containsKey(stream) ||
        !readSetting.showThumbnails.value || advancedSetting.inNoImageMode.value) {
      return null;
    }
    while (_held.length >= _maxEntries || _bytes + bytes > _maxBytes) {
      final first = _held.keys.first;
      _bytes -= _held.remove(first)!;
      first.removeListener(_listener);
    }
    _held[stream] = bytes;
    _bytes += bytes;
    stream.addListener(_listener);
    return null;
  }

  @override
  void didHaveMemoryPressure() => clear();

  void clear() {
    for (final stream in _held.keys) {
      stream.removeListener(_listener);
    }
    _held.clear();
    _bytes = 0;
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settings.dispose();
    clear();
  }
}

/// A new mount checks the file even when a preview at this path is still live.
class ReaderPreviewRevision extends StatefulWidget {
  const ReaderPreviewRevision({super.key, required this.path, required this.builder});

  final String path;
  final Widget Function(String? revision) builder;

  @override
  State<ReaderPreviewRevision> createState() => _ReaderPreviewRevisionState();
}

class _ReaderPreviewRevisionState extends State<ReaderPreviewRevision> {
  late final stamp = tryReadReaderPageFileStamp(File(widget.path));

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: stamp,
      builder: (_, snapshot) => snapshot.connectionState == ConnectionState.done
          ? widget.builder(snapshot.data?.revision)
          : const SizedBox.shrink(),
    );
  }
}
