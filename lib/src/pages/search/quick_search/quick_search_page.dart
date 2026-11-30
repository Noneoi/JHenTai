import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/utils/search_util.dart';
import '../../../config/ui_config.dart';
import '../search_resume_controls.dart';

class QuickSearchPage extends StatefulWidget {
  final bool automaticallyImplyLeading;
  final ScrollController? scrollController;

  const QuickSearchPage({Key? key, this.automaticallyImplyLeading = false, this.scrollController}) : super(key: key);

  @override
  State<QuickSearchPage> createState() => _QuickSearchPageState();
}

class _QuickSearchPageState extends State<QuickSearchPage> {
  List<QuickSearchEntry>? _dragSnapshot;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text('quickSearch'.tr),
        automaticallyImplyLeading: widget.automaticallyImplyLeading,
        actions: [
          if (UIConfig.isMacOS)
            IconButton(
              key: const ValueKey('quick-search-positions'),
              tooltip: 'savedSearchPositions'.tr,
              icon: const Icon(Icons.bookmarks),
              onPressed: () => showSearchPositions(context),
            ),
          const IconButton(icon: Icon(Icons.add_circle_outline, size: 24), onPressed: handleAddQuickSearch),
        ],
      ),
      body: GetBuilder<QuickSearchService>(
        builder: (_) {
          final entries = quickSearchService.quickSearchEntries;

          if (UIConfig.isMacOS && entries.isEmpty) {
            return Center(child: Padding(padding: const EdgeInsets.all(16), child: Text('noQuickSearches'.tr, textAlign: TextAlign.center)));
          }

          return ReorderableListView.builder(
            scrollController: widget.scrollController,
            itemCount: entries.length,
            onReorderStart: (_) => _dragSnapshot = entries,
            onReorderItem: (oldIndex, newIndex) {
              final snapshot = _dragSnapshot;
              _dragSnapshot = null;
              if (snapshot != null) {
                quickSearchService.reorderQuickSearches(snapshot, oldIndex, newIndex, withinGroup: false);
              }
            },
            padding: const EdgeInsets.only(bottom: 120),
            itemBuilder: (_, int index) => Column(
              key: ValueKey(entries[index].id),
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  dense: true,
                  title: Text(entries[index].name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  trailing: IconButton(
                    icon: const Icon(Icons.settings),
                    onPressed: () => quickSearchService.handleUpdateQuickSearch(entries[index]),
                  ).marginOnly(right: GetPlatform.isDesktop ? 24 : 0),
                  onTap: () {
                    if (UIConfig.isMacOS) {
                      Scaffold.maybeOf(context)?.closeEndDrawer();
                    }
                    newSearch(rewriteSearchConfig: entries[index].config, savedSearchName: entries[index].name, forceNewRoute: true);
                  },
                ),
                const Divider(thickness: 0.7, height: 2),
              ],
            ),
          ).enableMouseDrag();
        },
      ),
    );
  }
}
