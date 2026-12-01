import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../config/ui_config.dart';
import '../../model/search_history.dart';
import '../../service/search_history_service.dart';
import '../../service/tag_translation_service.dart';
import '../../widget/eh_alert_dialog.dart';
import 'mixin/search_page_logic_mixin.dart';

class SearchHistorySection extends StatefulWidget {
  const SearchHistorySection({
    super.key,
    required this.logic,
    required this.draft,
    required this.onUse,
    required this.onAppend,
    this.preview = false,
    this.presentDialog,
  });

  final SearchPageLogicMixin logic;
  final String draft;
  final ValueChanged<String> onUse;
  final ValueChanged<String> onAppend;
  final bool preview;
  final Future<void> Function(Future<void> Function())? presentDialog;

  @override
  State<SearchHistorySection> createState() => _SearchHistorySectionState();
}

class _SearchHistorySectionState extends State<SearchHistorySection> {
  bool _all = false;
  bool _editing = false;
  String? _changeNotice;

  @override
  void didUpdateWidget(SearchHistorySection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.logic != oldWidget.logic || widget.logic.state.hideSearchHistory || widget.draft != oldWidget.draft) {
      _editing = false;
      _changeNotice = null;
    }
  }

  void _deleteOne(SearchHistory history) {
    if (!_editing) {
      return;
    }
    setState(() => _editing = false);
    if (UIConfig.isMacOS) {
      widget.logic.state.searchFieldFocusNode.requestFocus();
    }
    searchHistoryService.deleteHistory(history);
  }

  void _manage(bool select) {
    setState(() {
      _editing = false;
      _changeNotice = null;
    });
    Future<void> open() async {
      if (select) {
        final selected = await showDialog<List<SearchHistory>>(
          context: context,
          builder: (_) => _SelectHistory(translate: widget.logic.state.enableSearchHistoryTranslation),
        );
        if (selected != null) {
          final removed = await searchHistoryService.deleteHistories(selected);
          if (mounted && removed != selected.length) {
            setState(() => _changeNotice = 'searchHistoryDeleteResult'.trParams({'removed': '$removed', 'selected': '${selected.length}'}));
          }
        }
      } else {
        final confirmed = await showDialog<bool>(context: context, builder: (_) => EHDialog(title: 'deleteAll'.tr, content: 'confirmClearSearchHistory'.tr));
        if (confirmed == true) {
          await searchHistoryService.clearHistory();
        }
      }
    }

    final present = widget.presentDialog;
    if (present == null) {
      open();
    } else {
      present(open);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: searchHistoryService,
      builder: (context, _) {
        final items = searchHistoryService.histories;
        if (items.isEmpty) {
          _editing = false;
          _all = false;
          return const SliverToBoxAdapter();
        }
        final hidden = widget.logic.state.hideSearchHistory;
        final limit = widget.preview && !_all && !_editing && items.length > 3 ? 3 : items.length;
        return SliverMainAxisGroup(slivers: [
          SliverToBoxAdapter(child: _header(hidden)),
          if (!hidden && _changeNotice != null)
            SliverToBoxAdapter(
                child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Semantics(liveRegion: true, child: Text(_changeNotice!)),
            )),
          if (!hidden && UIConfig.isMacOS)
            SliverList.builder(itemCount: limit, itemBuilder: (_, i) => _row(items[i]))
          else if (!hidden)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              sliver: SliverToBoxAdapter(child: Wrap(spacing: 8, runSpacing: 7, children: [for (final history in items) _chip(history)])),
            ),
          if (!hidden && limit < items.length)
            SliverToBoxAdapter(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(onPressed: () => setState(() => _all = true), child: Text('showAllSearchItems'.trParams({'count': '${items.length}'}))),
              ),
            ),
        ]);
      },
    );
  }

  Widget _header(bool hidden) {
    Widget action(String tooltip, IconData icon, VoidCallback onPressed, {VoidCallback? onLongPress}) => IconButton(
          tooltip: tooltip,
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          icon: Icon(icon),
          onPressed: onPressed,
          onLongPress: onLongPress,
        );
    final actions = [
      if (!hidden && _editing) ...[
        action('selectSearchHistory'.tr, Icons.checklist, () => _manage(true)),
        action('deleteAll'.tr, Icons.delete_sweep_outlined, () => _manage(false)),
      ],
      if (!hidden && !_editing && tagTranslationService.isReady)
        IconButton(
          visualDensity: VisualDensity.compact,
          iconSize: 17,
          tooltip: 'useTranslation'.tr,
          icon: const Icon(Icons.translate),
          isSelected: widget.logic.state.enableSearchHistoryTranslation,
          onPressed: widget.logic.toggleEnableSearchHistoryTranslation,
        ),
      if (!hidden)
        action(_editing ? MaterialLocalizations.of(context).closeButtonTooltip : 'edit'.tr, _editing ? Icons.close : Icons.edit_outlined,
            () => setState(() => _editing = !_editing),
            onLongPress: widget.preview ? null : () => _manage(false)),
      if (!_editing)
        action((hidden ? 'showSearchHistory' : 'hideSearchHistory').tr, hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, () {
          _all = false;
          widget.logic.toggleHideSearchHistory();
        }),
    ];
    final title = Semantics(
      header: true,
      liveRegion: _editing,
      child: Text((_editing ? 'deleteOneSearchHistory' : 'searchHistory').tr, style: Theme.of(context).textTheme.labelMedium),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 5, 8, 2),
      child: LayoutBuilder(builder: (_, bounds) {
        if (bounds.maxWidth < 220) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [title, Wrap(children: actions)]);
        }
        return Row(children: [Expanded(child: title), ...actions]);
      }),
    );
  }

  String _label(SearchHistory history) =>
      widget.logic.state.enableSearchHistoryTranslation ? history.translatedKeyword ?? history.rawKeyword : history.rawKeyword;

  Widget _row(SearchHistory history) {
    final raw = history.rawKeyword;
    return LayoutBuilder(
        key: ObjectKey(history),
        builder: (context, bounds) => ListTile(
              key: ValueKey('macos-search-history-$raw'),
              dense: true,
              leading: Icon(_editing ? Icons.delete_outline : Icons.history, size: 18, color: _editing ? Theme.of(context).colorScheme.error : null),
              title: Tooltip(message: raw, child: Text(_label(history), maxLines: 1, overflow: TextOverflow.ellipsis)),
              trailing: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: bounds.maxWidth * .38),
                  child: _editing || widget.draft.trim().isEmpty
                      ? Text((_editing ? 'delete' : 'searchFillHistory').tr, maxLines: 1, overflow: TextOverflow.ellipsis)
                      : TextButton(
                          key: ValueKey('macos-search-append-$raw'),
                          onPressed: () => widget.onAppend(raw),
                          child: Text('searchAppendHistory'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
                        )),
              onTap: _editing ? () => _deleteOne(history) : () => widget.onUse(raw),
            ));
  }

  Widget _chip(SearchHistory history) {
    return InkWell(
      onTap: _editing ? () => _deleteOne(history) : () => widget.onUse(history.rawKeyword),
      onLongPress: _editing ? null : () => widget.onAppend(history.rawKeyword),
      borderRadius: BorderRadius.circular(8),
      child: Ink(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: UIConfig.ehTagBackGroundColor(context), borderRadius: BorderRadius.circular(8)),
        child: Text(_editing ? '${_label(history)}  ×' : _label(history), style: const TextStyle(fontSize: 12)),
      ),
    );
  }
}

