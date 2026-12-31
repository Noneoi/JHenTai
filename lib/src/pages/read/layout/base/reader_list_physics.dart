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

ScrollPhysics readerListPhysics(ReadPageState state, {bool Function(int)? onlineWindow}) {
  if (UIConfig.isMacOS) {
    final mode = state.readPageInfo.mode;
    if (mode == ReadMode.local && readSetting.preloadDistanceLocal.value <= _minimumCacheViewports) {
      return _ReaderListPhysics(state.visibleImageIndices);
    }
    // The layout retains two screens, but short online windows have fewer
    // bodies ready before scrolling. Let the active list verify each owner.
    if (mode == ReadMode.online && onlineWindow != null && readSetting.preloadDistance.value < _minimumCacheViewports) {
      return _ReaderListPhysics(state.visibleImageIndices, onlineWindow: onlineWindow);
    }
  }
  return const ClampingScrollPhysics();
}

class _ReaderListPhysics extends ClampingScrollPhysics {
  const _ReaderListPhysics(this.visiblePages, {this.onlineWindow, super.parent});

  final ValueListenable<List<int>> visiblePages;
  final bool Function(int)? onlineWindow;

  @override
  _ReaderListPhysics applyTo(ScrollPhysics? ancestor) => _ReaderListPhysics(visiblePages, onlineWindow: onlineWindow, parent: buildParent(ancestor));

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
    // Increasing offsets advance page indices even in a reversed strip.
    final next = velocity > 0 ? visible.last + 1 : visible.first - 1;
    if (index != next && !visible.contains(index)) {
      return true;
    }
    if (onlineWindow case final allowed?) {
      // A long jump may temporarily paint two disjoint strips. A neighbor
      // must also belong to the actual preload window (empty at distance 0).
      return visible.last - visible.first + 1 != visible.length || !allowed(index);
    }
    return index == next && readSetting.preloadDistanceLocal.value == 0;
  }
}
