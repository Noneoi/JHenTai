import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:extended_image/extended_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../../../model/gallery_image.dart';
import '../../../../network/online_reader_image.dart';
import '../../../../service/macos_reader_page_files.dart';
import '../../../../service/macos_reader_super_resolution.dart';
import '../../../../service/super_resolution_service.dart';
import '../../../../setting/read_setting.dart';
import 'reader_original_pages.dart';

class ReaderUpscaleScope extends InheritedWidget {
  const ReaderUpscaleScope({super.key, required this.session, required super.child});

  final ReaderUpscaleSession? session;

  @override
  bool updateShouldNotify(ReaderUpscaleScope oldWidget) => session != oldWidget.session;
}

/// Offers only decoded, mounted originals to the native worker. The reader's
/// own preload window determines which neighbors exist in this set.
class ReaderUpscaleSession {
  ReaderUpscaleSession(this.widthLimit, this.visiblePages, this.originals, {required bool showing}) : _showing = showing {
    visiblePages.addListener(_schedule);
    _offlineBusy.addListener(_offlineChanged);
  }

  final int widthLimit;
  final ValueListenable<List<int>> visiblePages;
  final ReaderOriginalPages originals;
  final _pages = <_UpscalePageState>{};
  final _offlineBusy = superResolutionService.busy;
  _UpscalePageState? _active;
  ReaderUpscaleRequest? _request;
  bool _foreground = false;
  bool _scheduled = false;
  bool _closed = false;
  bool _showing;

  void _offlineChanged() {
    if (_offlineBusy.value) {
      _cancel();
    } else {
      _schedule();
    }
  }

  set showing(bool value) {
    _showing = value;
    if (!value) {
      _cancel();
    }
    _schedule();
  }

  void _attach(_UpscalePageState page) {
    _pages.add(page);
    _schedule();
  }

  void _detach(_UpscalePageState page) {
    _pages.remove(page);
    if (page == _active) {
      _cancel();
    }
    _schedule();
  }

  void _cancel() {
    _active = null;
    final request = _request;
    _request = null;
    request?.cancel().ignore();
  }

  // Batch mounts and unmounts from one layout pass before choosing a page.
  void _schedule() {
    if (_closed || _scheduled) {
      return;
    }
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (!_closed) {
        _advance();
      }
    });
  }

  void _advance() {
    final visible = visiblePages.value;
    if (!_showing || visible.isEmpty || _offlineBusy.value) {
      _cancel();
      return;
    }
    final active = _active;
    final current = active != null && active.widget.isCurrent() ? active : null;
    if (current != null && visible.contains(current.widget.index)) {
      if (!_foreground) {
        _foreground = true;
        _request!.promote().ignore();
      }
      return;
    }
    _UpscalePageState? next;
    int? nearest;
    for (final page in _pages) {
      if (page._finished || !page.widget.isCurrent()) {
        continue;
      }
      final distance = visible.map((index) => (index - page.widget.index).abs()).reduce(min);
      if (nearest == null || distance < nearest) {
        nearest = distance;
        next = page;
      }
    }

    if (current != null && nearest != 0) {
      // Keep the neighbor's work until a visible original becomes ready.
      return;
    }
    _cancel();
    if (next == null) {
      return;
    }
    final page = _active = next;
    _foreground = nearest == 0;
    final original = page.widget.page;
    final request = _request = MacosReaderSuperResolution.request(
      original.file,
      revision: original.revision,
      widthLimit: widthLimit,
      foreground: _foreground,
    );
    request.result.then((result) async {
      if (_request != request) return;
      final file = result.file != null && await original.isFileCurrent() ? result.file : null;
      if (_request != request) {
        return;
      }
      _active = null;
      _request = null;
      if (_showing && page.mounted && page.widget.isCurrent()) {
        page._finish(file);
      }
      _schedule();
    });
  }

  void dispose() {
    _closed = true;
    _cancel();
    visiblePages.removeListener(_schedule);
    _offlineBusy.removeListener(_offlineChanged);
    _pages.clear();
  }
}

