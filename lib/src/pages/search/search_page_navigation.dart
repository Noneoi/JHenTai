import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../utils/route_util.dart';
import '../layout/home_tab_scope.dart';
import 'mixin/search_page_logic_mixin.dart';
import 'mixin/search_page_state_mixin.dart';

bool isSearchPageVisible(BuildContext context, SearchPageLogicMixin logic) {
  final tab = HomeTabScope.of(context);
  final route = ModalRoute.of(context);
  return !logic.isClosed && (tab == null || tab.value == logic.state.route) && (route == null || isRouteVisible(route));
}

/// Evaluated when opening the menu, using the visible row of this search pane.
List<PopupMenuEntry<VoidCallback>> adjacentSearchPageItems(BuildContext context, SearchPageLogicMixin logic) {
  if (!logic.isGalleryQuery || !logic.state.hasSearched || logic.state.bodyType != SearchPageBodyType.galleries) {
    return [];
  }
  final anchor = logic.visiblePageAnchor;
  return [
    for (final forward in [false, true])
      PopupMenuItem<VoidCallback>(
        key: ValueKey(forward ? 'search-next-page' : 'search-previous-page'),
        enabled: logic.canMoveSearchPage(anchor, forward: forward),
        value: anchor == null ? null : () => _move(context, logic, anchor, forward),
        child: Text((forward ? 'nextSearchPage' : 'previousSearchPage').tr),
      ),
    const PopupMenuDivider(),
  ];
}

Future<void> _move(BuildContext context, SearchPageLogicMixin logic, SearchPageAnchor anchor, bool forward) async {
  if (!context.mounted || !isSearchPageVisible(context, logic)) {
    return;
  }
  final route = ModalRoute.of(context);
  final tab = HomeTabScope.of(context);
  var departed = false;
  void tabChanged() {
    if (tab?.value != logic.state.route) {
      departed = true;
    }
  }

  tab?.addListener(tabChanged);
  final unwatch = route == null
      ? null
      : RouteDepartureObserver.watchPageVisibility(route, (visible) {
          if (!visible) {
            departed = true;
          }
        });
  try {
    await logic.moveSearchPage(anchor,
        forward: forward,
        isActive: () => !departed && context.mounted && logic.state.bodyType == SearchPageBodyType.galleries && !logic.state.searchFieldFocusNode.hasFocus);
  } finally {
    unwatch?.call();
    tab?.removeListener(tabChanged);
  }
}
