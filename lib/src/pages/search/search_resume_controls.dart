import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:get/get.dart';

import '../../model/active_search_filter.dart';
import '../../model/gallery.dart';
import '../../model/search_config.dart';
import '../../model/search_resume_position.dart';
import '../../service/search_resume_service.dart';
import '../../utils/route_util.dart';
import '../../utils/search_util.dart';
import '../layout/home_tab_scope.dart';
import 'desktop/macos_search_filter_label.dart';
import 'mixin/search_page_logic_mixin.dart';
import 'mixin/search_page_state_mixin.dart';
import 'search_page_navigation.dart';

Future<void> chooseSearchPosition(BuildContext context, SearchPageLogicMixin logic) async {
  if (!logic.canSaveSearchResumePosition) {
    return;
  }
  final visible = logic.state.galleryViewport.visibleGalleries;
  final row = await showDialog<Gallery>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text('saveSearchPosition'.tr),
      children: [
        if (visible.isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text('noData'.tr)),
        for (final item in visible)
          ListTile(
            key: ValueKey('save-position-${item.gid}-${item.token}'),
            title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text('GID ${item.gid} · ${item.token}'),
            onTap: () {
              if (ModalRoute.isCurrentOf(context) == true) {
                Navigator.pop(context, item);
              }
            },
          ),
      ],
    ),
  );
  if (row == null || !context.mounted || !isSearchPageVisible(context, logic)) {
    return;
  }
  String message;
  try {
    final saved = await logic.saveSearchResumePosition(row);
    message = saved == null ? 'searchPositionChanged'.tr : 'searchPositionSaved'.trParams({'title': row.title});
  } catch (_) {
    message = 'operationFailed'.tr;
  }
  if (context.mounted && isSearchPageVisible(context, logic)) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

Future<void> showSearchPositions(BuildContext context) async {
  final position = await showDialog<SearchResumePosition>(context: context, builder: (_) => const _SearchPositionsDialog());
  if (position != null && context.mounted && isRouteVisible(ModalRoute.of(context)!)) {
    Scaffold.maybeOf(context)?.closeEndDrawer();
    openSearchResumePosition(position);
  }
}

class _SearchPositionsDialog extends StatefulWidget {
  const _SearchPositionsDialog();

  @override
  State<_SearchPositionsDialog> createState() => _SearchPositionsDialogState();
}

class _SearchPositionsDialogState extends State<_SearchPositionsDialog> {
  late Future<List<SearchResumePosition>> _positions = searchResumeService.listPositions();
  bool _removing = false;
  String? _error;

  Future<void> _remove(SearchResumePosition position) async {
    if (_removing) {
      return;
    }
    setState(() => _removing = true);
    try {
      await searchResumeService.removePosition(position);
      if (mounted) {
        _positions = searchResumeService.listPositions();
        _error = null;
      }
    } catch (_) {
      _error = 'operationFailed'.tr;
    } finally {
      if (mounted) {
        setState(() => _removing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('savedSearchPositions'.tr),
      contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      content: SizedBox(
        width: 480,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          Flexible(
              child: FutureBuilder<List<SearchResumePosition>>(
            future: _positions,
            builder: (_, snapshot) {
              if (snapshot.hasError) {
                return TextButton.icon(
                  icon: const Icon(Icons.refresh),
                  label: Text('reload'.tr),
                  onPressed: () => setState(() => _positions = searchResumeService.listPositions()),
                );
              }
              final positions = snapshot.data;
              if (positions == null || snapshot.connectionState != ConnectionState.done) {
                return const Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator());
              }
              if (positions.isEmpty) {
                return Padding(padding: const EdgeInsets.all(12), child: Text('noSavedSearchPositions'.tr));
              }
              return ListView.separated(
                shrinkWrap: true,
                itemCount: positions.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, index) => _row(positions[index]),
              );
            },
          )),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(MaterialLocalizations.of(context).closeButtonLabel))],
    );
  }

  Widget _row(SearchResumePosition position) {
    final config = position.config;
    final query = config.computeFullKeywords();
    final order = config.publishDateOrder == PublishDateOrder.oldestFirst ? 'searchOldestPublished' : 'searchNewestPublished';
    final details = [
      position.site == SearchResumeSite.eh ? 'E-Hentai' : 'ExHentai',
      order.tr,
      for (final filter in ActiveSearchFilter.fromConfig(config))
        if (filter.kind != SearchFilterKind.tag) macosSearchFilterLabel(filter, config),
      'GID ${position.gallery.gid}',
    ];
    return ListTile(
      key: ValueKey('resume-position-${position.id}'),
      title: Text(query.isEmpty ? 'gallery'.tr : query),
      subtitle: Text(details.join(' · ')),
      onTap: _removing
          ? null
          : () {
              if (ModalRoute.isCurrentOf(context) == true) {
                Navigator.pop(context, position);
              }
            },
      trailing: IconButton(
        tooltip: 'removeSearchPosition'.tr,
        icon: const Icon(Icons.bookmark_remove_outlined),
        onPressed: _removing ? null : () => _remove(position),
      ),
    );
  }
}

