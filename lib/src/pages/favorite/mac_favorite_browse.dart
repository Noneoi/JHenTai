import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:get/get.dart';

import '../../setting/user_setting.dart';
import '../../utils/route_util.dart';
import '../../widget/eh_wheel_scroll_listener.dart';
import '../../widget/loading_state_indicator.dart';
import '../layout/home_tab_scope.dart';
import 'favorite_page_logic.dart';

class MacFavoriteQueryField extends StatelessWidget {
  const MacFavoriteQueryField({super.key, required this.logic, required this.enabled});

  final FavoritePageLogic logic;
  final bool enabled;

  void _submit() {
    final value = logic.keywordInput.value;
    if (value.composing.isCollapsed) {
      logic.submitFavoriteKeyword(value.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: logic.keywordInput,
      builder: (_, value, __) => TextField(
        key: const ValueKey('favorite-query'),
        controller: logic.keywordInput,
        enabled: enabled,
        textInputAction: TextInputAction.search,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          isDense: true,
          border: const OutlineInputBorder(),
          labelText: 'favoriteSiteSearch'.tr,
          prefixIcon: IconButton(tooltip: 'search'.tr, icon: const Icon(Icons.search), onPressed: enabled ? _submit : null),
          suffixIcon: value.text.isEmpty && (logic.state.searchConfig.keyword?.isEmpty ?? true)
              ? null
              : IconButton(
                  tooltip: 'clearKey'.tr,
                  icon: const Icon(Icons.clear),
                  onPressed: enabled ? () => logic.submitFavoriteKeyword('') : null,
                ),
        ),
      ),
    );
  }
}

class MacFavoriteLoadedTools extends StatelessWidget {
  const MacFavoriteLoadedTools({super.key, required this.logic});

  final FavoritePageLogic logic;

  @override
  Widget build(BuildContext context) {
    final category = logic.localGalleryCategory;
    final tags = logic.state.searchConfig.computeTagKeywords(withTranslation: false, separator: '  ');
    final style = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (tags.isNotEmpty) Text(tags, style: style),
        if (logic.loadedPageCount > 0)
          Semantics(
            liveRegion: true,
            child: Text(
              [
                'favoriteLoadedRange'.trParams({
                  'pages': '${logic.loadedPageCount}',
                  'loaded': '${logic.loadedGalleryCount}',
                  'shown': '${logic.visibleGalleries.length}',
                }),
                (logic.isLoadedRangeComplete ? 'favoriteQueryComplete' : 'favoriteMorePages').tr,
              ].join(' · '),
              style: style,
            ),
          ),
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          PopupMenuButton<String>(
            key: const ValueKey('favorite-loaded-category'),
            tooltip: 'favoriteLoadedCategory'.tr,
            initialValue: category ?? '',
            position: PopupMenuPosition.under,
            onSelected: (value) => logic.setLocalGalleryCategory(value.isEmpty ? null : value),
            itemBuilder: (_) => [
              PopupMenuItem(value: '', child: Text('favoriteAllCategories'.tr)),
              for (final name in const ['Doujinshi', 'Manga', 'Image Set', 'Game CG', 'Artist CG', 'Cosplay', 'Non-H', 'Asian Porn', 'Western', 'Misc'])
                PopupMenuItem(value: name, child: Text(name.tr)),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(child: Text((category ?? 'favoriteAllCategories').tr)),
                const Icon(Icons.arrow_drop_down),
              ]),
            ),
          ),
          FilterChip(
            label: Text('favoriteTitleOrder'.tr),
            selected: logic.sortLoadedByTitle,
            onSelected: logic.setSortLoadedByTitle,
          ),
          IconButton(
            tooltip: 'favoriteRandomMatch'.tr,
            icon: const Icon(Icons.shuffle),
            onPressed: logic.canOpenRandomLoadedGallery ? logic.openRandomLoadedGallery : null,
          ),
        ]),
      ]),
    );
  }
}

class MacFavoriteScrollPaging extends StatefulWidget {
  const MacFavoriteScrollPaging({super.key, required this.logic, required this.child});

  final FavoritePageLogic logic;
  final Widget child;

  @override
  State<MacFavoriteScrollPaging> createState() => _MacFavoriteScrollPagingState();
}

class _MacFavoriteScrollPagingState extends State<MacFavoriteScrollPaging> {
  int? _inputRevision;
  int? _pendingRevision;
  ValueListenable<String?>? _tab;
  ModalRoute<dynamic>? _route;
  VoidCallback? _unwatchRoute;

