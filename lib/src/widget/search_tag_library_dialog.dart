import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../config/ui_config.dart';
import '../database/database.dart';
import '../enum/eh_namespace.dart';
import '../model/search_tag.dart';
import '../service/tag_translation_service.dart';

/// Returns only new selections. Conditions already in the editor keep their operators.
class SearchTagLibraryDialog extends StatefulWidget {
  const SearchTagLibraryDialog({super.key, required this.configured});

  final Set<SearchTagIdentity> configured;

  @override
  State<SearchTagLibraryDialog> createState() => _SearchTagLibraryDialogState();
}

class _SearchTagLibraryDialogState extends State<SearchTagLibraryDialog> {
  final _selected = <SearchTagIdentity, TagData>{};
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late Future<List<String>> _namespaces;
  late final Worker _libraryChanges;
  String? _namespace;
  String? _text = '';
  TextEditingValue _previousInput = TextEditingValue.empty;
  Timer? _typing;

  @override
  void initState() {
    super.initState();
    _namespaces = tagTranslationService.browseTagNamespaces();
    _libraryChanges = ever(tagTranslationService.timeStamp, (stamp) {
      if (stamp != null) {
        _reload();
      }
    });
    _input.addListener(_textChanged);
  }

  void _reload() {
    if (_scroll.hasClients) {
      _scroll.jumpTo(0);
    }
    setState(() => _namespaces = tagTranslationService.browseTagNamespaces());
  }

  bool get _composing => _input.value.isComposingRangeValid && !_input.value.composing.isCollapsed;

  void _textChanged() {
    final previous = _previousInput;
    final value = _previousInput = _input.value;
    if (value.text == previous.text && value.composing == previous.composing) {
      return;
    }
    _typing?.cancel();
    if (_text != null) {
      setState(() => _text = null);
    }
    if (_composing) {
      return;
    }
    _typing = Timer(const Duration(milliseconds: 180), () {
      if (_scroll.hasClients) {
        _scroll.jumpTo(0);
      }
      setState(() => _text = value.text);
    });
  }

  @override
  void dispose() {
    _typing?.cancel();
    _libraryChanges.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: SizedBox(
        width: 430,
        height: 530,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text('browseLocalSearchTags'.tr, style: Theme.of(context).textTheme.titleMedium),
            ),
            Expanded(
              child: FutureBuilder<List<String>>(
                future: _namespaces,
                builder: _buildLibrary,
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: OverflowBar(
                alignment: MainAxisAlignment.end,
                children: [
                  TextButton(onPressed: () => Navigator.pop(context), child: Text('cancel'.tr)),
                  TextButton(
                    onPressed: _selected.isEmpty ? null : () => Navigator.pop(context, _selected.values.toList()),
                    child: Text('addSearchTagsCount'.trParams({'count': '${_selected.length}'})),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLibrary(BuildContext context, AsyncSnapshot<List<String>> snapshot) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const Center(child: CircularProgressIndicator.adaptive());
    }
    if (snapshot.hasError) {
      return Center(child: TextButton(onPressed: _reload, child: Text('reload'.tr)));
    }
    final names = snapshot.requireData;
    if (names.isEmpty) {
      final installed = tagTranslationService.timeStamp.value != null;
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
            child: Text(installed ? 'noLocalSearchTags'.tr : 'searchTagLibraryNotInstalled'.trParams({'setting': 'enableTagZHTranslation'.tr}),
                textAlign: TextAlign.center)),
      );
    }
    final namespace = names.contains(_namespace) ? _namespace! : names.first;
    return CustomScrollView(
      controller: _scroll,
      scrollBehavior: UIConfig.scrollBehaviourWithScrollBarWithMouse,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  key: ValueKey(namespace),
                  initialValue: namespace,
                  isExpanded: true,
                  menuMaxHeight: 280,
                  decoration: InputDecoration(isDense: true, labelText: 'searchTagNamespace'.tr),
                  items: [
                    for (final name in names)
                      DropdownMenuItem(
                        value: name,
                        child: Text((EHNamespace.findNameSpaceFromDescOrAbbr(name)?.desc ?? name).tr, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (name) => setState(() => _namespace = name),
                ),
                Actions(
                  // AppKit can deliver Escape through cancelOperation: after dispatching the key.
                  actions: {
                    DismissIntent: CallbackAction<DismissIntent>(onInvoke: (intent) => _composing ? null : Actions.maybeInvoke(context, intent)),
                  },
                  child: TextField(
                    controller: _input,
                    onEditingComplete: () {},
                    decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: 'searchLocalTagNames'.tr),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_text case final text?)
          _TagRows(
            key: ValueKey((namespace, text, _namespaces)),
            namespace: namespace,
            text: text,
            configured: widget.configured,
            selected: _selected,
            onToggle: (tag, checked) => setState(() {
              if (checked) {
                _selected[tag.libraryIdentity] = tag;
              } else {
                _selected.remove(tag.libraryIdentity);
              }
            }),
          ),
      ],
    );
  }
}

/// Each namespace, text and library version has its own page cursor.
class _TagRows extends StatefulWidget {
  const _TagRows({super.key, required this.namespace, required this.text, required this.configured, required this.selected, required this.onToggle});

  final String namespace;
  final String text;
  final Set<SearchTagIdentity> configured;
  final Map<SearchTagIdentity, TagData> selected;
  final void Function(TagData, bool) onToggle;

  @override
  State<_TagRows> createState() => _TagRowsState();
}

class _TagRowsState extends State<_TagRows> {
  final _tags = <TagData>[];
  String? _next;
  bool _loading = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _loadPage();
  }

  Future<void> _loadPage() async {
    if (_loading) {
      return;
    }
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final page = await tagTranslationService.browseTagPage(namespace: widget.namespace, text: widget.text, afterKey: _next);
      if (!mounted) {
        return;
      }
      setState(() {
        _tags.addAll(page.tags);
        _next = page.nextKey;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final footer = _loading || _failed || _next != null || _tags.isEmpty;
    return SliverList.builder(
      itemCount: _tags.length + (footer ? 1 : 0),
      itemBuilder: (_, index) {
        if (index == _tags.length) {
          if (_loading) {
            return const Center(child: Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator.adaptive()));
          }
          if (_failed || _next != null) {
            return TextButton(onPressed: _loadPage, child: Text((_failed ? 'reload' : 'moreLocalSearchTags').tr));
          }
          return Padding(padding: const EdgeInsets.all(16), child: Text('noLocalSearchTags'.tr, textAlign: TextAlign.center));
        }
        final tag = _tags[index];
        final configured = widget.configured.contains(tag.searchIdentity);
        return CheckboxListTile(
          key: ValueKey(tag.libraryIdentity),
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(tag.key),
          subtitle: tag.tagName == null || tag.tagName!.isEmpty || tag.tagName == tag.key ? null : Text(tag.tagName!),
          value: configured || widget.selected.containsKey(tag.libraryIdentity),
          onChanged: configured ? null : (value) => widget.onToggle(tag, value == true),
        );
      },
    );
  }
}
