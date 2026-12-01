import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../enum/eh_namespace.dart';
import '../../model/search_tag.dart';
import '../../service/tag_translation_service.dart';
import '../../setting/preference_setting.dart';
import '../../widget/search_tag_highlight.dart';
import '../../widget/tag_translation_actions.dart';
import 'search_tag_suggestions.dart';

/// Desktop text fields may select all on focus. Finish that change before placing the caret.
void focusSearchSuggestionField(FocusNode field) {
  field.requestFocus();
  FocusManager.instance.applyFocusChangesIfNeeded();
}

/// The same ranked rows and lookup actions in the search pane and the filter editor.
class MacosTagSuggestionList extends StatefulWidget {
  const MacosTagSuggestionList({
    super.key,
    required this.controller,
    required this.onSelect,
    this.firstMatchFocus,
    this.history,
  });

  final MacosTagSuggestionsController controller;
  final ValueChanged<TagAutoCompletionMatch> onSelect;
  final FocusNode? firstMatchFocus;
  final Widget? history;

  @override
  State<MacosTagSuggestionList> createState() => _MacosTagSuggestionListState();
}

class _MacosTagSuggestionListState extends State<MacosTagSuggestionList> {
  bool _choosingNamespace = false;
  TagAutoCompletionMatch? _inspectedTag;
  final _actionsKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final rows = controller.matches;
        if (!controller.hasSuggestionsPanel) {
          return widget.history ?? const SliverToBoxAdapter();
        }
        return SliverMainAxisGroup(slivers: [
          SliverToBoxAdapter(child: _actions(controller)),
          if (_choosingNamespace) SliverToBoxAdapter(child: _namespaces()),
          if (widget.history != null) widget.history!,
          SliverList.builder(
            itemCount: rows.length,
            itemBuilder: (context, index) => _tagRow(context, rows[index], index == 0 ? widget.firstMatchFocus : null),
          ),
          if (controller.hasMoreLocal)
            SliverToBoxAdapter(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: controller.showMoreLocal,
                  icon: const Icon(Icons.expand_more),
                  label: Text('moreSuggestedLocalTags'.tr),
                ),
              ),
            ),
        ]);
      },
    );
  }

  Widget _actions(MacosTagSuggestionsController controller) {
    final (icon, label) = switch (controller.siteStatus) {
      TagSuggestionSiteStatus.idle => (Icons.travel_explore, 'lookupSiteTagSuggestions'),
      TagSuggestionSiteStatus.loading => (Icons.sync, 'lookingUpSiteTags'),
      TagSuggestionSiteStatus.complete => (Icons.check, 'siteTagsChecked'),
      TagSuggestionSiteStatus.failed => (Icons.cloud_off_outlined, 'siteTagLookupFailed'),
      TagSuggestionSiteStatus.rateLimited => (Icons.hourglass_empty, 'favoriteRateLimited'),
    };
    final priorities = preferenceSetting.tagSuggestionNamespacePriorities.value;
    final priorityLabel = 'tagSuggestionNamespacePriority'.tr;
    return Padding(
      key: _actionsKey,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Flexible(
            child: Semantics(
              liveRegion: controller.siteStatus != TagSuggestionSiteStatus.idle,
              child: TextButton.icon(
                key: const ValueKey('macos-lookup-site-tags'),
                onPressed: controller.canLookupSite ? controller.lookupSite : null,
                icon: Icon(icon, size: 17),
                label: Text(label.tr),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('macos-tag-namespace-priority'),
            tooltip: priorities.isEmpty ? priorityLabel : '$priorityLabel · ${priorities.map((ns) => ns.desc.tr).join(' / ')}',
            isSelected: _choosingNamespace,
            icon: const Icon(Icons.low_priority, size: 19),
            onPressed: () => setState(() => _choosingNamespace = !_choosingNamespace),
          ),
        ],
      ),
    );
  }

  Widget _namespaces() => Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('tagSuggestionNamespacePriority'.tr, style: Theme.of(context).textTheme.labelMedium),
            Obx(() {
              final priorities = preferenceSetting.tagSuggestionNamespacePriorities.value;
              return Wrap(
                spacing: 4,
                children: [
                  for (final namespace in [null, ...EHNamespace.values.where((n) => n != EHNamespace.rows)])
                    ChoiceChip(
                      label: Text((namespace?.desc ?? 'default').tr),
                      selected: namespace == null ? priorities.isEmpty : priorities.contains(namespace),
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        preferenceSetting.saveTagSuggestionNamespacePriorities([if (namespace != null) namespace]);
                        setState(() => _choosingNamespace = false);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          final header = _actionsKey.currentContext;
                          if (header != null) {
                            Scrollable.ensureVisible(header, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
                          }
                        });
                      },
                    ),
                ],
              );
            }),
          ],
        ),
      );

  Widget _tagRow(BuildContext context, SearchTagSuggestion row, FocusNode? firstMatchFocus) {
    final match = row.match;
    final tag = match.tagData;
    final identity = tag.searchIdentity!;
    final theme = Theme.of(context);
    final title = theme.textTheme.bodyMedium;
    final subtitle = theme.textTheme.bodySmall;
    final highlight = theme.colorScheme.primary;
    final local = row.source == TagSuggestionSource.local;
    final canInspect = tag.tagName?.trim().isNotEmpty != true && TagTranslationActions.canInspect(tag);
    final inspecting = canInspect && _inspectedTag == match;
    final tile = ListTile(
      key: ValueKey('macos-search-tag-${identity.namespace}:${identity.key}'),
      focusNode: firstMatchFocus,
      dense: true,
      visualDensity: VisualDensity.compact,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      minLeadingWidth: 18,
      horizontalTitleGap: 8,
      leading: Tooltip(message: (local ? 'local' : 'site').tr, child: Icon(local ? Icons.tag : Icons.public, size: 17)),
      title: highlightRawTag(context, match, title, title?.copyWith(color: highlight, fontWeight: FontWeight.bold), singleLine: true),
      subtitle: tag.tagName?.isNotEmpty == true
          ? highlightTranslatedTag(context, match, subtitle, subtitle?.copyWith(color: highlight, fontWeight: FontWeight.bold), singleLine: true)
          : null,
      trailing: canInspect
          ? IconButton(
              tooltip: 'originalSearchTag'.tr,
              icon: const Icon(Icons.info_outline, size: 18),
              isSelected: inspecting,
              onPressed: () => setState(() => _inspectedTag = inspecting ? null : match),
            )
          : null,
      onTap: () => widget.onSelect(match),
    );
    if (!canInspect) {
      return tile;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tile,
        if (inspecting) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SelectableText(tag.key),
          ),
          TagTranslationActions(key: ValueKey(tag.libraryIdentity), tag: tag),
        ],
      ],
    );
  }
}
