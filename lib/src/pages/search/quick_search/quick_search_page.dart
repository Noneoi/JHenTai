import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/utils/search_util.dart';

import '../../../config/ui_config.dart';
import '../../home_page.dart' show fullScreen, right, rightV2;
import '../search_resume_controls.dart';
import 'quick_search_group_actions.dart';

class QuickSearchPage extends StatefulWidget {
  const QuickSearchPage({super.key, this.automaticallyImplyLeading = false, this.inDrawer = false});

  final bool automaticallyImplyLeading;
  final bool inDrawer;

  @override
  State<QuickSearchPage> createState() => _QuickSearchPageState();
}

typedef _Row = ({QuickSearchEntry? entry, QuickSearchGroup? group});
typedef _RowKey = ({bool heading, String? id});

_RowKey _key(_Row row) => (heading: row.entry == null, id: row.entry?.id ?? row.group?.id);

class _ListLocation {
  const _ListLocation(this.row, this.neighbors, this.index, this.fraction);

  final _RowKey row;
  final List<_RowKey> neighbors;
  final int index;
  final double fraction;
}

class _ViewMemory {
  _ListLocation? location;
  Set<String?> collapsed = {};
}

class _QuickSearchPageState extends State<QuickSearchPage> {
  static final _managerViews = Expando<Map<int, _ViewMemory>>();
  static final _drawerViews = Expando<_ViewMemory>();
  late final _ViewMemory _memory;
  late final Set<String?> _collapsed;
  late final _scroll = ScrollController(keepScrollOffset: false, onDetach: _remember);
  List<QuickSearchEntry>? _snapshot;
  Map<String?, List<QuickSearchEntry>> _members = {};
  Iterable<_Row> _rows = const [];
  double _extent = 0;
  _ListLocation? _restoring;
  Iterable<_Row>? _dragRows;

