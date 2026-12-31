import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:photo_view/photo_view.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../../../model/read_page_info.dart';
import '../../../../setting/read_setting.dart';
import 'base_layout_logic.dart';
import 'reader_list_physics.dart';

class ListLayoutState {
  final photoViewController = PhotoViewController();
  final itemPositionsListener = ItemPositionsListener.create();
  final itemScrollController = ItemScrollController();
  final scrollOffsetController = ScrollOffsetController();
}

mixin ListLayoutLogicMixin on BaseLayoutLogic {
  late final state = ListLayoutState();
  ScrollOffsetController get scrollOffsetController => state.scrollOffsetController;
  bool handlesDirection(ReadDirection direction);

  bool get _active => !isClosed && !readPageLogic.isClosed && handlesDirection(readPageLogic.effectiveReadDirection);

  Future<void>? _autoScroll;
  bool get _running => autoModeTimer != null || _autoScroll != null;
  VoidCallback? _removeModeListener;
  VoidCallback? _removeLayoutListener;

  @override
  void onInit() {
    super.onInit();
    if (readPageState.readPageInfo.mode == ReadMode.online) {
      state.itemPositionsListener.itemPositions.addListener(_syncPreload);
    }
    // A new automatic session can belong to another layout in this reader.
    _removeModeListener = readPageLogic.addListenerId(readPageLogic.autoModeId, closeAutoMode);
    _removeLayoutListener = readPageLogic.addListenerId(readPageLogic.layoutId, () {
      if (_running && !_active) {
        _finishAutoMode();
      }
    });
  }

  void _syncPreload() {
    if (_active && readSetting.preloadDistance.value > 0) {
      readPageLogic.syncOnlinePreload();
    }
  }

  ScrollPhysics get listPhysics => readerListPhysics(readPageState, onlineWindow: (index) {
        if (!_active || readPageLogic.isSliderJump || !readPageLogic.isOnlineBodyInWindow(index)) {
          return false;
        }
        // Magnification can crop the list's nominally visible cells.
        return readPageLogic.isOnlinePageVisible(index) || (state.photoViewController.scale ?? 1) <= 1;
      });

  Set<int> onlinePreloadWindow(int screens) {
    final position = _position;
    return position == null ? const {} : readPageLogic.readerViewport.listPreloadWindow(position, screens);
  }

  @override
  void onClose() {
    state.itemPositionsListener.itemPositions.removeListener(_syncPreload);
    _removeModeListener?.call();
    _removeLayoutListener?.call();
    if (_running) {
      _finishAutoMode();
    }
    state.photoViewController.dispose();
    super.onClose();
  }

  ScrollPosition? get _position {
    if (readPageLogic.isClosed || !state.itemScrollController.isAttached) {
      return null;
    }
    final position = scrollOffsetController.position;
    return position.haveDimensions && position.viewportDimension > 0 ? position : null;
  }

  List<ItemPosition> getCurrentVisibleItems() {
    if (!_active || !state.itemScrollController.isAttached) {
      return const [];
    }
    return readPageLogic.filterAndSortItems(state.itemPositionsListener.itemPositions.value);
  }

  // A turn uses the same visible originals for its boundary, mode and target.
  ({ScrollPosition position, List<ItemPosition> items, bool atBoundary})? _view(bool next) {
    final items = getCurrentVisibleItems();
    final position = _position;
    final count = readPageState.readPageInfo.pageCount;
    if (position == null || count == 0 || items.isEmpty) {
      return null;
    }
    final atBoundary = next ? items.last.index == count - 1 && position.extentAfter <= 1 : items.first.index == 0 && position.extentBefore <= 1;
    return (position: position, items: items, atBoundary: atBoundary);
  }

  bool isAtBoundary(bool next) => _view(next)?.atBoundary ?? false;

  // Unlike a pointer down, a relative scroll doesn't stop an incoming
  // indexed list. Cancel that transition at the visible original's offset.
  void stopSliderTransition() {
    final position = _position;
    if (position == null || readPageState.readPageInfo.mode != ReadMode.online) {
      return;
    }
    for (final index in readPageState.visibleImageIndices.value) {
      final offset = readPageLogic.readerViewport.listOffset(index, position);
      if (offset != null) {
        final pixels = position.pixels - offset;
        state.itemScrollController.jumpTo(index: index);
        scrollOffsetController.position.jumpTo(pixels);
        return;
      }
    }
  }

  void onWheelScroll(bool next) {
    readPageLogic.followReaderScroll();
    if (isAtBoundary(next)) {
      readPageLogic.handleTurnPageBeyondBoundary(next);
    }
  }

  @override
  void toLeft() => _turn(readPageLogic.isInRight2LeftDirection);

  @override
  void toRight() => _turn(!readPageLogic.isInRight2LeftDirection);

  @override
  void toPrev() => _turn(false);

  @override
  void toNext() => _turn(true);

  double screenDistance(ScrollPosition position) => position.viewportDimension;

  int nextImage(List<ItemPosition> items);

  void _turn(bool next, {bool automatic = false}) {
    final view = _view(next);
    if (view == null || view.atBoundary) {
      if (automatic) {
        _finishAutoMode();
      } else if (view != null) {
        readPageLogic.handleTurnPageBeyondBoundary(next);
      }
      return;
    }

    final mode = readSetting.turnPageMode.value;
    final first = view.items.first;
    final finishLastImage = automatic && first.index == readPageState.readPageInfo.pageCount - 1;
    if (mode == TurnPageMode.screen || (mode == TurnPageMode.adaptive && view.items.length == 1) || finishLastImage) {
      readPageLogic.followReaderScroll();
      final distance = screenDistance(view.position);
      scrollOffsetController.animateScroll(
        offset: next ? distance : -distance,
        duration: readSetting.enablePageTurnAnime.value ? _animated : _instant,
      );
      return;
    }

    final target = next ? nextImage(view.items) : first.index - (first.itemLeadingEdge < 0 ? 0 : 1);
    toImageIndex(target.clamp(0, readPageState.readPageInfo.pageCount - 1));
  }

  static const _instant = Duration(milliseconds: 1);
  static const _animated = Duration(milliseconds: 200);

  Future<void>? _scrollTo(int index, Duration duration) {
    final position = _position;
    if (!_active || index < 0 || index >= readPageState.readPageInfo.pageCount || position == null) {
      return null;
    }
    final time = duration > Duration.zero ? duration : _instant;
    final visible = readPageState.visibleImageIndices.value;
    final online = readPageState.readPageInfo.mode == ReadMode.online;
    if (!online && visible.isNotEmpty && time == _instant && !visible.contains(index)) {
      // File pages can replace several cached placeholders at once. Keep
      // the requested page at the origin as the preceding pages change size.
      state.itemScrollController.jumpTo(index: index);
      return Future.value();
    }
    // A nearby slider target can still have the placeholder's published
    // offset after decoding. Measure the mounted original before animating.
    if ((!online || readPageLogic.isSliderJump) && visible.isNotEmpty && !position.isScrollingNotifier.value) {
      final target = readPageLogic.readerViewport.listOffset(index, position);
      if (target != null) {
        return position.animateTo(target.clamp(position.minScrollExtent, position.maxScrollExtent), duration: time, curve: Curves.linear);
      }
    }
    // Distant online jumps must keep both request owners through the transition.
    return state.itemScrollController.scrollTo(index: index, duration: time);
  }

  @override
  Future<void>? jump2ImageIndex(int imageIndex) {
    final done = _scrollTo(imageIndex, _instant);
    if (done != null) {
      super.jump2ImageIndex(imageIndex);
    }
    return done;
  }

  @override
  void scroll2ImageIndex(int imageIndex, [Duration? duration]) {
    if (_scrollTo(imageIndex, duration ?? _animated) != null) {
      super.scroll2ImageIndex(imageIndex, duration);
    }
  }

  @override
  void enterAutoMode() {
    if (!_active) {
      return;
    }
    closeAutoMode();
    readPageLogic.toggleMenu();
    final view = _view(true);
    final interval = readSetting.autoModeInterval.value * 1000;
    if (view == null || view.atBoundary || !interval.isFinite || interval <= 0) {
      return _finishAutoMode();
    }
    if (readSetting.autoModeStyle.value == AutoModeStyle.turnPage) {
      autoModeTimer = Timer.periodic(Duration(milliseconds: max(1, interval.toInt())), (_) => _turn(true, automatic: true));
      return;
    }

    // The final original may still extend beyond the viewport.
    final info = readPageState.readPageInfo;
    final remaining = max(1, info.pageCount - info.currentImageIndex - 1);
    final done = scrollOffsetController.scrollToEnd(duration: Duration(milliseconds: max(1, (remaining * interval).toInt())));
    _autoScroll = done;
    done.then((_) {
      if (identical(_autoScroll, done)) {
        _autoScroll = null;
        _finishAutoMode();
      }
    });
  }

  void _finishAutoMode() {
    closeAutoMode();
    if (!readPageLogic.isClosed && readPageState.autoMode) {
      // The next layout may not yet be mounted. Stop only the controller that started this session.
      readPageState.autoMode = false;
      readPageLogic.update([readPageLogic.autoModeId]);
    }
  }

  @override
  void closeAutoMode() {
    super.closeAutoMode();
    autoModeTimer = null;
    if (_autoScroll != null) {
      _autoScroll = null;
      final position = _position;
      position?.jumpTo(position.pixels);
    }
  }
}
