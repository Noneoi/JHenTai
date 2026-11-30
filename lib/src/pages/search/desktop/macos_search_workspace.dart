import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../model/active_search_filter.dart';
import '../../../model/search_config.dart';
import '../../../routes/routes.dart';
import '../../../service/quick_search_service.dart';
import '../../../utils/route_util.dart';
import '../search_resume_controls.dart';
import '../search_page_navigation.dart';
import 'desktop_search_page_logic.dart';
import 'desktop_search_page_tab_logic.dart';
import 'macos_search_filter_label.dart';
import 'macos_search_suggestions.dart';

class MacosSearchWorkspace extends StatefulWidget {
  const MacosSearchWorkspace({super.key, required this.logic, required this.results});

  final DesktopSearchPageTabLogic logic;
  final Widget results;

  @override
  State<MacosSearchWorkspace> createState() => _MacosSearchWorkspaceState();
}

enum _SearchAction { save, savePosition, positions, image, date, manage }

class _MacosSearchWorkspaceState extends State<MacosSearchWorkspace> {
  final _panelFocus = FocusNode(skipTraversal: true);

  DesktopSearchPageTabLogic get logic => widget.logic;
  FocusNode get _inputFocus => logic.state.searchFieldFocusNode;

  @override
  void initState() {
    super.initState();
    _inputFocus.addListener(_focusChanged);
    _panelFocus.addListener(_focusChanged);
  }

  @override
  void dispose() {
    _inputFocus.removeListener(_focusChanged);
    _panelFocus.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (logic.isClosed) {
      return;
    }
    if (_inputFocus.hasFocus) {
      logic.suggestionsOpen.value = true;
    } else if (!_panelFocus.hasFocus) {
      logic.suggestionsOpen.value = false;
    }
  }

  void _dismiss() {
    logic.dismissSuggestions();
    if (_panelFocus.hasFocus) {
      _panelFocus.unfocus();
    }
  }

