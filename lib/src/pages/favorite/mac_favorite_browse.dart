import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../setting/user_setting.dart';
import '../../widget/loading_state_indicator.dart';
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
