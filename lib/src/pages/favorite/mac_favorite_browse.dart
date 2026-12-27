import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../config/ui_config.dart';
import '../../consts/eh_consts.dart';
import '../../network/eh_request.dart';
import '../../setting/favorite_setting.dart';
import '../../setting/user_setting.dart';
import '../../widget/loading_state_indicator.dart';
import '../../widget/mac_gallery_query.dart';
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
        style: Theme.of(context).textTheme.bodyMedium,
        textAlignVertical: TextAlignVertical.center,
        decoration: macGalleryQueryDecoration(
          context,
          hint: 'favoriteSiteSearch'.tr,
          onSubmit: enabled ? _submit : null,
          onClear: !enabled || (value.text.isEmpty && (logic.state.searchConfig.keyword?.isEmpty ?? true)) ? null : () => logic.submitFavoriteKeyword(''),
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
    return Wrap(spacing: 5, crossAxisAlignment: WrapCrossAlignment.center, children: [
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
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: Text((category ?? 'favoriteAllCategories').tr, style: Theme.of(context).textTheme.labelLarge)),
            const Icon(Icons.arrow_drop_down),
          ]),
        ),
      ),
      FilterChip(
        label: Text('favoriteTitleOrder'.tr),
        visualDensity: VisualDensity.compact,
        side: BorderSide.none,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
        selected: logic.sortLoadedByTitle,
        onSelected: logic.setSortLoadedByTitle,
      ),
      IconButton(
        tooltip: 'favoriteRandomMatch'.tr,
        icon: const Icon(Icons.shuffle, size: 19),
        onPressed: logic.canOpenRandomLoadedGallery ? logic.openRandomLoadedGallery : null,
      ),
    ]);
  }
}

class MacFavoriteRange extends StatelessWidget {
  const MacFavoriteRange({super.key, required this.logic});

  final FavoritePageLogic logic;

  @override
  Widget build(BuildContext context) {
    final tags = logic.state.searchConfig.computeTagKeywords(withTranslation: false, separator: '  ');
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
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
      ]),
    );
  }
}

class MacFavoriteFolderTitle extends StatelessWidget {
  const MacFavoriteFolderTitle({super.key, required this.title});

  final Widget title;

  @override
  Widget build(BuildContext context) {
    void rename() => showDialog<void>(context: context, builder: (_) => const _FavoriteFolderNamesDialog());
    return LayoutBuilder(builder: (context, constraints) {
      const icon = Icon(Icons.drive_file_rename_outline, size: 18);
      final label = 'renameFavoriteFolders'.tr;
      return Row(children: [
        Flexible(child: title),
        if (userSetting.hasLoggedIn())
          if (constraints.maxWidth < MediaQuery.textScalerOf(context).scale(420))
            IconButton(icon: icon, tooltip: label, onPressed: rename)
          else
            TextButton.icon(icon: icon, label: Text(label), onPressed: rename),
      ]);
    });
  }
}

class _FavoriteFolderNamesDialog extends StatefulWidget {
  const _FavoriteFolderNamesDialog();

  @override
  State<_FavoriteFolderNamesDialog> createState() => _FavoriteFolderNamesDialogState();
}

class _FavoriteFolderNamesDialogState extends State<_FavoriteFolderNamesDialog> {
  final _session = ehRequest.favoriteSession;
  final _settings = EHConsts.EUconfig;
  bool _busy = false;
  String? _message;

  Future<void> _run({required bool refresh}) async {
    final session = _session;
    if (_busy || session == null || session != ehRequest.favoriteSession) {
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    bool success;
    try {
      success = refresh ? await ehRequest.favoriteWrites.refreshCounts(session) : await launchUrlString(_settings, mode: LaunchMode.externalApplication);
    } on Exception {
      success = false;
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _message = switch ((refresh, success)) {
          (true, true) => 'favoriteNamesRefreshed',
          (true, false) => 'favoriteNamesRefreshFailed',
          (false, false) => 'favoriteSettingsOpenFailed',
          (false, true) => null,
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        final current = ehRequest.favoriteSession;
        final valid = current != null && current == _session;
        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(16),
          title: Text('renameFavoriteFolders'.tr),
          content: SizedBox(
            width: 400,
            child: !valid
                ? Text((current == null ? 'needLoginToOperate' : 'favoriteSourceChanged').tr)
                : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text('favoriteFolderNamesHint'.trParams({'site': Uri.parse(_settings).host, 'refresh': 'refreshFavoriteNames'.tr})),
                    TextButton.icon(
                      onPressed: _busy ? null : () => _run(refresh: false),
                      icon: const Icon(Icons.open_in_new),
                      label: Text('siteSetting'.tr),
                    ),
                    if (_busy) const LinearProgressIndicator(),
                    if (_message case final message?) Semantics(liveRegion: true, child: Text(message.tr)),
                    for (final (index, name) in favoriteSetting.favoriteTagNames.indexed)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(children: [
                          Icon(Icons.favorite, size: 16, color: UIConfig.favoriteTagColor[index]),
                          const SizedBox(width: 8),
                          Expanded(child: Text('$index · $name')),
                        ]),
                      ),
                  ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(MaterialLocalizations.of(context).closeButtonLabel)),
            if (valid)
              FilledButton.icon(
                onPressed: _busy ? null : () => _run(refresh: true),
                icon: const Icon(Icons.refresh),
                label: Text('refreshFavoriteNames'.tr),
              ),
          ],
        );
      });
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