  void _fillDraft(String text) {
    logic.setDraft(text);
    _inputFocus.requestFocus();
    logic.suggestionsOpen.value = true;
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || !logic.suggestionsOpen.value) {
      return KeyEventResult.ignored;
    }
    if (_inputFocus.hasFocus && logic.hasComposingDraft) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (!_inputFocus.hasFocus) {
        _inputFocus.requestFocus();
        FocusManager.instance.applyFocusChangesIfNeeded();
      }
      logic.suggestionsOpen.value = false;
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown && _inputFocus.hasFocus) {
      final first = _panelFocus.traversalDescendants.firstOrNull;
      if (first != null) {
        first.requestFocus();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final filters = ActiveSearchFilter.fromConfig(logic.state.searchConfig);
    final count = logic.state.totalCount;
    return Focus(
      focusNode: logic.workspaceFocus,
      onKeyEvent: _handleKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: _toolbar(context, filters.length),
          ),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (filters.isNotEmpty) _filterRow(context, filters),
                    if (count != null || logic.canChoosePublishDateOrder)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                        child: Wrap(
                          alignment: count == null ? WrapAlignment.end : WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 12,
                          children: [
                            if (count != null)
                              Text(count.toPrintString(), key: const ValueKey('macos-search-count'), style: Theme.of(context).textTheme.bodySmall),
                            if (logic.canChoosePublishDateOrder) _publishOrderMenu(context),
                          ],
                        ),
                      ),
                    Expanded(key: const ValueKey('macos-search-results'), child: widget.results),
                  ],
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: logic.suggestionsOpen,
                  builder: (_, open, __) => open ? _suggestions(context) : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _publishOrderMenu(BuildContext context) {
    final current = logic.state.searchConfig.publishDateOrder;
    final labels = {
      PublishDateOrder.newestFirst: 'searchNewestPublished'.tr,
      PublishDateOrder.oldestFirst: 'searchOldestPublished'.tr,
    };
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      child: PopupMenuButton<PublishDateOrder>(
        key: const ValueKey('macos-search-publish-order'),
        tooltip: 'searchPublishOrder'.tr,
        position: PopupMenuPosition.under,
        requestFocus: true,
        onOpened: _dismiss,
        onSelected: logic.changePublishDateOrder,
        itemBuilder: (_) => [
          for (final order in PublishDateOrder.values)
            PopupMenuItem(
              key: ValueKey(order == PublishDateOrder.newestFirst ? 'macos-search-publish-newest' : 'macos-search-publish-oldest'),
              value: order,
              child: Semantics(
                selected: order == current,
                child: Row(
                  children: [
                    SizedBox(width: 20, child: order == current ? const Icon(Icons.check, size: 18) : null),
                    const SizedBox(width: 8),
                    Flexible(child: Text(labels[order]!)),
                  ],
                ),
              ),
            ),
        ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 32),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: Text(labels[current]!, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary))),
                Icon(Icons.arrow_drop_down, size: 18, color: theme.colorScheme.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolbar(BuildContext context, int filterCount) {
    final colors = Theme.of(context).colorScheme;
    final filterLabel = filterCount == 0 ? 'filter'.tr : '${'filter'.tr} $filterCount';
    final buttons = [
      TextButton(
        key: const ValueKey('macos-search-filter'),
        style: TextButton.styleFrom(
          foregroundColor: filterCount == 0 ? colors.onSurface : colors.onSecondaryContainer,
          backgroundColor: filterCount == 0 ? null : colors.secondaryContainer,
          minimumSize: const Size(0, 38),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        onPressed: logic.handleTapFilterButton,
        child: Text(filterLabel),
      ),
      PopupMenuButton<VoidCallback>(
        key: const ValueKey('macos-search-more'),
        tooltip: 'searchMoreActions'.tr,
        position: PopupMenuPosition.under,
        onOpened: _dismiss,
        onSelected: (run) => run(),
        itemBuilder: (_) => [
          ...adjacentSearchPageItems(context, logic),
          _menuItem(_SearchAction.save, Icons.bookmark_add_outlined, 'saveAsQuickSearch'.tr),
          _menuItem(_SearchAction.savePosition, Icons.bookmark_add, 'saveSearchPosition'.tr),
          _menuItem(_SearchAction.positions, Icons.bookmarks, 'savedSearchPositions'.tr),
          _menuItem(_SearchAction.image, Icons.image_search, 'searchByImage'.tr),
          _menuItem(_SearchAction.date, Icons.calendar_month_outlined, 'jumpToDate'.tr),
          _menuItem(_SearchAction.manage, Icons.bookmarks_outlined, 'manageQuickSearches'.tr),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Text('searchMoreActions'.tr, style: Theme.of(context).textTheme.labelLarge),
        ),
      ),
    ];
    return LayoutBuilder(
      builder: (_, constraints) {
        final actions = Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: buttons);
        if (constraints.maxWidth < MediaQuery.textScalerOf(context).scale(215)) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [_input(context), actions]);
        }
        return Row(children: [Expanded(child: _input(context)), const SizedBox(width: 4), ...buttons]);
      },
    );
  }

  Widget _input(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const iconConstraints = BoxConstraints.tightFor(width: 34, height: 36);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: logic.draftController,
      builder: (_, value, __) => TextField(
        key: const ValueKey('macos-search-input'),
        groupId: logic,
        controller: logic.draftController,
        focusNode: _inputFocus,
        textInputAction: TextInputAction.search,
        style: Theme.of(context).textTheme.bodyMedium,
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          hintText: 'search'.tr,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: colors.outlineVariant)),
          prefixIconConstraints: iconConstraints,
          suffixIconConstraints: iconConstraints,
          prefixIcon: IconButton(
            key: const ValueKey('macos-search-submit'),
            tooltip: 'search'.tr,
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.search, size: 20),
            onPressed: logic.submitDraft,
          ),
          suffixIcon: value.text.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('macos-search-clear'),
                  tooltip: 'clearKey'.tr,
                  padding: EdgeInsets.zero,
                  icon: const Icon(Icons.cancel_outlined, size: 18),
                  onPressed: () => _fillDraft(''),
                ),
        ),
        onTap: () => logic.suggestionsOpen.value = true,
        onChanged: (_) => logic.suggestionsOpen.value = true,
        onTapOutside: (_) => _dismiss(),
        // EditableText normally clears the composing range before onSubmitted.
        // Leave that range to the IME and give the search action one submission path.
        onEditingComplete: () {},
        onSubmitted: (_) => logic.submitDraft(),
      ),
    );
  }

  Widget _suggestions(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (_, constraints) => Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: math.min(360, constraints.maxHeight * .60)),
            child: TextFieldTapRegion(
              groupId: logic,
              onTapOutside: (_) => _dismiss(),
              child: Focus(
                focusNode: _panelFocus,
                child: Material(
                  key: const ValueKey('macos-search-panel'),
                  color: colors.surfaceContainerLow,
                  elevation: 4,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: colors.outlineVariant)),
                  clipBehavior: Clip.antiAlias,
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: logic.draftController,
                    builder: (_, value, __) => MacosSearchSuggestions(
                      logic: logic,
                      draft: value.text,
                      onSetDraft: _fillDraft,
                      onOpenSaved: (name, config) => Get.find<DesktopSearchPageLogic>().openSavedSearch(name, config),
                      onManageSaved: () => _runAction(_SearchAction.manage),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterRow(BuildContext context, List<ActiveSearchFilter> filters) {
    final config = logic.state.searchConfig;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: LayoutBuilder(
        builder: (_, constraints) {
          final chips = [
            for (final filter in filters.take(2))
              _FilterChip(
                key: ValueKey('macos-search-remove-${filter.kind.name}${filter.tagIndex == null ? '' : '-${filter.tagIndex}'}'),
                label: macosSearchFilterLabel(filter, config),
                onPressed: () => logic.removeFilter(filter, config),
              ),
          ];
          final overflow = filters.length > 2
              ? TextButton(
                  key: const ValueKey('macos-search-filter-overflow'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: logic.handleTapFilterButton,
                  child: Text('moreSearchFilters'.trParams({'count': '${filters.length - 2}'})),
                )
              : null;
          if (constraints.maxWidth < MediaQuery.textScalerOf(context).scale(230)) {
            return Wrap(spacing: 4, children: [...chips, if (overflow != null) overflow]);
          }
          return Row(
            children: [
              for (final chip in chips) Flexible(child: Padding(padding: const EdgeInsets.only(right: 4), child: chip)),
              if (overflow != null) ConstrainedBox(constraints: BoxConstraints(maxWidth: constraints.maxWidth * .40), child: overflow),
            ],
          );
        },
      ),
    );
  }

  PopupMenuItem<VoidCallback> _menuItem(_SearchAction action, IconData icon, String label) {
    final imageSave = action == _SearchAction.save && logic.isImageQuery;
    return PopupMenuItem(
      key: ValueKey('macos-search-${action.name}'),
      enabled: !imageSave && (action != _SearchAction.savePosition || logic.canSaveSearchResumePosition),
      value: () => _runAction(action),
      child: Row(children: [
        Icon(icon, size: 19),
        const SizedBox(width: 12),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label),
              if (imageSave) Text('quickSearchTextFiltersOnly'.tr, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ]),
    );
  }

  Future<void> _runAction(_SearchAction action) async {
    _dismiss();
    switch (action) {
      case _SearchAction.save:
        await logic.initialQueryReady;
        if (!mounted || logic.isClosed || logic.isImageQuery) {
          return;
        }
        final snapshot = logic.state.searchConfig.copyWith(keyword: logic.draftController.text.trim());
        final name = await Get.dialog<String>(_SaveSearchDialog(initialName: snapshot.computeFullKeywords()));
        if (name != null && mounted && !logic.isClosed) {
          await quickSearchService.addQuickSearch(name, snapshot);
        }
      case _SearchAction.image:
        await logic.handleFileSearch();
      case _SearchAction.savePosition:
        await chooseSearchPosition(context, logic);
      case _SearchAction.positions:
        await showSearchPositions(context);
      case _SearchAction.date:
        await logic.handleTapJumpButton();
      case _SearchAction.manage:
        toRoute(Routes.quickSearch);
    }
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final description = 'removeSearchFilter'.trParams({'filter': label});
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: description,
      excludeFromSemantics: true,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.onSurfaceVariant,
          side: BorderSide(color: colors.outlineVariant),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          minimumSize: const Size(0, 32),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(label, semanticsLabel: description, maxLines: 1, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 4),
            const Icon(Icons.close, size: 14),
          ],
        ),
      ),
    );
  }
}

class _SaveSearchDialog extends StatefulWidget {
  const _SaveSearchDialog({required this.initialName});

  final String initialName;

  @override
  State<_SaveSearchDialog> createState() => _SaveSearchDialogState();
}

class _SaveSearchDialogState extends State<_SaveSearchDialog> {
  late final _name = TextEditingController(text: widget.initialName)..selection = TextSelection(baseOffset: 0, extentOffset: widget.initialName.length);
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _confirm() {
    if (_name.value.isComposingRangeValid && !_name.value.composing.isCollapsed) {
      return;
    }
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'pleaseInputValidName'.tr);
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('saveAsQuickSearch'.tr),
      content: TextField(
        key: const ValueKey('macos-search-save-name'),
        controller: _name,
        autofocus: true,
        decoration: InputDecoration(labelText: 'quickSearchName'.tr, errorText: _error),
        onEditingComplete: () {},
        onSubmitted: (_) => _confirm(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text('cancel'.tr)),
        TextButton(key: const ValueKey('macos-search-save-confirm'), onPressed: _confirm, child: Text('OK'.tr)),
      ],
    );
  }
}
