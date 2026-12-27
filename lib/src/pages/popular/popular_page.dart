import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../config/ui_config.dart';
import '../../widget/eh_gallery_collection.dart';
import '../../widget/loading_state_indicator.dart';
import '../base/base_page.dart';
import '../base/mac_gallery_scroll_paging.dart';
import 'popular_page_logic.dart';
import 'popular_page_state.dart';

class PopularPage extends BasePage<PopularPageLogic, PopularPageState> {
  const PopularPage({
    Key? key,
    bool showMenuButton = false,
    bool showTitle = false,
    String? name,
  }) : super(
          key: key,
          showMenuButton: showMenuButton,
          showTitle: showTitle,
          showJumpButton: false,
          showScroll2TopButton: true,
          name: name,
        );

  @override
  PopularPageLogic get logic => Get.isRegistered<PopularPageLogic>() ? Get.find<PopularPageLogic>() : Get.put(PopularPageLogic(), permanent: true);

  @override
  PopularPageState get state => Get.find<PopularPageLogic>().state;

  @override
  bool get hasAppBar => UIConfig.isMacOS || super.hasAppBar;

  @override
  AppBar? buildAppBar(BuildContext context) {
    if (!UIConfig.isMacOS) {
      return super.buildAppBar(context);
    }
    final hidden = logic.hiddenCategories;
    final label = hidden.isEmpty ? 'popularHide'.tr : 'popularHidden'.trParams({'count': '${hidden.length}'});
    final hint = [if (hidden.isNotEmpty) hidden.join(' · '), 'popularHideScope'.tr].join('\n');
    void open() => _showCategories(context);
    return AppBar(
      toolbarHeight: 46,
      leading: showMenuButton ? buildAppBarMenuButton(context) : null,
      centerTitle: false,
      titleSpacing: showMenuButton ? 0 : 12,
      title: LayoutBuilder(builder: (context, constraints) {
        final compact = constraints.maxWidth < MediaQuery.textScalerOf(context).scale(286);
        return Row(children: [
          Expanded(child: Text(name ?? 'popular'.tr, style: Theme.of(context).textTheme.titleMedium)),
          if (compact)
            IconButton(
              tooltip: '$label\n$hint',
              onPressed: open,
              icon: Badge.count(count: hidden.length, isLabelVisible: hidden.isNotEmpty, child: const Icon(Icons.filter_list)),
            )
          else
            Tooltip(
              message: hint,
              child: TextButton.icon(
                onPressed: open,
                icon: Icon(hidden.isEmpty ? Icons.filter_list : Icons.filter_alt, size: 18),
                label: Text(label),
              ),
            ),
        ]);
      }),
    );
  }

  Future<void> _showCategories(BuildContext context) async {
    final source = logic;
    final selected = {...source.hiddenCategories};
    final choices = {
      ...UIConfig.galleryCategoryColor.keys.where((category) => category != 'Private' && category != 'other'),
      for (final row in state.galleries)
        if (!row.blockedByLocalRules && row.category.isNotEmpty) row.category,
      ...selected,
    };
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(16),
          title: Text('popularHide'.tr),
          content: SizedBox(
            width: 380,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('popularHideScope'.tr),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final category in choices)
                      FilterChip(
                        label: Text(category),
                        selected: selected.contains(category),
                        onSelected: (hide) => setState(() => hide ? selected.add(category) : selected.remove(category)),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: selected.isEmpty ? null : () => setState(selected.clear), child: Text('reset'.tr)),
            TextButton(onPressed: () => Navigator.pop(context), child: Text('cancel'.tr)),
            FilledButton(onPressed: () => Navigator.pop(context, selected), child: Text('OK'.tr)),
          ],
        ),
      ),
    );
    if (result != null && context.mounted) {
      await source.hideCategories(result);
    }
  }

  @override
  VoidCallback? get autoLoadMore => UIConfig.isMacOS ? null : super.autoLoadMore;

  @override
  Widget buildGalleryResults(BuildContext context, {GalleryCardBuilder? decorateCard}) {
    if (!UIConfig.isMacOS || (state.galleries.isEmpty && state.nextGid == null)) {
      return super.buildGalleryResults(context, decorateCard: decorateCard);
    }
    final empty = logic.visibleGalleries.isEmpty;
    final view = buildScrollView([
      buildPullDownIndicator(),
      if (!empty) buildGalleryCollection(context, decorateCard: decorateCard),
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, empty ? 48 : 12, 12, 40),
          child: Column(
            children: [
              if (empty) ...[
                Text((state.galleries.isEmpty ? 'noData' : 'popularAllHidden').tr, textAlign: TextAlign.center),
                if (logic.hiddenCategories.isNotEmpty) TextButton(onPressed: () => logic.hideCategories({}), child: Text('popularShowAll'.tr)),
              ],
              if (!empty || state.nextGid != null)
                GetBuilder<PopularPageLogic>(
                  global: false,
                  init: logic,
                  id: logic.loadingStateId,
                  builder: (_) => LoadingStateIndicator(
                    loadingState: state.loadingState,
                    errorTapCallback: logic.loadMore,
                    idleWidgetBuilder: () => TextButton.icon(
                      onPressed: logic.loadNextPage,
                      icon: const Icon(Icons.expand_more),
                      label: Text('popularNextPage'.tr),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ]);
    return state.nextGid == null ? view : MacGalleryScrollPaging(logic: logic, child: view);
  }
}