/// Replaces the fitted pixels only. The original provider, its reload owner,
/// viewport geometry and the surrounding zoom/scroll widgets stay mounted.
class ReaderUpscaleImage extends StatelessWidget {
  const ReaderUpscaleImage({
    super.key, required this.index, required this.source, required this.decoded,
    this.load, required this.original, required this.display,
  });

  final int index;
  final GalleryImage source;
  final ReaderDecodedFile decoded;
  final OnlineReaderImageLoad? load;
  final ExtendedRawImage original;
  final Widget Function(RawImage? enhanced) display;

  @override
  Widget build(BuildContext context) {
    final session = context.dependOnInheritedWidgetOfExactType<ReaderUpscaleScope>()?.session;
    final pixels = original.image;
    if (session == null || pixels == null) {
      return display(null);
    }
    // A decoded frame can be downsampled or rotated. Only skip a wide frame
    // here if both axes are over the limit. ImageIO checks the encoded width.
    final shortSide = min(pixels.width, pixels.height);
    if (shortSide >= session.widthLimit || max(pixels.width, pixels.height) >= 4 * shortSide) {
      return display(null);
    }

    final page = session.originals.fromDecoded(index, source, decoded);
    if (page == null) {
      return display(null);
    }
    return _UpscalePage(
      key: ValueKey((session, page.identity, load)),
      session: session,
      page: page,
      isCurrent: () => page.isCurrent && (load == null || load!.decodedFile == decoded),
      original: original,
      display: display,
    );
  }
}

class _UpscalePage extends StatefulWidget {
  const _UpscalePage(
      {super.key, required this.session, required this.page, required this.isCurrent, required this.original, required this.display});

  final ReaderUpscaleSession session;
  final ReaderOriginalPage page;
  int get index => page.index;
  final bool Function() isCurrent;
  final ExtendedRawImage original;
  final Widget Function(RawImage? enhanced) display;

  @override
  State<_UpscalePage> createState() => _UpscalePageState();
}

class _UpscalePageState extends State<_UpscalePage> {
  bool _finished = false;
  File? _output;
  Future<bool>? _visibleRevision;

  @override
  void initState() {
    super.initState();
    widget.session._attach(this);
  }

  void _finish(File? file) {
    _finished = true;
    if (file != null) {
      setState(() => _output = file);
    }
  }

  @override
  Widget build(BuildContext context) {
    final original = widget.original;
    final file = _output;
    if (file == null) {
      return widget.display(null);
    }
    return ValueListenableBuilder<List<int>>(
      valueListenable: widget.session.visiblePages,
      builder: (context, visible, child) {
        if (!visible.contains(widget.index) || !widget.isCurrent()) {
          _visibleRevision = null;
          return widget.display(null);
        }
        return Image(
          image: ExtendedResizeImage.resizeIfNeeded(
            provider: ExtendedFileImageProvider(file),
            maxBytes: readSetting.enableMaxImageKilobyte.value ? readSetting.maxImageKilobyte.value * 1024 : null,
          ),
          width: original.width,
          height: original.height,
          fit: original.fit,
          color: original.color,
          colorBlendMode: original.colorBlendMode,
          filterQuality: original.filterQuality,
          excludeFromSemantics: true,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (frame == null || child is! RawImage) return widget.display(null);
            // A prefetched output may have waited off-screen since completion.
            return FutureBuilder<bool>(
              future: _visibleRevision ??= widget.page.isFileCurrent(),
              builder: (context, checked) => widget.display(checked.data == true && widget.isCurrent() ? child : null),
            );
          },
          errorBuilder: (context, error, stack) => widget.display(null),
        );
      },
    );
  }

  @override
  void dispose() {
    widget.session._detach(this);
    super.dispose();
  }
}
