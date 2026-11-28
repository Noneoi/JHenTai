import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../config/ui_config.dart';
import '../../../model/active_search_filter.dart';
import '../../../model/gallery_image_page_url.dart';
import '../../../model/gallery_url.dart';
import '../../../model/search_config.dart';
import '../../../model/search_history.dart';
import '../../../routes/routes.dart';
import '../../../service/log.dart';
import '../../../service/quick_search_service.dart';
import '../../../service/search_history_service.dart';
import '../../../service/tag_translation_service.dart';
import '../../../utils/route_util.dart';
import '../../../widget/eh_wheel_speed_controller.dart';
import '../../details/details_page_logic.dart';
import '../../gallery_image/gallery_image_page_logic.dart';
import '../mixin/search_page_mixin.dart';
import 'desktop_search_page_tab_logic.dart';
import 'macos_search_filter_label.dart';

class MacosSearchSuggestions extends StatefulWidget {
  final DesktopSearchPageTabLogic logic;
  final String draft;
  final ValueChanged<String> onSetDraft;
  final void Function(String name, SearchConfig config) onOpenSaved;
  final VoidCallback onManageSaved;

  const MacosSearchSuggestions({
    super.key,
    required this.logic,
    required this.draft,
    required this.onSetDraft,
    required this.onOpenSaved,
    required this.onManageSaved,
  });

  @override
  State<MacosSearchSuggestions> createState() => _MacosSearchSuggestionsState();
}

class _MacosSearchSuggestionsState extends State<MacosSearchSuggestions> {
  final _scroll = ScrollController(keepScrollOffset: false);
  late VoidCallback _removeHistoryListener;
  Timer? _debounce;
  int _request = 0;
  List<TagAutoCompletionMatch> _matches = [];
  GalleryUrl? _galleryUrl;
  GalleryImagePageUrl? _imageUrl;
  bool _allTags = false;
  bool _allHistory = false;
  bool _editingHistory = false;

  @override
  void initState() {
    super.initState();
    _listenToHistory();
    _updateDraft();
  }