/// The result and its feedback stay in the originating search pane.
/// Tracks the whole search pane even before its result list exists.
class SearchResumePane extends StatefulWidget {
  const SearchResumePane({super.key, required this.logic, required this.child});
  final SearchPageLogicMixin logic;
  final Widget child;

  @override
  State<SearchResumePane> createState() => _SearchResumePaneState();
}

class _SearchResumePaneState extends State<SearchResumePane> {
  ValueListenable<String?>? _homeTab;
  ModalRoute<dynamic>? _route;
  VoidCallback? _unwatchRoute;
  bool _routeVisible = true;

  void _updateVisibility() {
    final logic = widget.logic;
    logic.setSearchResumePaneVisible(_routeVisible && (_homeTab == null || _homeTab!.value == logic.state.route));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tab = HomeTabScope.of(context);
    if (tab != _homeTab) {
      _homeTab?.removeListener(_updateVisibility);
      _homeTab = tab;
      tab?.addListener(_updateVisibility);
    }
    final route = ModalRoute.of(context);
    if (route != _route) {
      _unwatchRoute?.call();
      _route = route;
      _routeVisible = route == null;
      _unwatchRoute = route == null
          ? null
          : RouteDepartureObserver.watchPageVisibility(route, (visible) {
              _routeVisible = visible;
              _updateVisibility();
            });
    }
    _updateVisibility();
  }

