import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../model/tab_bar_icon.dart';
import '../../routes/routes.dart';
import '../../service/read_later_service.dart';
import '../../utils/route_util.dart';
import '../../utils/snack_util.dart';
import '../details/details_page_logic.dart';

class ReadLaterPage extends StatefulWidget {
  const ReadLaterPage({super.key});

  static TabBarIcon get shortcut => TabBarIcon(
        name: TabBarIconNameEnum.readLater,
        routeName: Routes.readLater,
        selectedIcon: const Icon(Icons.bookmarks),
        unselectedIcon: const Icon(Icons.bookmarks_outlined),
        page: () => const ReadLaterPage(),
        shouldRender: false,
        enterNewRoute: true,
      );

  @override
  State<ReadLaterPage> createState() => _ReadLaterPageState();
}

class _ReadLaterPageState extends State<ReadLaterPage> {
  final _removing = <String>{};
  Future<List<ReadLaterEntry>>? _entries;
  bool _visible = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = ModalRoute.isCurrentOf(context) == true;
    if (visible && !_visible) {
      _entries = null;
    }
    _visible = visible;
  }

  void _open(ReadLaterEntry entry) {
    if (isRouteVisible(ModalRoute.of(context)!)) {
      toRoute<void>(Routes.details, arguments: ReadLaterDetailsPageArgument(entry), offAllBefore: false);
    }
  }

  Future<void> _remove(ReadLaterEntry entry) async {
    final url = entry.galleryUrl.url;
    if (_removing.contains(url)) {
      return;
    }
    setState(() => _removing.add(url));
    try {
      await readLaterService.remove(url);
      _entries = null;
    } catch (_) {
      if (mounted && isRouteVisible(ModalRoute.of(context)!)) {
        snack('readLater'.tr, 'readLaterUpdateFailed'.tr);
      }
    } finally {
      if (mounted) {
        setState(() => _removing.remove(url));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('readLater'.tr)),
      body: SafeArea(
        child: FutureBuilder<List<ReadLaterEntry>>(
          // Keep one read per visit or edit, including across list scrolling and layout changes.
          future: _entries ??= _visible ? readLaterService.listEntries() : null,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.done && snapshot.hasError) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('readLaterLoadFailed'.tr),
                    TextButton.icon(
                      onPressed: () => setState(() => _entries = null),
                      icon: const Icon(Icons.refresh),
                      label: Text('refresh'.tr),
                    ),
                  ],
                ),
              );
            }
            final entries = snapshot.data;
            if (entries == null) {
              return const Center(child: CircularProgressIndicator());
            }
            if (entries.isEmpty) {
              return Center(child: Padding(padding: const EdgeInsets.all(16), child: Text('readLaterEmpty'.tr, textAlign: TextAlign.center)));
            }
            return ListView.builder(
              itemCount: entries.length,
              itemBuilder: (context, index) {
                final entry = entries[index];
                final url = entry.galleryUrl.url;
                return ListTile(
                  key: ValueKey(url),
                  title: Text(entry.title),
                  subtitle: Text(url, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => _open(entry),
                  trailing: IconButton(
                    tooltip: 'removeFromReadLater'.tr,
                    icon: const Icon(Icons.bookmark_remove_outlined),
                    onPressed: _removing.contains(url) ? null : () => _remove(entry),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
