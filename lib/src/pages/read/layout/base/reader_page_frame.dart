import 'dart:math' as math;

import 'package:extended_image/extended_image.dart';
import 'package:flutter/widgets.dart';

import 'reader_viewport.dart';

/// Only large static frames need a mipmap when reduced by at least 2:1.
/// Use the decoded dimensions, including any decoder memory limit.
class ReaderPageFrame extends StatefulWidget {
  const ReaderPageFrame._({required this.source, required this.paintFrame});

  final Size source;
  final Widget Function(FilterQuality quality) paintFrame;

  static Widget display(ExtendedRawImage original, {required bool singleFrame, RawImage? enhanced}) {
    final pixels = enhanced?.image ?? original.image!;
    final source = Size(pixels.width.toDouble(), pixels.height.toDouble());
    final Widget frame = enhanced ?? original;
    if ((!singleFrame && enhanced == null) || source.longestSide < 1024) {
      return DecodedReaderImage(child: frame);
    }
    return ReaderPageFrame._(
      source: source,
      paintFrame: (quality) {
        if (quality == FilterQuality.low) {
          return frame;
        }
        if (enhanced != null) {
          return RawImage(
            image: pixels, width: enhanced.width, height: enhanced.height, scale: enhanced.scale,
            fit: enhanced.fit, color: enhanced.color, colorBlendMode: enhanced.colorBlendMode,
            invertColors: enhanced.invertColors, filterQuality: quality,
          );
        }
        return ExtendedRawImage(
          image: pixels, width: original.width, height: original.height, scale: original.scale,
          fit: original.fit, color: original.color, colorBlendMode: original.colorBlendMode, filterQuality: quality,
        );
      },
    );
  }

  @override
  State<ReaderPageFrame> createState() => _ReaderPageFrameState();
}

class _ReaderPageFrameState extends State<ReaderPageFrame> {
  FilterQuality _quality = FilterQuality.low;
  double _dpr = 1;

  // The viewport already measures the composed page. Its transformed bounds
  // include pinch/scroll zoom, window fitting and both pages of a spread.
  void _observe(Size size) {
    final scale = math.min(size.width / widget.source.width, size.height / widget.source.height) * _dpr;
    final quality = scale > 0 && scale <= 0.5 ? FilterQuality.medium : FilterQuality.low;
    if (quality != _quality) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && quality != _quality) {
          setState(() => _quality = quality);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    _dpr = MediaQuery.devicePixelRatioOf(context);
    return DecodedReaderImage(onDisplaySize: _observe, child: widget.paintFrame(_quality));
  }
}
