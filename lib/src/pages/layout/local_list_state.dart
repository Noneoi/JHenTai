import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../utils/route_util.dart';
import 'home_tab_scope.dart';
import 'macos_page_scroll.dart';

/// The desktop list stays mounted beside details. A standalone list resumes
/// when its covering route is popped. Read once on either kind of activation.
abstract class LocalListState<T extends StatefulWidget> extends State<T> {
  LocalListState(this._routeName, this._changes);

  final String _routeName;
  final Listenable _changes;
  final _scroll = ScrollController();
  ValueListenable<String?>? _tab;
  bool _current = false;
  bool _active = false;

  bool get isHomeTab => _tab != null;
  bool get isActive => _active;
  bool get isVisible => _active && isRouteVisible(ModalRoute.of(context)!);

  void reload();

  Widget buildList({required int itemCount, required IndexedWidgetBuilder itemBuilder}) => MacosPageScroll(
        route: _routeName,
        controller: _scroll,
        child: ListView.builder(controller: _scroll, itemCount: itemCount, itemBuilder: itemBuilder),
      );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current = ModalRoute.isCurrentOf(context) == true;
    final tab = HomeTabScope.of(context);
    if (tab != _tab) {
      _tab?.removeListener(_updateVisibility);
      _tab = tab?..addListener(_updateVisibility);
    }
    _updateVisibility();
  }

  void _updateVisibility() {
    final active = _current && (!isHomeTab || _tab!.value == _routeName);
    if (active == _active) {
      return;
    }
    _active = active;
    if (active) {
      _changes.addListener(reload);
      reload();
    } else {
      _changes.removeListener(reload);
    }
  }

  @override
  void dispose() {
    _tab?.removeListener(_updateVisibility);
    _changes.removeListener(reload);
    _scroll.dispose();
    super.dispose();
  }
}
