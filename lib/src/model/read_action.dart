import 'package:flutter/painting.dart' show AxisDirection;

enum ReadAction {
  toNext,
  toPrev,
  toLeft,
  toRight,
  back,
  toggleMenu,
  toggleFirstPageAlone,
  toggleFullScreen,
  reloadCurrentOnlinePage,
  panUp(AxisDirection.up),
  panDown(AxisDirection.down),
  panLeft(AxisDirection.left),
  panRight(AxisDirection.right);

  const ReadAction([this.panDirection]);
  final AxisDirection? panDirection;

  bool get turnsPage => this == toNext || this == toPrev || this == toLeft || this == toRight;

  bool sharesBindingWith(ReadAction other) => (turnsPage && other.panDirection != null) || (panDirection != null && other.turnsPage);
}
