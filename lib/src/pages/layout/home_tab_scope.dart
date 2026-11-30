import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Embedded home tabs stay mounted when hidden. A route pushed over home has its own lifetime.
class HomeTabScope extends InheritedWidget {
  const HomeTabScope({super.key, required this.selectedRoute, required super.child});

  final ValueListenable<String?> selectedRoute;

  static ValueListenable<String?>? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<HomeTabScope>()?.selectedRoute;

  @override
  bool updateShouldNotify(HomeTabScope oldWidget) => selectedRoute != oldWidget.selectedRoute;
}
