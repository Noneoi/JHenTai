import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../config/ui_config.dart';
import '../../model/tab_bar_icon.dart';
import '../../network/eh_request.dart';
import '../../routes/routes.dart';
import '../../service/read_later_service.dart';
import '../../setting/advanced_setting.dart';
import '../../setting/style_setting.dart';
import '../../utils/route_util.dart';
import '../../utils/snack_util.dart';
import '../../widget/eh_gallery_collection.dart';
import '../../widget/eh_gallery_list_card_.dart';
import '../details/details_page_logic.dart';
import '../layout/home_tab_scope.dart';
import '../layout/local_list_state.dart';

class ReadLaterPage extends StatefulWidget {
  const ReadLaterPage({super.key});

  static TabBarIcon tab({bool enterNewRoute = false}) => TabBarIcon(
        name: TabBarIconNameEnum.readLater,
        routeName: Routes.readLater,
        selectedIcon: const Icon(Icons.bookmarks),
        unselectedIcon: const Icon(Icons.bookmarks_outlined),
        page: () => const ReadLaterPage(),
        shouldRender: false,
        enterNewRoute: enterNewRoute,
      );

  @override
  State<ReadLaterPage> createState() => _ReadLaterPageState();
}

class _ReadLaterPageState extends LocalListState<ReadLaterPage> {
  _ReadLaterPageState() : super(Routes.readLater, readLaterService);

  final _removing = <String>{};
  Future<List<ReadLaterEntry>>? _entries;
  List<ReadLaterEntry>? _displayed;
  bool _showingInfo = false;

  @override
  void reload() => setState(() => _entries = null);

  void _open(ReadLaterEntry entry) {
    // A disabled remove button lets its enclosing card receive taps.
    if (!isVisible || _removing.contains(entry.galleryUrl.url)) {
      return;
    }
    final route = currentRightRoute;
    final current = route?.settings.arguments;
    if (current is ReadLaterDetailsPageArgument) {
      if (current.galleryUrl.url == entry.galleryUrl.url) {
        return;
      }
      // Keep one Read Later detail above the page that was open before browsing.
      if (isHomeTab && styleSetting.isInDesktopLayout && route != null && route.isCurrent && route.settings.name == Routes.details) {
        offRoute<void>(Routes.details, arguments: ReadLaterDetailsPageArgument(entry), preventDuplicates: false);
        return;
      }
    }
    toRoute<void>(Routes.details, arguments: ReadLaterDetailsPageArgument(entry), offAllBefore: false, preventDuplicates: !isHomeTab);
  }

  Future<void> _remove(ReadLaterEntry entry) async {
    final url = entry.galleryUrl.url;
    if (!isVisible || _removing.contains(url)) {
      return;
    }
    setState(() => _removing.add(url));
    try {
      final removed = await readLaterService.remove(url);
      if (!removed && mounted && isVisible) {
        reload();
      }
    } catch (_) {
      if (mounted && isVisible) {
        snack('readLater'.tr, 'readLaterUpdateFailed'.tr);
      }
    } finally {
      if (mounted) {
        setState(() => _removing.remove(url));
      }
    }
  }