class _SelectHistory extends StatefulWidget {
  const _SelectHistory({required this.translate});
  final bool translate;

  @override
  State<_SelectHistory> createState() => _SelectHistoryState();
}

class _SelectHistoryState extends State<_SelectHistory> {
  final _selected = Set<SearchHistory>.identity();
  List<SearchHistory>? _review;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: searchHistoryService,
      builder: (context, _) {
        final items = searchHistoryService.histories;
        final selection = items.where(_selected.contains).toList();
        final review = _review;
        final shown = review ?? items;
        return AlertDialog(
          title: Text(review == null ? 'selectSearchHistory'.tr : 'confirmDeleteSearchHistory'.trParams({'count': '${review.length}'})),
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          content: SizedBox(
            width: 360,
            child: ListView.builder(
              primary: false,
              shrinkWrap: true,
              itemCount: shown.length,
              itemBuilder: (_, index) {
                final history = shown[index];
                final raw = history.rawKeyword;
                final title = Text(widget.translate ? history.translatedKeyword ?? raw : raw);
                if (review != null) {
                  return ListTile(dense: true, title: title);
                }
                return CheckboxListTile(
                  key: ObjectKey(history),
                  title: title,
                  dense: true,
                  value: _selected.contains(history),
                  onChanged: (checked) => setState(() => checked == true ? _selected.add(history) : _selected.remove(history)),
                );
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text('cancel'.tr)),
            if (review == null)
              TextButton(
                onPressed: selection.isEmpty ? null : () => setState(() => _review = selection),
                child: Text('deleteSelectedSearchHistory'.trParams({'count': '${selection.length}'})),
              )
            else
              TextButton(onPressed: () => Navigator.pop(context, review), child: Text('delete'.tr)),
          ],
        );
      },
    );
  }
}
