import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../../../../model/gallery_image.dart';
import '../../../../network/online_reader_image.dart';
import '../../read_page_logic.dart';
import 'reader_original_pages.dart';

typedef ReaderMarginCrop = ({Rect bounds, Size original, Object streamKey});

/// Only still-visible, decoded pages wait here. Run a single native inspection
/// at a time, dropping pending pages immediately when the viewport moves on.
class ReaderMarginQueue {
  final _waiting = <Future<void> Function()>{};
  bool _running = false;

  void remove(Future<void> Function() page) => _waiting.remove(page);

  Future<void> add(Future<void> Function() page) async {
    _waiting.add(page);
    if (_running) {
      return;
    }
    _running = true;
    try {
      while (_waiting.isNotEmpty) {
        final next = _waiting.first;
        _waiting.remove(next);
        await next();
      }
    } finally {
      _running = false;
    }
  }
}

class ReaderPageMargins extends StatefulWidget {
  const ReaderPageMargins({
    super.key,
    required this.reader,
    required this.index,
    required this.source,
    required this.sourcePath,
    required this.enabled,
    this.load,
    required this.builder,
  });

  final ReadPageLogic reader;
  final int index;
  final GalleryImage source;
  final String? sourcePath;
  final bool enabled;
  final OnlineReaderImageLoad? load;
  final Widget Function(ReaderMarginCrop? crop, void Function(Object?, Size)? decoded) builder;

  @override
  State<ReaderPageMargins> createState() => _ReaderPageMarginsState();
}

class _ReaderPageMarginsState extends State<ReaderPageMargins> {
  Object? _stream;
  Size _decodedSize = Size.zero;
  File? _cacheFile;
  ReaderOriginalPage? _page;
  ReaderMarginCrop? _crop;
  Timer? _dwell;
  int _generation = 0;
  bool _offered = false;
  bool _checked = false;

  @override
  void initState() {
    super.initState();
    if (widget.enabled) {
      widget.reader.state.visibleImageIndices.addListener(_visibilityChanged);
    }
  }

  @override
  void didUpdateWidget(ReaderPageMargins old) {
    super.didUpdateWidget(old);
    if (old.enabled != widget.enabled || old.reader != widget.reader) {
      if (old.enabled) {
        old.reader.state.visibleImageIndices.removeListener(_visibilityChanged);
      }
      if (widget.enabled) {
        widget.reader.state.visibleImageIndices.addListener(_visibilityChanged);
      }
    }
    if (old.enabled != widget.enabled ||
        old.reader != widget.reader ||
        old.index != widget.index ||
        old.source != widget.source ||
        old.sourcePath != widget.sourcePath ||
        old.load != widget.load) {
      _reset(old.reader);
    }
  }

  void _cancelPending(ReadPageLogic reader) {
    ++_generation;
    _dwell?.cancel();
    _dwell = null;
    if (_offered) {
      reader.marginQueue.remove(_detect);
    }
    _offered = false;
  }

  void _reset(ReadPageLogic reader) {
    _cancelPending(reader);
    _stream = null;
    _page = null;
    _crop = null;
    _checked = false;
  }

  void _decoded(Object? streamKey, Size size) {
    final file = widget.load?.decodedCacheFile;
    if (identical(_stream, streamKey) && identical(_cacheFile, file)) {
      return;
    }
    if (_crop != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {});
        }
      });
    }
    _reset(widget.reader);
    _stream = streamKey;
    _decodedSize = size;
    _cacheFile = file;
    _visibilityChanged();
  }

  bool get _eligible =>
      widget.enabled &&
      _stream != null &&
      !widget.reader.isClosed &&
      identical(widget.reader.state.images.elementAtOrNull(widget.index), widget.source) &&
      (widget.load == null || (_cacheFile != null && identical(widget.load!.decodedCacheFile, _cacheFile) && widget.load!.hasSingleFrame));

  void _visibilityChanged() {
    if (!_eligible || !widget.reader.state.visibleImageIndices.value.contains(widget.index)) {
      _cancelPending(widget.reader);
      return;
    }
    if (_checked || _offered || _dwell != null) {
      return;
    }
    _dwell = Timer(const Duration(milliseconds: 120), () {
      _dwell = null;
      _offered = true;
      unawaited(widget.reader.marginQueue.add(_detect));
    });
  }

  Future<void> _detect() async {
    final generation = _generation;
    bool cancelled() => !mounted || generation != _generation || !_eligible;
    if (cancelled()) {
      return;
    }
    final originals = widget.reader.originalPages;
    final page = (await originals.inspect(widget.index)).page;
    if (cancelled()) {
      return;
    }
    if (page == null || !page.isCurrent) {
      _checked = true;
      return;
    }
    final result = await originals.detectWhiteMargins(page, isCancelled: cancelled);
    if (cancelled() || !page.isCurrent) {
      return;
    }
    _checked = true;
    final bounds = result.bounds;
    final width = result.pixelWidth;
    final height = result.pixelHeight;
    if (result.status != ReaderPageCropStatus.cropped ||
        bounds == null ||
        width == null ||
        height == null ||
        bounds.isEmpty ||
        bounds.left < 0 ||
        bounds.top < 0 ||
        bounds.right > 1 ||
        bounds.bottom > 1) {
      return;
    }
    // Decoder memory limits may round a scaled axis. A differently oriented
    // or independently prepared offline enhancement must keep its own framing.
    if ((_decodedSize.width * height - _decodedSize.height * width).abs() > width + height) {
      return;
    }
    setState(() {
      _page = page;
      _crop = (bounds: bounds, original: Size(width.toDouble(), height.toDouble()), streamKey: _stream!);
    });
  }

  @override
  Widget build(BuildContext context) {
    return widget.builder(_crop != null && _eligible && _page!.isCurrent ? _crop : null, widget.enabled ? _decoded : null);
  }

  @override
  void dispose() {
    if (widget.enabled) {
      widget.reader.state.visibleImageIndices.removeListener(_visibilityChanged);
    }
    _cancelPending(widget.reader);
    super.dispose();
  }
}
