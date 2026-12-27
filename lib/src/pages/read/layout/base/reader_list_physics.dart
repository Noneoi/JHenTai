import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../../../config/ui_config.dart';
import '../../../../model/read_page_info.dart';
import '../../../../setting/read_setting.dart';
import '../../read_page_state.dart';
import 'reader_viewport.dart';

// ScrollablePositionedList keeps at least two viewports on either side.
// Use that count as the cutoff for short preferences (expressed in screen heights).
const _minimumCacheViewports = 2;

ScrollPhysics readerListPhysics(ReadPageState state) {
  if (!UIConfig.isMacOS || state.readPageInfo.mode != ReadMode.local || readSetting.preloadDistanceLocal.value > _minimumCacheViewports) {
    return const ClampingScrollPhysics();
  }
  return _LocalReaderListPhysics(state.visibleImageIndices);
}

class _LocalReaderListPhysics extends ClampingScrollPhysics {
  const _LocalReaderListPhysics(this.visiblePages, {super.parent});

  final ValueListenable<List<int>> visiblePages;

  @override
  _LocalReaderListPhysics applyTo(ScrollPhysics? ancestor) => _LocalReaderListPhysics(visiblePages, parent: buildParent(ancestor));

  @override
  bool recommendDeferredLoading(double velocity, ScrollMetrics metrics, BuildContext context) {
    if (!super.recommendDeferredLoading(velocity, metrics, context)) {
      return false;
    }

    // Stay below the two-viewport, 200 ms jump where two lists can cross-fade.
    const maxViewportsPerSecond = 8;
    if (!metrics.hasViewportDimension || velocity.abs() > metrics.viewportDimension * maxViewportsPerSecond) {
      return true;
    }

    // A driven scroll can report a lower velocity on its last tick. Limit the
    // exception to Flutter's threshold scaled by the visible and forward spans.
    if (super.recommendDeferredLoading(velocity / (1 + _minimumCacheViewports), metrics, context)) {
      return true;
    }

    // ScrollAwareImageProvider retries misses every frame. Use the last painted
    // originals (including placeholders), without extending the list's cache.
    final visible = visiblePages.value;
    final index = context.findAncestorWidgetOfExactType<ReaderPageRegion>()?.index;
    if (visible.isEmpty || index == null) {
      return true;
    }
    if (visible.contains(index)) {
      return false;
    }

    // Increasing offsets advance page indices even in a reversed strip.
    final next = velocity > 0 ? visible.last + 1 : visible.first - 1;
    return index != next || readSetting.preloadDistanceLocal.value == 0;
  }
}