  void _cancelInput() {
    _inputRevision = null;
    _pendingRevision = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A resize or a brief visit to another tab can leave the wheel animation running.
    MediaQuery.sizeOf(context);
    _cancelInput();
    final tab = HomeTabScope.of(context);
    if (_tab != tab) {
      _tab?.removeListener(_cancelInput);
      _tab = tab;
      tab?.addListener(_cancelInput);
    }
    final route = ModalRoute.of(context);
    if (_route != route) {
      _unwatchRoute?.call();
      _route = route;
      _unwatchRoute = route == null ? null : RouteDepartureObserver.watchPageVisibility(route, (_) => _cancelInput());
    }
  }

  @override
  void dispose() {
    _tab?.removeListener(_cancelInput);
    _unwatchRoute?.call();
    super.dispose();
  }

  void _wheel(PointerScrollEvent event) {
    // The wheel controller can keep animating after Flutter finishes its native scroll.
    final positions = widget.logic.state.scrollController.positions;
    _inputRevision = event.scrollDelta.dy > 0 && positions.length == 1 && positions.single.isScrollingNotifier.value
        ? widget.logic.scrollPagingRevision
        : null;
  }

  void _requestPage() {
    final revision = _pendingRevision;
    _pendingRevision = null;
    if (!mounted || revision == null || revision != widget.logic.scrollPagingRevision) {
      return;
    }
    final route = _route;
    if ((_tab == null || _tab!.value == widget.logic.state.route) && (route == null || isRouteVisible(route))) {
      unawaited(widget.logic.loadMore());
    }
  }

  bool _scroll(ScrollNotification event) {
    final metrics = event.metrics;
    if (event.depth != 0 || metrics.axis != Axis.vertical) {
      return false;
    }
    if (event is UserScrollNotification) {
      _inputRevision = event.direction == ScrollDirection.reverse ? widget.logic.scrollPagingRevision : null;
    } else if (event is ScrollEndNotification) {
      _inputRevision = null;
    } else if (event is ScrollUpdateNotification && _inputRevision != null) {
      final delta = event.scrollDelta ?? 0;
      final canScroll = metrics.maxScrollExtent > metrics.minScrollExtent;
      final previousPixels = metrics.pixels - delta;
      if (delta > 0 && canScroll && previousPixels < metrics.maxScrollExtent && metrics.extentAfter <= 1) {
        _pendingRevision = _inputRevision;
        _inputRevision = null;
        // Finish this scroll notification before updating the page controls.
        scheduleMicrotask(_requestPage);
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => EHWheelListener(
        onPointerScroll: _wheel,
        child: NotificationListener<ScrollNotification>(onNotification: _scroll, child: widget.child),
      );
}

class MacFavoritePageNavigation extends StatelessWidget {
  const MacFavoritePageNavigation({super.key, required this.logic});

  final FavoritePageLogic logic;

  @override
  Widget build(BuildContext context) {
    final state = logic.state;
    final busy = state.loadingState == LoadingState.loading || state.refreshState == LoadingState.loading;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 48),
      child: Column(children: [
        if (!userSetting.hasLoggedIn())
          Text('needLoginToOperate'.tr)
        else ...[
          if (logic.loadedPageCount > 0 && logic.visibleGalleries.isEmpty) Text('favoriteNoLoadedMatches'.tr, textAlign: TextAlign.center),
          if (busy)
            const LinearProgressIndicator()
          else if (logic.isLoadedRangeComplete && logic.visibleGalleries.isNotEmpty)
            Text('noMoreData'.tr, style: Theme.of(context).textTheme.bodySmall),
          if (state.loadingState == LoadingState.error)
            TextButton.icon(
              onPressed: busy ? null : logic.loadMore,
              icon: const Icon(Icons.refresh),
              label: Text("${'getGalleriesFailed'.tr} · ${'reload'.tr}"),
            ),
          Wrap(alignment: WrapAlignment.center, spacing: 8, children: [
            if (logic.hasPreviousPage)
              TextButton.icon(onPressed: busy ? null : logic.loadBefore, icon: const Icon(Icons.chevron_left), label: Text('tapZoneActionPrevPage'.tr)),
            if (logic.hasNextPage && state.loadingState != LoadingState.error)
              TextButton.icon(onPressed: busy ? null : logic.loadMore, icon: const Icon(Icons.chevron_right), label: Text('tapZoneActionNextPage'.tr)),
          ]),
        ],
      ]),
    );
  }
}