  @override
  void initState() {
    super.initState();
    if (widget.inDrawer) {
      _memory = _drawerViews[PageStorage.maybeOf(context) ?? this] ??= _ViewMemory();
    } else {
      // Relayout can move the same named route between navigators while its old page is still closing.
      final navigator = Navigator.of(context);
      final host = const [right, rightV2].firstWhere((id) => Get.keys[id]?.currentState == navigator, orElse: () => fullScreen);
      final views = _managerViews[quickSearchService] ??= {};
      _memory = views[host] ??= _ViewMemory();
    }
    _collapsed = {..._memory.collapsed};
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  _ListLocation? _location(ScrollPosition position) {
    if (_rows.isEmpty || !position.hasPixels || _extent == 0) {
      return null;
    }
    final offset = math.max(0.0, position.pixels);
    final index = (offset / _extent).floor().clamp(0, _rows.length - 1);
    final row = _rows.elementAt(index);
    return _ListLocation(
        _key(row),
        [
          if (index + 1 < _rows.length) _key(_rows.elementAt(index + 1)),
          if (index > 0) _key(_rows.elementAt(index - 1)),
          (heading: true, id: row.group?.id),
        ],
        index,
        (offset / _extent - index).clamp(0.0, 1.0));
  }

  void _remember(ScrollPosition position) {
    _memory.location = _restoring ?? _location(position);
  }

  int _restoredIndex(_ListLocation anchor) {
    if (anchor.index < _rows.length && _key(_rows.elementAt(anchor.index)) == anchor.row) {
      return anchor.index;
    }
    int? locate(_RowKey key) => _rows.indexed.firstWhereOrNull((pair) => _key(pair.$2) == key)?.$1;
    final index = locate(anchor.row);
    if (index != null) {
      return index;
    }
    // A moved entry may now be inside a folded group.
    final entry = anchor.row.heading ? null : _snapshot?.firstWhereOrNull((entry) => entry.id == anchor.row.id);
    for (final key in [if (entry != null) (heading: true, id: entry.group?.id), ...anchor.neighbors]) {
      final near = locate(key);
      if (near != null) {
        return near;
      }
    }
    return anchor.index.clamp(0, _rows.length - 1);
  }

  void _layout(List<QuickSearchEntry> entries, double extent, {bool foldsChanged = false}) {
    final changed = !identical(entries, _snapshot);
    if (!changed && !foldsChanged && extent == _extent) {
      return;
    }
    final anchor = _restoring ?? (_scroll.hasClients ? _location(_scroll.position) : _memory.location);
    _snapshot = entries;
    _extent = extent;
    final groups = quickSearchService.quickSearchGroups;
    if (changed) {
      if (groups.isEmpty) {
        _members = {null: entries};
        _collapsed.clear();
      } else {
        _members = {};
        for (final entry in entries) {
          (_members[entry.group?.id] ??= []).add(entry);
        }
        _collapsed.removeWhere((id) => !_members.containsKey(id));
      }
    }
    _memory.collapsed = {..._collapsed};
    // List.map keeps indexed access lazy for a flat saved-search list.
    final rows = _rows = groups.isEmpty
        ? entries.map<_Row>((entry) => (entry: entry, group: null))
        : [
            for (final group in <QuickSearchGroup?>[null, ...groups])
              if (_members[group?.id] case final members?) ...[
                (entry: null, group: group),
                if (!_collapsed.contains(group?.id))
                  for (final entry in members) (entry: entry, group: group),
              ],
          ];
    _restoring = rows.isEmpty ? null : anchor;
    if (rows.isEmpty) {
      _memory.location = null;
    }
    if (_restoring == null || anchor == null) {
      return;
    }
    final offset = (_restoredIndex(anchor) + anchor.fraction) * extent;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(rows, _rows) || !_scroll.hasClients) {
        return;
      }
      final position = _scroll.position;
      final target = offset.clamp(position.minScrollExtent, position.maxScrollExtent);
      if ((position.pixels - target).abs() > 0.01) {
        position.jumpTo(target);
      }
      _restoring = null;
      _remember(position);
    });
  }

  void _toggle(String? id) => setState(() {
        if (!_collapsed.remove(id)) {
          _collapsed.add(id);
        }
        _layout(_snapshot!, _extent, foldsChanged: true);
      });

  void _startDrag(int _) {
    Tooltip.dismissAllToolTips();
    _dragRows = _rows;
  }

  void _reorder(int oldIndex, int newIndex) {
    // Accessibility actions use the current rows. A pointer drag keeps the snapshot it started on.
    final dragRows = _dragRows;
    _dragRows = null;
    if (dragRows != null && !identical(dragRows, _rows)) {
      return;
    }
    final entry = _rows.elementAt(oldIndex).entry;
    if (entry == null) {
      return;
    }
    final group = _members[entry.group?.id]!;
    final from = group.indexOf(entry);
    final to = (from + newIndex - oldIndex).clamp(0, group.length - 1);
    quickSearchService.reorderQuickSearches(group, from, to).then(showQuickSearchChange);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, bounds) {
      final compact = bounds.maxWidth < 230;
      return Scaffold(
        appBar: AppBar(
          centerTitle: true,
          titleSpacing: compact ? 0 : null,
          title: Text('quickSearch'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
          automaticallyImplyLeading: widget.automaticallyImplyLeading,
          actions: [
            if (compact && UIConfig.isMacOS)
              PopupMenuButton<VoidCallback>(
                onSelected: (open) => open(),
                itemBuilder: (_) => [
                  PopupMenuItem(value: () => showSearchPositions(context), child: Text('savedSearchPositions'.tr)),
                  PopupMenuItem(value: handleAddQuickSearch, child: Text('addQuickSearch'.tr)),
                ],
              )
            else ...[
              if (UIConfig.isMacOS)
                IconButton(
                  key: const ValueKey('quick-search-positions'),
                  tooltip: 'savedSearchPositions'.tr,
                  icon: const Icon(Icons.bookmarks),
                  onPressed: () => showSearchPositions(context),
                ),
              IconButton(tooltip: 'addQuickSearch'.tr, icon: const Icon(Icons.add_circle_outline), onPressed: handleAddQuickSearch),
            ],
          ],
        ),
        body: GetBuilder<QuickSearchService>(
          builder: (service) {
            _layout(service.quickSearchEntries, math.max(48.0, MediaQuery.textScalerOf(context).scale(16) * 1.4 + 16));
            if (_rows.isEmpty) {
              return Center(child: Padding(padding: const EdgeInsets.all(16), child: Text('noQuickSearches'.tr, textAlign: TextAlign.center)));
            }
            return ReorderableListView.builder(
              primary: false,
              scrollController: _scroll,
              padding: const EdgeInsets.only(bottom: 24),
              itemExtent: _extent,
              buildDefaultDragHandles: false,
              itemCount: _rows.length,
              onReorderStart: _startDrag,
              onReorderItem: _reorder,
              itemBuilder: (_, index) {
                final row = _rows.elementAt(index);
                final entry = row.entry;
                final tile = entry == null ? _heading(row.group) : _entry(entry, index, compact);
                return DecoratedBox(
                  key: ValueKey(_key(row)),
                  decoration: BoxDecoration(border: Border(bottom: Divider.createBorderSide(context, width: .7))),
                  child: tile,
                );
              },
            ).enableMouseDrag();
          },
        ),
      );
    });
  }

  Widget _heading(QuickSearchGroup? group) {
    final expanded = !_collapsed.contains(group?.id);
    final name = group?.name ?? 'quickSearchUngrouped'.tr;
    return Semantics(
      expanded: expanded,
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 6),
        tileColor: Theme.of(context).colorScheme.surfaceContainerHigh,
        title: Row(children: [
          Icon(expanded ? Icons.expand_more : Icons.chevron_right, size: 20),
          Flexible(child: Tooltip(message: name, child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis))),
        ]),
        trailing: group == null ? null : QuickSearchGroupMenu(group: group),
        onTap: () => _toggle(group?.id),
      ),
    );
  }

  Widget _entry(QuickSearchEntry entry, int index, bool compact) {
    final desktop = switch (Theme.of(context).platform) {
      TargetPlatform.macOS || TargetPlatform.windows || TargetPlatform.linux => true,
      _ => false,
    };
    void edit() => quickSearchService.handleUpdateQuickSearch(entry);
    void move() => chooseQuickSearchGroup(context, entry);
    final title = Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16));
    final tile = ListTile(
      dense: true,
      contentPadding: const EdgeInsetsDirectional.only(start: 10, end: 4),
      horizontalTitleGap: 4,
      // On touch platforms the row's long press starts a reorder.
      title: desktop ? Tooltip(message: entry.name, child: title) : title,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (compact)
          PopupMenuButton<VoidCallback>(
            icon: const Icon(Icons.more_vert, size: 20),
            onSelected: (run) => run(),
            itemBuilder: (_) => [PopupMenuItem(value: edit, child: Text('edit'.tr)), PopupMenuItem(value: move, child: Text('changeGroup'.tr))],
          )
        else ...[
          IconButton(
              visualDensity: VisualDensity.compact, tooltip: 'changeGroup'.tr, icon: const Icon(Icons.drive_file_move_outlined, size: 20), onPressed: move),
          IconButton(visualDensity: VisualDensity.compact, tooltip: 'edit'.tr, icon: const Icon(Icons.settings, size: 20), onPressed: edit),
        ],
        if (desktop && _members[entry.group?.id]!.length > 1)
          ReorderableDragStartListener(
            index: index,
            child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Semantics(label: 'drag2sort'.tr, child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.drag_handle, size: 20)))),
          ),
      ]),
      onTap: () {
        if (UIConfig.isMacOS && widget.inDrawer) {
          Scaffold.maybeOf(context)?.closeEndDrawer();
        }
        newSearch(rewriteSearchConfig: entry.config, savedSearchName: entry.name, forceNewRoute: true);
      },
    );
    return desktop ? tile : ReorderableDelayedDragStartListener(index: index, child: tile);
  }
}
