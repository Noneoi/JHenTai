import 'package:flutter/widgets.dart';

import '../../../../model/gallery_image.dart';
import '../../../../network/online_reader_image.dart';
import '../../read_page_logic.dart';

/// Each mounted original page owns one transfer, even when a layout builds the
/// same page in two viewports during a jump. The provider shares its bytes.
class OnlineReaderBody extends StatefulWidget {
  const OnlineReaderBody({super.key, required this.reader, required this.index, required this.image, required this.builder});

  final ReadPageLogic reader;
  final int index;
  final GalleryImage image;
  final Widget Function(OnlineReaderImageLoad) builder;

  @override
  State<OnlineReaderBody> createState() => _OnlineReaderBodyState();
}

class _OnlineReaderBodyState extends State<OnlineReaderBody> {
  late OnlineReaderImageLoad load = widget.reader.attachOnlineBody(widget.index, widget.image);

  @override
  Widget build(BuildContext context) {
    if (load.isCancelled &&
        (widget.reader.isOnlinePageVisible(widget.index) || (load.isDeferred && widget.reader.allowOnlinePreload(widget.index))) &&
        identical(widget.reader.state.images[widget.index], widget.image)) {
      widget.reader.detachOnlineBody(widget.index, load);
      load = widget.reader.attachOnlineBody(widget.index, widget.image);
    }
    return widget.builder(load);
  }

  @override
  void dispose() {
    widget.reader.detachOnlineBody(widget.index, load);
    super.dispose();
  }
}

/// A strip preview has its own lifetime and never owns the original's GET.
class OnlineReaderPreview extends StatefulWidget {
  const OnlineReaderPreview({super.key, required this.reader, required this.index, required this.builder});

  final ReadPageLogic reader;
  final int index;
  final Widget Function(OnlineReaderImageLoad) builder;

  @override
  State<OnlineReaderPreview> createState() => _OnlineReaderPreviewState();
}

class _OnlineReaderPreviewState extends State<OnlineReaderPreview> {
  late OnlineReaderImageLoad load = widget.reader.attachOnlinePreview(widget.index);

  @override
  Widget build(BuildContext context) {
    if (load.isCancelled) {
      widget.reader.detachOnlinePreview(load);
      load = widget.reader.attachOnlinePreview(widget.index);
    }
    return widget.builder(load);
  }

  @override
  void dispose() {
    widget.reader.detachOnlinePreview(load);
    super.dispose();
  }
}