  @override
  void dispose() {
    _homeTab?.removeListener(_updateVisibility);
    _unwatchRoute?.call();
    widget.logic.setSearchResumePaneVisible(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class SearchResumeResults extends StatefulWidget {
  const SearchResumeResults({super.key, required this.logic, required this.child});
  final SearchPageLogicMixin logic;
  final Widget child;

  @override
  State<SearchResumeResults> createState() => _SearchResumeResultsState();
}

class _SearchResumeResultsState extends State<SearchResumeResults> {
  SearchPageLogicMixin get logic => widget.logic;
  SearchResumeResult? _couldNotReveal;
  SearchResumeResult? _revealing;
  ValueListenable<String?>? _homeTab;
  ModalRoute<dynamic>? _route;
  VoidCallback? _unwatchRoute;

  @override
  void initState() {
    super.initState();
    logic.searchResumeResult.addListener(_scheduleReveal);
    logic.state.searchFieldFocusNode.addListener(_scheduleReveal);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tab = HomeTabScope.of(context);
    if (_homeTab != tab) {
      _homeTab?.removeListener(_scheduleReveal);
      _homeTab = tab;
      tab?.addListener(_scheduleReveal);
    }
    final route = ModalRoute.of(context);
    if (_route != route) {
      _unwatchRoute?.call();
      _route = route;
      _unwatchRoute = route == null
          ? null
          : RouteDepartureObserver.watchPageVisibility(route, (visible) {
              if (visible) {
                _scheduleReveal();
              }
            });
    }
    _scheduleReveal();
  }

  @override
  void dispose() {
    _homeTab?.removeListener(_scheduleReveal);
    _unwatchRoute?.call();
    logic.searchResumeResult.removeListener(_scheduleReveal);
    logic.state.searchFieldFocusNode.removeListener(_scheduleReveal);
    super.dispose();
  }

  void _scheduleReveal() {
    final result = logic.searchResumeResult.value;
    final gallery = result?.gallery;
    if (result == null || gallery == null || logic.state.shownResumeLocation == result || _revealing == result) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool active() {
        return mounted &&
            isSearchPageVisible(context, logic) &&
            logic.searchResumeResult.value == result &&
            logic.waitingForResumeScroll &&
            logic.state.bodyType == SearchPageBodyType.galleries &&
            !logic.state.searchFieldFocusNode.hasFocus;
      }

      if (!active() || logic.state.shownResumeLocation == result || _revealing == result) {
        return;
      }
      _revealing = result;
      final visible = await logic.state.galleryViewport.reveal(gallery, isCurrent: active);
      if (_revealing == result) {
        _revealing = null;
      }
      if (active()) {
        logic.state.shownResumeLocation = result;
        if (!visible) {
          setState(() => _couldNotReveal = result);
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SearchResumeResult?>(
      valueListenable: logic.searchResumeResult,
      child: Listener(
        onPointerSignal: (event) {
          if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
            logic.userScrolledResults(event.scrollDelta.dy > 0);
          }
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: (event) {
            if (event.depth == 0 && event is ScrollUpdateNotification && event.dragDetails != null && event.scrollDelta != null) {
              logic.userScrolledResults(event.scrollDelta! > 0);
            } else if (logic.waitingForSearchScroll &&
                event.depth == 0 &&
                ((event is UserScrollNotification && event.direction == ScrollDirection.reverse) ||
                    (event is ScrollUpdateNotification && _revealing == null && (event.scrollDelta ?? 0) > 0))) {
              logic.startResultScroll();
            }
            return false;
          },
          child: widget.child,
        ),
      ),
      builder: (_, result, child) {
        if (result == null) {
          return child!;
        }
        final couldNotReveal = result.gallery != null && result == _couldNotReveal;
        final retryAfter = result.outcome == SearchResumeOutcome.unavailable ? logic.searchResumeRetryAfter?.toLocal() : null;
        final format = MaterialLocalizations.of(context);
        final message = couldNotReveal
            ? 'searchPositionChanged'.tr
            : switch (result.outcome) {
                SearchResumeOutcome.found => 'searchPositionFound'.trParams({'title': result.gallery!.title}),
                SearchResumeOutcome.nearby => 'searchPositionNearby'.tr,
                SearchResumeOutcome.queryStart => 'searchPositionAtStart'.tr,
                SearchResumeOutcome.noVisibleResults => 'searchPositionNoVisibleResults'.tr,
                SearchResumeOutcome.unavailable => 'searchPositionUnavailable'.tr,
              };
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
            child: Semantics(
                liveRegion: true,
                child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(message, maxLines: 3, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                  if (retryAfter != null)
                    Text('searchPositionPaused'.trParams({
                      'time': '${format.formatCompactDate(retryAfter)} ${format.formatTimeOfDay(TimeOfDay.fromDateTime(retryAfter))}',
                    })),
                  if (couldNotReveal || result.outcome == SearchResumeOutcome.nearby || result.outcome == SearchResumeOutcome.unavailable)
                    TextButton(onPressed: logic.returnToResumeQuery, child: Text('openSearchFromStart'.tr)),
                ])),
          ),
          Expanded(child: child!),
        ]);
      },
    );
  }
}