  Future<void> _showInfo(ReadLaterEntry entry) async {
    if (!isVisible || _showingInfo) {
      return;
    }
    _showingInfo = true;
    try {
      await showDialog<void>(
        context: context,
        requestFocus: true,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text('galleryInformation'.tr),
          content: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SelectableText(entry.title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 16),
            SelectableText(entry.galleryUrl.url),
          ]),
          actions: [
            TextButton(autofocus: true, onPressed: () => Navigator.pop(context), child: Text(MaterialLocalizations.of(context).closeButtonLabel)),
          ],
        ),
      );
    } finally {
      _showingInfo = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // A home tab remains mounted offstage. Rebuild on departure as well
    // as activation, retaining the scroll controller and all row extents.
    final tab = HomeTabScope.of(context);
    return tab == null ? _buildPage() : ListenableBuilder(listenable: tab, builder: (_, __) => _buildPage());
  }

  Widget _buildPage() {
    // Start the read when the builder can subscribe, including after a retry.
    return FutureBuilder<List<ReadLaterEntry>>(
      future: _entries ??= isActive ? readLaterService.listEntries() : null,
      builder: (context, snapshot) => Scaffold(
        appBar: AppBar(
            titleSpacing: 8, title: LayoutBuilder(builder: (context, space) => _buildTitle(context, space.maxWidth < 140 ? 0 : snapshot.data?.length ?? 0))),
        body: SafeArea(child: _buildBody(context, snapshot)),
      ),
    );
  }

  Widget _buildBody(BuildContext context, AsyncSnapshot<List<ReadLaterEntry>> snapshot) {
    // Retain the same images behind our own dialog and during an in-place
    // refresh. A hidden tab loses permission to load even the retained rows.
    final tab = HomeTabScope.of(context);
    final visible = isVisible;
    if (visible && snapshot.connectionState == ConnectionState.done) {
      _displayed = snapshot.data;
    } else if ((!_showingInfo && !visible) || (tab != null && tab.value != Routes.readLater)) {
      _displayed = null;
    }
    if (snapshot.connectionState == ConnectionState.done && snapshot.hasError) {
      return _buildMessage(context, failed: true);
    }
    final entries = snapshot.data;
    if (entries == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (entries.isEmpty) {
      return _buildMessage(context);
    }
    final showCovers = identical(_displayed, entries);
    return LayoutBuilder(builder: (context, constraints) {
      return buildList(
        itemCount: entries.length,
        itemBuilder: (context, index) {
          final entry = entries[index];
          final url = entry.galleryUrl.url;
          return _ReadLaterTile(
            key: ValueKey(url),
            entry: entry,
            width: constraints.maxWidth,
            showCovers: showCovers,
            onOpen: () => _open(entry),
            onInfo: () => _showInfo(entry),
            onRemove: _removing.contains(url) ? null : () => _remove(entry),
          );
        },
      );
    });
  }

  Widget _buildTitle(BuildContext context, int count) {
    final theme = Theme.of(context);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Flexible(
        child: Text('readLater'.tr,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium?.copyWith(fontSize: 18, fontWeight: FontWeight.w600)),
      ),
      if (count > 0) ...[
        const SizedBox(width: 8),
        Container(
          constraints: const BoxConstraints(minWidth: 22),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: ShapeDecoration(color: theme.colorScheme.primaryContainer, shape: const StadiumBorder()),
          child: Text('$count', textAlign: TextAlign.center, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onPrimaryContainer)),
        ),
      ],
    ]);
  }

  Widget _buildMessage(BuildContext context, {bool failed = false}) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 20),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.textScalerOf(context).scale(164)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(failed ? Icons.error_outline_rounded : Icons.bookmark_add_outlined, size: 42, color: theme.colorScheme.primary),
            const SizedBox(height: 14),
            Text(
              failed ? 'readLaterLoadFailed'.tr : 'readLaterEmpty'.tr,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.55),
            ),
            if (failed) ...[
              const SizedBox(height: 10),
              LayoutBuilder(builder: (context, constraints) {
                if (constraints.maxWidth < 140) {
                  return TextButton(onPressed: reload, child: Text('refresh'.tr, textAlign: TextAlign.center));
                }
                return TextButton.icon(onPressed: reload, icon: const Icon(Icons.refresh), label: Text('refresh'.tr));
              }),
            ],
          ]),
        ),
      ),
    );
  }
}

class _ReadLaterTile extends StatelessWidget {
  const _ReadLaterTile(
      {super.key, required this.entry, required this.width, required this.showCovers, required this.onOpen, required this.onInfo, required this.onRemove});

  final ReadLaterEntry entry;
  final double width;
  bool get compact => width < 300;
  final bool showCovers;
  final VoidCallback onOpen;
  final VoidCallback onInfo;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final address = entry.galleryUrl;
    final site = address.isEH ? 'EH' : 'EX';
    final source = Wrap(spacing: 4, alignment: compact ? WrapAlignment.center : WrapAlignment.start, children: [
      for (final label in [site, '#${address.gid}'])
        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    ]);

    Widget action(IconData icon, String label, VoidCallback? run) => Semantics(
          label: '${entry.title}, $site #${address.gid}',
          child: galleryCardAction(
            context,
            tooltip: label.tr,
            icon: icon,
            onPressed: run,
            compact: UIConfig.isMacOS && width >= 360,
            destructive: icon == Icons.bookmark_remove_outlined,
          ),
        );
    final actions = Wrap(alignment: WrapAlignment.end, spacing: 4, runSpacing: 4, children: [
      action(Icons.info_outline_rounded, 'galleryInformation', onInfo),
      action(Icons.bookmark_remove_outlined, 'removeFromReadLater', onRemove),
    ]);

    return Obx(() {
      // Cookie replacement can precede (or omit) a user-setting change.
      final session = address.isEH ? null : (ehRequest.favoriteSessionRevision.value, ehRequest.ranklistAccountRevision.value);
      final hidden = advancedSetting.inNoImageMode.value;
      final card = EHGalleryListCard(
        key: ValueKey(session),
        gallery: entry.gallery,
        listMode: ListMode.listWithTags,
        downloaded: false,
        savedSource: source,
        showCover: showCovers && !hidden,
        handleTapCard: (_) => onOpen(),
        handleSecondaryTapCard: (_, __) => onInfo(),
        quickAction: actions,
      );
      if (!compact) {
        return EHGalleryListItem(card: card);
      }

      // The Mac splitter can leave just 100 logical pixels. Keep the
      // actions below the artwork, outside the region that opens the book.
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
        child: Material(
          color: theme.brightness == Brightness.dark ? theme.colorScheme.surfaceContainerLow : theme.colorScheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(12),
          child: Column(children: [
            InkWell(
              onTap: onOpen,
              onSecondaryTap: onInfo,
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
                  child: Column(children: [
                    ClipRRect(borderRadius: BorderRadius.circular(6), child: card.buildGalleryCardCover(context, width: 64, height: 96)),
                    const SizedBox(height: 8),
                    Text(entry.title,
                        maxLines: 3,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    source,
                  ]),
                ),
              ),
            ),
            actions,
          ]),
        ),
      );
    });
  }
}
