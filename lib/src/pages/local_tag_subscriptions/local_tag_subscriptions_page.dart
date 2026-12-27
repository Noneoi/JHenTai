import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../database/database.dart';
import '../../model/search_config.dart';
import '../../model/tab_bar_icon.dart';
import '../../routes/routes.dart';
import '../../service/local_tag_subscription_service.dart';
import '../../setting/style_setting.dart';
import '../../utils/search_util.dart';
import '../../utils/snack_util.dart';
import '../../widget/selected_tag_search_actions.dart';
import '../layout/local_list_state.dart';

class LocalTagSubscriptionsPage extends StatefulWidget {
  const LocalTagSubscriptionsPage({super.key});

  static TabBarIcon tab({bool enterNewRoute = false}) => TabBarIcon(
        name: TabBarIconNameEnum.localTagSubscriptions,
        routeName: Routes.localTagSubscriptions,
        selectedIcon: const Icon(Icons.local_offer),
        unselectedIcon: const Icon(Icons.local_offer_outlined),
        page: () => const LocalTagSubscriptionsPage(),
        shouldRender: false,
        enterNewRoute: enterNewRoute,
      );

  @override
  State<LocalTagSubscriptionsPage> createState() => _LocalTagSubscriptionsPageState();
}

class _LocalTagSubscriptionsPageState extends LocalListState<LocalTagSubscriptionsPage> {
  _LocalTagSubscriptionsPageState() : super(Routes.localTagSubscriptions, localTagSubscriptionService);

  List<TagData>? _tags;
  final _selected = <TagData>{};
  final _removing = <TagData>{};
  bool _reading = false;
  bool _readFailed = false;
  int _readVersion = 0;

  @override
  Future<void> reload() async {
    final version = ++_readVersion;
    setState(() => _reading = true);
    try {
      final tags = await localTagSubscriptionService.listTags();
      if (mounted && version == _readVersion) {
        setState(() {
          _tags = tags;
          _selected.retainAll(tags);
          _readFailed = false;
          _reading = false;
        });
      }
    } catch (_) {
      if (mounted && version == _readVersion) {
        setState(() {
          _readFailed = true;
          _reading = false;
        });
      }
    }
  }

  Future<void> _remove(TagData tag) async {
    if (!isVisible || _removing.contains(tag)) {
      return;
    }
    setState(() => _removing.add(tag));
    try {
      final removed = await localTagSubscriptionService.remove(tag);
      if (!removed && mounted && isVisible) {
        await reload();
      }
    } catch (_) {
      if (mounted && isVisible) {
        snack('localTagSubscriptions'.tr, 'localTagUpdateFailed'.tr);
      }
    } finally {
      if (mounted) {
        setState(() => _removing.remove(tag));
      }
    }
  }

  void _search(SearchConfig config) {
    if (!isVisible) {
      return;
    }
    if (!isHomeTab && styleSetting.isInDesktopLayout) {
      // Results open in a tab in the left column.
      Navigator.of(context).pop();
    }
    newSearch(rewriteSearchConfig: config, forceNewRoute: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('localTagSubscriptions'.tr)),
      body: SafeArea(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_readFailed) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('localTagLoadFailed'.tr, textAlign: TextAlign.center),
          TextButton.icon(onPressed: _reading ? null : reload, icon: const Icon(Icons.refresh), label: Text('refresh'.tr)),
        ]),
      );
    }
    final tags = _tags;
    if (tags == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (tags.isEmpty) {
      return Center(child: Padding(padding: const EdgeInsets.all(16), child: Text('localTagEmpty'.tr, textAlign: TextAlign.center)));
    }
    final search = localTagSubscriptionService.buildSearch(_selected);
    final config = search.config;
    return Column(children: [
      Expanded(child: buildList(itemCount: tags.length, itemBuilder: (_, index) => _buildRow(tags[index]))),
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.all(12),
        child: SelectedTagSearchActions(
          count: _selected.length,
          issue: search.issue,
          onSearch: config != null && !_reading && _removing.isEmpty ? () => _search(config) : null,
        ),
      ),
    ]);
  }

  Widget _buildRow(TagData tag) {
    final raw = '${tag.namespace}:${tag.key}';
    final display = '${tag.translatedNamespace ?? tag.namespace}:${tag.tagName ?? tag.key}';
    final removing = _removing.contains(tag);
    return Row(key: ValueKey(raw), children: [
      Expanded(
        child: CheckboxListTile(
          controlAffinity: ListTileControlAffinity.leading,
          title: Tooltip(message: raw, child: Text(display, maxLines: 2, overflow: TextOverflow.ellipsis)),
          subtitle: raw == display ? null : Text(raw, maxLines: 2, overflow: TextOverflow.ellipsis),
          value: _selected.contains(tag),
          onChanged: removing ? null : (value) => setState(() => value == true ? _selected.add(tag) : _selected.remove(tag)),
        ),
      ),
      IconButton(
        tooltip: 'localTagRemove'.tr,
        onPressed: removing ? null : () => _remove(tag),
        icon: const Icon(Icons.delete_outline),
      ),
      const SizedBox(width: 8),
    ]);
  }
}