  @override
  void didUpdateWidget(MacosSearchSuggestions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.logic != widget.logic) {
      _removeHistoryListener();
      _listenToHistory();
      _editingHistory = false;
      _allHistory = false;
    }
    if (oldWidget.logic != widget.logic || oldWidget.draft != widget.draft) {
      _updateDraft();
      if (_scroll.hasClients && _scroll.offset > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) {
            _scroll.jumpTo(0);
          }
        });
      }
    }
  }

  void _listenToHistory() {
    final logic = widget.logic;
    _removeHistoryListener = logic.addListenerId(logic.suggestionBodyId, _refreshHistory);
    final preference = logic.state.enableSearchHistoryTranslationCompleter;
    if (!preference.isCompleted) {
      preference.future.then((_) {
        if (mounted && widget.logic == logic) {
          _refreshHistory();
        }
      });
    }
  }

  void _refreshHistory() => setState(() {});

  void _updateDraft() {
    _debounce?.cancel();
    final request = ++_request;
    final draft = widget.draft;
    _matches = [];
    _allTags = false;
    _galleryUrl = GalleryUrl.tryParse(draft);
    _imageUrl = GalleryImagePageUrl.tryParse(draft);
    if (draft.trim().isEmpty || _galleryUrl != null || _imageUrl != null) {
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      try {
        final matches = await widget.logic.fetchTagSuggestions(draft);
        if (mounted && request == _request) {
          setState(() => _matches = matches);
        }
      } catch (error, stack) {
        log.error('Could not load tag suggestions', error, stack);
      }
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _removeHistoryListener();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: quickSearchService,
      builder: (context, _) {
        final histories = searchHistoryService.histories;
        final saved = quickSearchService.quickSearchConfigs.entries.toList(growable: false);
        return ListTileTheme.merge(
          dense: true,
          minTileHeight: 36,
          minLeadingWidth: 18,
          horizontalTitleGap: 8,
          minVerticalPadding: 3,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          titleTextStyle: Theme.of(context).textTheme.bodyMedium,
          subtitleTextStyle: Theme.of(context).textTheme.bodySmall,
          child: EHWheelSpeedController(
            controller: _scroll,
            child: CustomScrollView(
              controller: _scroll,
              primary: false,
              shrinkWrap: true,
              scrollBehavior: UIConfig.scrollBehaviourWithScrollBarWithMouse,
              slivers: [
                if (_galleryUrl != null || _imageUrl != null) SliverToBoxAdapter(child: _urlRow()),
                if (_matches.isNotEmpty) ...[
                  _section(context, 'tagSuggestions'.tr),
                  ..._previewRows(_matches.length, _allTags ? _matches.length : 3, (context, i) => _tagRow(context, _matches[i]), () {
                    setState(() => _allTags = true);
                  }),
                ],
                if (histories.isNotEmpty) ...[
                  _historyHeader(context),
                  if (!widget.logic.state.hideSearchHistory)
                    ..._previewRows(histories.length, _allHistory || _editingHistory ? histories.length : 3, (_, i) => _historyRow(histories[i]), () {
                      setState(() => _allHistory = true);
                    }),
                ],
                if (saved.isNotEmpty) ...[
                  _section(context, 'quickSearch'.tr, [
                    IconButton(
                      key: const ValueKey('macos-search-manage-saved'),
                      visualDensity: VisualDensity.compact,
                      iconSize: 17,
                      icon: const Icon(Icons.settings_outlined),
                      tooltip: 'manageQuickSearches'.tr,
                      onPressed: widget.onManageSaved,
                    ),
                  ]),
                  SliverList.builder(itemCount: saved.length, itemBuilder: (_, i) => _savedRow(saved[i])),
                ] else
                  SliverToBoxAdapter(
                    child: ListTile(
                      key: const ValueKey('macos-search-manage-saved'),
                      leading: const Icon(Icons.settings_outlined, size: 18),
                      title: Text('manageQuickSearches'.tr),
                      onTap: widget.onManageSaved,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _section(BuildContext context, String title, [List<Widget> actions = const []]) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 5, 8, 2),
        child: Row(
          children: [
            Expanded(child: Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.labelMedium))),
            ...actions,
          ],
        ),
      ),
    );
  }

  List<Widget> _previewRows(int count, int limit, IndexedWidgetBuilder itemBuilder, VoidCallback showAll) {
    return [
      SliverList.builder(itemCount: math.min(count, limit), itemBuilder: itemBuilder),
      if (count > limit)
        SliverToBoxAdapter(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(onPressed: showAll, child: Text('showAllSearchItems'.trParams({'count': '$count'}))),
          ),
        ),
    ];
  }

  Widget _historyHeader(BuildContext context) {
    final hidden = widget.logic.state.hideSearchHistory;
    return _section(context, 'searchHistory'.tr, [
      if (!hidden && tagTranslationService.isReady)
        IconButton(
          visualDensity: VisualDensity.compact,
          iconSize: 17,
          tooltip: 'useTranslation'.tr,
          icon: const Icon(Icons.translate),
          isSelected: widget.logic.state.enableSearchHistoryTranslation,
          onPressed: widget.logic.toggleEnableSearchHistoryTranslation,
        ),
      if (!hidden && _editingHistory)
        IconButton(
          visualDensity: VisualDensity.compact,
          iconSize: 17,
          tooltip: 'deleteAll'.tr,
          icon: const Icon(Icons.delete_sweep_outlined),
          onPressed: widget.logic.handleClearAllSearchHistories,
        ),
      if (!hidden)
        IconButton(
          visualDensity: VisualDensity.compact,
          iconSize: 17,
          tooltip: _editingHistory ? MaterialLocalizations.of(context).closeButtonTooltip : 'edit'.tr,
          icon: Icon(_editingHistory ? Icons.close : Icons.edit_outlined),
          onPressed: () => setState(() => _editingHistory = !_editingHistory),
        ),
      IconButton(
        visualDensity: VisualDensity.compact,
        iconSize: 17,
        tooltip: (hidden ? 'showSearchHistory' : 'hideSearchHistory').tr,
        icon: Icon(hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
        onPressed: () {
          _editingHistory = false;
          _allHistory = false;
          widget.logic.toggleHideSearchHistory();
        },
      ),
    ]);
  }

  Widget _historyRow(SearchHistory history) {
    final raw = history.rawKeyword;
    final label = widget.logic.state.enableSearchHistoryTranslation ? history.translatedKeyword ?? raw : raw;
    return LayoutBuilder(
      builder: (context, constraints) => ListTile(
        key: ValueKey('macos-search-history-$raw'),
        leading: const Icon(Icons.history, size: 18),
        title: Tooltip(message: raw, child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
        trailing: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.4),
          child: _editingHistory
              ? Tooltip(message: 'delete'.tr, child: Icon(Icons.delete_outline, size: 18, color: Theme.of(context).colorScheme.error))
              : widget.draft.trim().isEmpty
                  ? Text('searchFillHistory'.tr, maxLines: 1, overflow: TextOverflow.ellipsis)
                  : TextButton(
                      key: ValueKey('macos-search-append-$raw'),
                      onPressed: () => widget.onSetDraft('${widget.draft.trimRight()} ${raw.trimLeft()}'),
                      child: Text('searchAppendHistory'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
        ),
        onTap: _editingHistory ? () => widget.logic.handleDeleteSearchHistory(history) : () => widget.onSetDraft(raw),
      ),
    );
  }

  Widget _tagRow(BuildContext context, TagAutoCompletionMatch match) {
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.bodyMedium;
    final subtitleStyle = theme.textTheme.bodySmall;
    final highlight = theme.colorScheme.primary;
    final tag = match.tagData;
    return ListTile(
      key: ValueKey('macos-search-tag-${tag.namespace}:${tag.key}'),
      leading: const Icon(Icons.tag, size: 18),
      title: highlightRawTag(context, match, titleStyle, titleStyle?.copyWith(color: highlight, fontWeight: FontWeight.bold), singleLine: true),
      subtitle: tag.tagName == null
          ? null
          : tag.translatedNamespace == null
              ? Text(tag.tagName!, maxLines: 1, overflow: TextOverflow.ellipsis)
              : highlightTranslatedTag(context, match, subtitleStyle, subtitleStyle?.copyWith(color: highlight, fontWeight: FontWeight.bold), singleLine: true),
      onTap: () {
        if (widget.draft == match.searchText) {
          final prefix = widget.draft.substring(0, match.matchStart);
          widget.onSetDraft('$prefix${match.operator ?? ''}${tag.namespace}:"${tag.key}\$" ');
        }
      },
    );
  }

  Widget _savedRow(MapEntry<String, SearchConfig> entry) {
    final config = entry.value;
    final summary = [
      if (config.keyword?.trim().isNotEmpty ?? false) config.keyword!,
      for (final filter in ActiveSearchFilter.fromConfig(config)) macosSearchFilterLabel(filter, config),
    ].join(' · ');
    return ListTile(
      key: ValueKey('macos-search-saved-${entry.key}'),
      leading: const Icon(Icons.bookmark_outline, size: 18),
      title: Text(entry.key, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: summary.isEmpty ? null : Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: () => widget.onOpenSaved(entry.key, config.copyWith()),
    );
  }

  Widget _urlRow() {
    final gallery = _galleryUrl;
    final image = _imageUrl;
    return ListTile(
      key: const ValueKey('macos-search-open-url'),
      leading: const Icon(Icons.open_in_new, size: 18),
      title: Text((gallery != null ? 'openGallery' : 'openGalleryImage').tr),
      subtitle: Text(gallery?.url ?? image!.url, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: () {
        widget.logic.dismissSuggestions();
        if (gallery != null) {
          toRoute(Routes.details, arguments: DetailsPageArgument(galleryUrl: gallery));
        } else {
          toRoute(Routes.imagePage, arguments: GalleryImagePageArgument(galleryImagePageUrl: image!));
        }
      },
    );
  }
}
