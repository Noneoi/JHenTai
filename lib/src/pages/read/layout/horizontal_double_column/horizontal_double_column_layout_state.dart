import 'dart:async';

import 'package:flutter/cupertino.dart';

class HorizontalDoubleColumnLayoutState {
  late PageController pageController;
  int pageCount = 0;
  List<bool> isSpreadPage = const [];
  final Completer<void> isSpreadPageCompleter = Completer();
}
