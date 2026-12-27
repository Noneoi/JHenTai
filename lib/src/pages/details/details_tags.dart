import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../database/database.dart';
import '../../enum/eh_namespace.dart';
import '../../model/gallery_tag.dart';
import '../../model/search_config.dart';
import '../../model/search_tag.dart';
import '../../service/local_tag_subscription_service.dart';
import '../../setting/preference_setting.dart';
import '../../utils/search_util.dart';
import '../../widget/eh_tag.dart';
import '../../widget/selected_tag_search_actions.dart';

class DetailsTags extends StatefulWidget {
  const DetailsTags({super.key, required this.tags, required this.onShowMenu, this.onSearchSelected, this.selection});

  final DetailsTagSelection? selection;

  final Map<String, List<GalleryTag>> tags;
  final ValueChanged<GalleryTag> onShowMenu;
  final ValueChanged<SearchConfig>? onSearchSelected;

  @override
  State<DetailsTags> createState() => _DetailsTagsState();
}

class DetailsTagSelection {
  final selected = <SearchTagIdentity, TagData>{};
  bool selecting = false;
  LocalTagSearchIssue? issue;
}

class _DetailsTagsState extends State<DetailsTags> {
  late final _selection = widget.selection ?? DetailsTagSelection();

  void _tap(GalleryTag tag) {
    final data = tag.tagData;
    if (!_selection.selecting) {
      newSearch(keyword: data.toSearchKeyword(), forceNewRoute: true);
      return;
    }
    final identity = data.searchIdentity;
    setState(() {
      if (identity == null) {
        _selection.issue = LocalTagSearchIssue.invalidTag;
        return;
      }
      _selection.issue = null;
      if (_selection.selected.remove(identity) != null) {
        return;
      }
      // Expand aliases only for this search. Keep the original key spelling and translation.
      final term = data.copyWith(namespace: identity.namespace);
      _selection.issue = localTagSubscriptionService.buildSearch([..._selection.selected.values, term]).issue;
      if (_selection.issue == null) {
        _selection.selected[identity] = term;
      }
    });
  }

  void _cancel() {
    setState(() {
      _selection.selecting = false;
      _selection.selected.clear();
      _selection.issue = null;
    });
  }

  void _submit() {
    final config = localTagSubscriptionService.buildSearch(_selection.selected.values).config;
    if (config != null) {
      _cancel();
      widget.onSearchSelected!(config);
    }
  }

  @override
  Widget build(BuildContext context) {
    final showTagStatus = preferenceSetting.showGalleryTagVoteStatus.isTrue;
    final mac = widget.onSearchSelected != null;
    final rows = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final entry in widget.tags.entries)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildCategoryTag(context, entry.key),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(spacing: 5, runSpacing: 5, children: [
                  for (final tag in entry.value)
                    EHTag(
                      tag: tag,
                      selected: _selection.selecting ? _selection.selected.containsKey(tag.tagData.searchIdentity) : null,
                      onTap: _tap,
                      onSecondaryTap: widget.onShowMenu,
                      onLongPress: widget.onShowMenu,
                      showTagStatus: showTagStatus,
                    ),
                ]),
              ),
            ],
          ).marginOnly(top: mac ? 6 : 10),
      ],
    );
    if (!mac) {
      return rows;
    }
    return LayoutBuilder(builder: (context, constraints) {
      if (!_selection.selecting && constraints.maxWidth >= MediaQuery.textScalerOf(context).scale(500)) {
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: rows), _buildActions()]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [_buildActions(), rows]);
    });
  }

  Widget _buildActions() {
    if (!_selection.selecting) {
      return TextButton.icon(
        onPressed: () => setState(() => _selection.selecting = true),
        icon: const Icon(Icons.checklist_rounded),
        label: Text('selectMultipleTags'.tr),
      );
    }
    return SelectedTagSearchActions(
      count: _selection.selected.length,
      issue: _selection.issue,
      onSearch: _selection.selected.isEmpty ? null : _submit,
      onCancel: _cancel,
    );
  }

  Widget _buildCategoryTag(BuildContext context, String category) {
    final translation = preferenceSetting.enableTagZHTranslation.isTrue ? EHNamespace.findNameSpaceFromDescOrAbbr(category)?.chineseDesc : null;
    if (widget.onSearchSelected != null) {
      return SizedBox(
        width: MediaQuery.textScalerOf(context).scale(64).clamp(64.0, 104.0),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(translation ?? category, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
      );
    }
    return EHTag(
      tag: GalleryTag(
        tagData: TagData(
          namespace: 'rows',
          key: category,
          tagName: translation,
        ),
      ),
      addNameSpaceColor: true,
    );
  }
}
