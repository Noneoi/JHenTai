import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../config/ui_config.dart';
import '../../../model/active_search_filter.dart';
import '../../../model/gallery_image_page_url.dart';
import '../../../model/gallery_url.dart';
import '../../../model/search_config.dart';
import '../../../routes/routes.dart';
import '../../../service/quick_search_service.dart';
import '../../../utils/route_util.dart';
import '../../../widget/eh_wheel_speed_controller.dart';
import '../../details/details_page_logic.dart';
import '../../gallery_image/gallery_image_page_logic.dart';
import '../macos_tag_suggestion_list.dart';
import '../search_history_controls.dart';
import 'desktop_search_page_tab_logic.dart';
import 'macos_search_filter_label.dart';

class MacosSearchSuggestions extends StatefulWidget {
  final DesktopSearchPageTabLogic logic;
  final String draft;
  final FocusNode firstMatchFocus;
  final ValueChanged<String> onSetDraft;
  final void Function(String name, SearchConfig config) onOpenSaved;
  final VoidCallback onManageSaved;
  final Future<void> Function(Future<void> Function()) presentHistoryDialog;

  const MacosSearchSuggestions({
    super.key,
    required this.logic,
    required this.draft,
    required this.firstMatchFocus,
    required this.onSetDraft,
    required this.onOpenSaved,
    required this.onManageSaved,
    required this.presentHistoryDialog,
  });

  @override
  State<MacosSearchSuggestions> createState() => _MacosSearchSuggestionsState();
}

class _MacosSearchSuggestionsState extends State<MacosSearchSuggestions> {
  final _scroll = ScrollController(keepScrollOffset: false);
  late VoidCallback _removeHistoryListener;
  GalleryUrl? get _galleryUrl => GalleryUrl.tryParse(widget.draft);
  GalleryImagePageUrl? get _imageUrl => GalleryImagePageUrl.tryParse(widget.draft);

  @override
  void initState() {
    super.initState();
    _listenToHistory();
  }

  @override
  void didUpdateWidget(MacosSearchSuggestions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.logic != widget.logic) {
      _removeHistoryListener();
      _listenToHistory();
    }
    if ((oldWidget.logic != widget.logic || oldWidget.draft != widget.draft) && _scroll.hasClients && _scroll.offset > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(0);
        }
      });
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

  @override
  void dispose() {
    _removeHistoryListener();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: quickSearchService,
      builder: (context, _) {
        final saved = quickSearchService.quickSearchEntries;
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
                MacosTagSuggestionList(
                  controller: widget.logic.macosTagSuggestions,
                  firstMatchFocus: widget.firstMatchFocus,
                  onSelect: (match) {
                    final value = widget.logic.macosTagSuggestions.replacementFor(match);
                    if (value != null) {
                      focusSearchSuggestionField(widget.logic.state.searchFieldFocusNode);
                      widget.logic.draftController.value = value;
                    }
                  },
                ),
                SearchHistorySection(
                  logic: widget.logic,
                  draft: widget.draft,
                  preview: true,
                  onUse: widget.onSetDraft,
                  onAppend: (raw) => widget.onSetDraft('${widget.draft.trimRight()} ${raw.trimLeft()}'),
                  presentDialog: widget.presentHistoryDialog,
                ),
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

  Widget _savedRow(QuickSearchEntry entry) {
    final config = entry.config;
    final summary = [
      if (config.keyword?.trim().isNotEmpty ?? false) config.keyword!,
      for (final filter in ActiveSearchFilter.fromConfig(config)) macosSearchFilterLabel(filter, config),
    ].join(' · ');
    return ListTile(
      key: ValueKey('macos-search-saved-${entry.name}'),
      leading: const Icon(Icons.bookmark_outline, size: 18),
      title: Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: summary.isEmpty ? null : Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: () => widget.onOpenSaved(entry.name, config),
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
          openGalleryImageLink(image!);
        }
      },
    );
  }
}
