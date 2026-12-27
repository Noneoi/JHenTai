import 'dart:async';

import 'package:animate_do/animate_do.dart';
import 'package:collection/collection.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:jhentai/src/widget/search_tag_highlight.dart';

import '../config/ui_config.dart';
import '../consts/locale_consts.dart';
import '../database/database.dart';
import '../model/search_tag.dart';
import '../pages/search/desktop/macos_search_filter_label.dart';
import '../pages/search/macos_tag_suggestion_list.dart';
import '../pages/search/search_tag_suggestions.dart';
import '../service/log.dart';
import 'eh_gallery_category_tag.dart';
import 'search_tag_library_dialog.dart';

enum EHSearchConfigDialogType { update, add, filter }

class EHSearchConfigDialog extends StatefulWidget {
  final EHSearchConfigDialogType type;
  final String? quickSearchName;
  final SearchConfig? searchConfig;
  final bool currentSearch;

  const EHSearchConfigDialog({Key? key, required this.type, this.quickSearchName, this.searchConfig, this.currentSearch = false}) : super(key: key);

  @override
  State<EHSearchConfigDialog> createState() => _EHSearchConfigDialogState();
}

class _EHSearchConfigDialogState extends State<EHSearchConfigDialog> {
  late SearchConfig searchConfig;

  final ScrollController _bodyScrollController = ScrollController();
  final ScrollController _suggestionScrollController = ScrollController();

  TextEditingController? _nameController;
  late final TextEditingController _keywordController;
  late final _PageCountController _minimumPages;
  late final _PageCountController _maximumPages;

  Timer? _suggestionTimer;
  int _suggestionRevision = 0;
  late TextEditingValue _previousInput;
  MacosTagSuggestionsController? _macosSuggestions;
  final _firstMatchFocus = FocusNode();
  SearchTagOperator _newOperator = SearchTagOperator.include;

  final LayerLink _layerLink = LayerLink();
  OverlayEntry? _overlayEntry;
  final FocusNode _keywordFocus = FocusNode();
  bool _isDoubleBackspace = false;

  @override
  void initState() {
    super.initState();

    searchConfig = widget.searchConfig?.copyWith() ?? SearchConfig();
    _minimumPages = _PageCountController(searchConfig.pageAtLeast);
    _maximumPages = _PageCountController(searchConfig.pageAtMost);
    if (widget.type != EHSearchConfigDialogType.filter) {
      _nameController = TextEditingController(text: widget.quickSearchName);
    }
    final keyword = searchConfig.keyword ?? '';
    _keywordController = TextEditingController.fromValue(TextEditingValue(text: keyword, selection: TextSelection.collapsed(offset: keyword.length)));
    if (UIConfig.isMacOS) {
      _macosSuggestions = MacosTagSuggestionsController(
        automaticSiteFallback: false,
        canPublish: () => _isCurrent,
      );
    }
    _previousInput = _keywordController.value;
    _keywordController.addListener(_inputChanged);
  }

  @override
  void dispose() {
    _cancelSuggestionLookup();
    _macosSuggestions?.dispose();
    _firstMatchFocus.dispose();
    _nameController?.dispose();
    _keywordController.dispose();
    _minimumPages.dispose();
    _maximumPages.dispose();
    _bodyScrollController.dispose();
    _suggestionScrollController.dispose();
    _keywordFocus.dispose();
    super.dispose();
  }

  bool get _isCurrent => mounted && ModalRoute.isCurrentOf(context) == true;

  bool get _favorites => searchConfig.searchType == SearchType.favorite;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: UIConfig.isMacOS ? const EdgeInsets.symmetric(horizontal: 16, vertical: 24) : null,
      child: Container(
        height: _favorites ? 400 : 500,
        width: UIConfig.isMacOS ? 400 : 200,
        padding: const EdgeInsets.only(top: 24, bottom: 24, left: 12, right: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    ).enableMouseDrag(withScrollBar: false);
  }

  Widget _buildHeader() {
    final title = switch (widget.type) {
      EHSearchConfigDialogType.update => 'updateQuickSearch'.tr,
      EHSearchConfigDialogType.add => 'addQuickSearch'.tr,
      EHSearchConfigDialogType.filter => 'filter'.tr,
    };
    final leading = [
      if (UIConfig.isMacOS || widget.type == EHSearchConfigDialogType.add)
        IconButton(tooltip: 'cancel'.tr, icon: const Icon(Icons.close), onPressed: backRoute),
      if (widget.type == EHSearchConfigDialogType.update) IconButton(tooltip: 'delete'.tr, icon: const Icon(Icons.delete), onPressed: _handleDeleteConfig),
      if (widget.type == EHSearchConfigDialogType.filter) IconButton(tooltip: 'reset'.tr, icon: const Icon(Icons.refresh), onPressed: _resetAllConfig),
    ];
    final confirm = IconButton(tooltip: 'OK'.tr, icon: const Icon(Icons.check), onPressed: _confirm);
    return LayoutBuilder(builder: (context, constraints) {
      final style = DefaultTextStyle.of(context).style.copyWith(fontSize: 18, fontWeight: FontWeight.bold);
      final heading = Text(title, textAlign: TextAlign.center, style: style);
      final width = TextPainter.computeWidth(
        text: TextSpan(text: title, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.localeOf(context),
      );
      // Keep the title centered on the dialog even when there are two leading actions.
      if (width + 2 * leading.length * kMinInteractiveDimension > constraints.maxWidth) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [...leading, const Spacer(), confirm]),
            heading,
          ],
        );
      }
      return Row(
        children: [
          Expanded(child: Row(children: leading)),
          heading,
          Expanded(child: Align(alignment: AlignmentDirectional.centerEnd, child: confirm)),
        ],
      );
    });
  }

  Widget _buildBody() {
    final config = searchConfig;
    return EHWheelSpeedController(
      controller: _bodyScrollController,
      child: SingleChildScrollView(
        controller: _bodyScrollController,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.type != EHSearchConfigDialogType.filter) _buildSearchConfigName(),
            if (widget.type == EHSearchConfigDialogType.add) _buildSearchTypeSelector().marginOnly(top: 16),
            _buildTags().marginOnly(top: 20),
            _buildKeywordTextField().marginOnly(top: _favorites ? 20 : 12),
            if (_favorites)
              _buildFavoriteHint().marginOnly(top: 8)
            else ...[
              _buildLanguageSelector().marginOnly(top: 20),
              _filterSwitch('onlySearchExpungedGalleries', config.onlySearchExpungedGalleries, (value) => config.onlySearchExpungedGalleries = value),
              _filterSwitch('onlyShowGalleriesWithTorrents', config.onlyShowGalleriesWithTorrents, (value) => config.onlyShowGalleriesWithTorrents = value),
              _buildPageRangeSelector(),
              _buildRatingSelector(),
              _filterSwitch('disableFilterForLanguage', config.disableFilterForLanguage, (value) => config.disableFilterForLanguage = value),
              _filterSwitch('disableFilterForUploader', config.disableFilterForUploader, (value) => config.disableFilterForUploader = value),
              _filterSwitch('disableFilterForTags', config.disableFilterForTags, (value) => config.disableFilterForTags = value),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSearchConfigName() {
    return TextFormField(
      decoration: InputDecoration(
        isDense: true,
        alignLabelWithHint: true,
        labelText: 'quickSearchName'.tr,
        labelStyle: const TextStyle(fontSize: 12),
      ),
      controller: _nameController,
    );
  }

  Widget _buildSearchTypeSelector() {
    return Center(
      child: CupertinoSlidingSegmentedControl<SearchType>(
        groupValue: searchConfig.searchType,
        children: {
          for (final type in const [SearchType.gallery, SearchType.favorite, SearchType.watched])
            type: Tooltip(
              message: type.name.tr,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44),
                child: Center(child: Text(type.name.tr, maxLines: 1, overflow: TextOverflow.ellipsis)),
              ),
            ),
        },
        onValueChanged: (type) {
          if (type != null && type != searchConfig.searchType) {
            _hideSuggestions();
            if (type == SearchType.favorite) {
              _minimumPages.clearComposing();
              _maximumPages.clearComposing();
            }
            setState(() => searchConfig.searchType = type);
          }
        },
      ),
    );
  }

  Widget _buildTags() {
    final tags = _favorites
        ? [for (var index = 0; index < UIConfig.favoriteTagColor.length; index++) _favoriteTag(index)]
        : [for (final category in SearchCategory.values) _categoryTag(category)];
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: UIConfig.isMacOS ? 2 : 0),
      child: Column(
        spacing: 4,
        children: [
          for (final pair in tags.slices(2))
            Row(
              spacing: UIConfig.isMacOS ? 4 : 6,
              children: [
                for (final tag in pair) Expanded(child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 30), child: tag)),
              ],
            ),
        ],
      ),
    );
  }

  Widget _favoriteTag(int index) {
    final selected = searchConfig.searchFavoriteCategoryIndex;
    final name = favoriteSetting.favoriteTagNames.elementAtOrNull(index) ?? 'Favorite $index';
    return _buildTag(
      name,
      enabled: selected == null || selected == index,
      color: UIConfig.favoriteTagColor[index],
      onTap: () => setState(() => searchConfig.searchFavoriteCategoryIndex = searchConfig.searchFavoriteCategoryIndex == index ? null : index),
    );
  }

  Widget _categoryTag(SearchCategory category) {
    return _buildTag(
      UIConfig.isMacOS ? category.name.tr : category.name,
      enabled: category.isIncluded(searchConfig),
      color: UIConfig.galleryCategoryColor[category.name] ?? Theme.of(context).colorScheme.primary,
      onTap: () => setState(() => category.toggle(searchConfig)),
      onSelectOnly: () => setState(() => category.selectOnly(searchConfig)),
    );
  }

  Color _tagForeground(Color background) {
    final luminance = background.computeLuminance() + 0.05;
    return luminance / 0.05 >= 1.05 / luminance ? Colors.black : Colors.white;
  }

  Widget _buildTag(String name, {required bool enabled, required Color color, required VoidCallback onTap, VoidCallback? onSelectOnly}) {
    final foreground = enabled ? _tagForeground(color) : Theme.of(context).colorScheme.onSurfaceVariant;
    return Tooltip(
      message: name,
      excludeFromSemantics: true,
      // Hover can reveal a clipped name without taking over the long press.
      triggerMode: onSelectOnly == null ? null : TooltipTriggerMode.manual,
      child: Semantics(
        button: true,
        selected: enabled,
        child: EHGalleryCategoryTag(
          category: name,
          enabled: enabled,
          color: color,
          textStyle: TextStyle(height: 1, fontSize: 16, color: foreground),
          onTap: onTap,
          onLongPress: onSelectOnly,
          onSecondaryTap: onSelectOnly,
        ),
      ),
    );
  }

  Widget _buildKeywordTextField() {
    final field = CompositedTransformTarget(
      key: const ValueKey('search-config-keyword'),
      link: _layerLink,
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: _handleFieldKey,
        child: TextField(
          groupId: _keywordController,
          focusNode: _keywordFocus,
          decoration: InputDecoration(
            isDense: true,
            alignLabelWithHint: true,
            labelText: 'keyword'.tr,
            labelStyle: const TextStyle(fontSize: 12),
            helperText: UIConfig.isMacOS ? null : searchConfig.computeTagKeywords(withTranslation: true, separator: '  /  '),
            helperMaxLines: 99,
            hintText: UIConfig.isMacOS || (searchConfig.tags?.isEmpty ?? true) ? null : 'backspace2DeleteTag'.tr,
            hintStyle: TextStyle(fontSize: 12, color: UIConfig.searchConfigDialogFieldHintTextColor(context)),
          ),
          controller: _keywordController,
          onTap: UIConfig.isMacOS ? () => _macosSuggestions!.setInput(_keywordController.value) : _hideSuggestions,
          onEditingComplete: () {},
          onSubmitted: _submitKeyword,
        ),
      ),
    );
    if (!UIConfig.isMacOS) {
      return _suggestionRegion(field);
    }
    final tags = searchConfig.tags ?? const <TagData>[];
    final suggestions = _macosSuggestions!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _suggestionRegion(
          Actions(
            actions: {
              DismissIntent: CallbackAction<DismissIntent>(onInvoke: (intent) {
                if (_composing) {
                  return null;
                }
                if (suggestions.hasSuggestionsPanel) {
                  _hideSuggestions();
                  _keywordFocus.requestFocus();
                  return null;
                }
                return Actions.maybeInvoke(context, intent);
              }),
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                field,
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 176),
                  child: EHWheelSpeedController(
                    controller: _suggestionScrollController,
                    child: CustomScrollView(
                      shrinkWrap: true,
                      controller: _suggestionScrollController,
                      slivers: [MacosTagSuggestionList(controller: suggestions, firstMatchFocus: _firstMatchFocus, onSelect: _useSuggestion)],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              onPressed: _browseLibrary,
              icon: const Icon(Icons.local_library_outlined, size: 18),
              label: Text('browseLocalSearchTags'.tr),
            ),
            Tooltip(
              message: 'newSearchTagCondition'.tr,
              child: IntrinsicWidth(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<SearchTagOperator>(
                    isDense: true,
                    isExpanded: true,
                    value: _newOperator,
                    onTap: _hideSuggestions,
                    items: [
                      for (final op in SearchTagOperator.values)
                        DropdownMenuItem(value: op, child: Text(_conditionLabel(op), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (op) => setState(() => _newOperator = op!),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (tags.isNotEmpty)
          Wrap(
            spacing: 4,
            runSpacing: 2,
            children: [
              for (int i = 0; i < tags.length; i++)
                if (!_showsAiSwitch || !tags[i].isAiExclusionShortcut) _tagChip(tags[i], i),
            ],
          ),
        if (_showsAiSwitch) TextFieldTapRegion(groupId: _keywordController, child: _aiExclusionSwitch()),
      ],
    );
  }

  // Moving focus to a suggestion keeps the same editing session.
  Widget _suggestionRegion(Widget child) {
    return TextFieldTapRegion(
      groupId: _keywordController,
      onTapOutside: (_) => _hideSuggestions(),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (focused) {
          if (!focused) {
            _hideSuggestions();
          }
        },
        child: child,
      ),
    );
  }

  bool get _showsAiSwitch => widget.currentSearch || widget.type != EHSearchConfigDialogType.filter;

  Widget _aiExclusionSwitch() => ValueListenableBuilder<TextEditingValue>(
        valueListenable: _keywordController,
        builder: (context, _, __) {
          final handwritten = searchConfig.hasHandwrittenAiExclusion;
          return SwitchListTile(
            key: const ValueKey('macos-exclude-ai-generated'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text('excludeAiGenerated'.tr),
            subtitle: Text((handwritten ? 'handwrittenAiExclusion' : 'excludeAiGeneratedHint').tr),
            value: handwritten || searchConfig.hasStructuredAiExclusion,
            onChanged: handwritten
                ? null
                : (value) {
                    _hideSuggestions();
                    setState(() => searchConfig.setAiExclusion(value));
                  },
          );
        },
      );

  String _conditionLabel(SearchTagOperator op) {
    final label = switch (op) {
      SearchTagOperator.include => 'includeSearchTag'.tr,
      SearchTagOperator.exclude => 'excludeSearchTag'.tr,
      SearchTagOperator.anyOf => 'anySearchTag'.tr,
    };
    return op.prefix.isEmpty ? label : '$label (${op.prefix})';
  }

  Widget _tagChip(TagData tag, int index) {
    final label = macosSearchTagLabel(tag);
    Widget chip(String tooltip, VoidCallback open) => InputChip(
          avatar: tag.namespace.isEmpty ? null : const Icon(Icons.arrow_drop_down, size: 16),
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          tooltip: tooltip,
          deleteIcon: Icon(Icons.close, key: ValueKey('macos-search-dialog-remove-tag-$index'), size: 16),
          deleteButtonTooltipMessage: 'removeSearchFilter'.trParams({'filter': label}),
          visualDensity: VisualDensity.compact,
          onPressed: open,
          onDeleted: () {
            _hideSuggestions();
            setState(() => searchConfig.tags!.removeAt(index));
          },
        );
    if (tag.namespace.isEmpty) {
      return chip('${'tap2Copy'.tr}\n${tag.key}', () async {
        await Clipboard.setData(ClipboardData(text: tag.key));
        if (mounted) {
          toast('hasCopiedToClipboard'.tr);
        }
      });
    }
    return MenuAnchor(
      menuChildren: [
        for (final op in SearchTagOperator.values)
          MenuItemButton(
            leadingIcon: SizedBox(width: 20, child: op == tag.searchOperator ? const Icon(Icons.check, size: 16) : null),
            onPressed: () => setState(() => searchConfig.setSearchTag(tag, op)),
            child: Text(_conditionLabel(op)),
          ),
      ],
      builder: (_, menu, __) => chip('${'edit'.tr}\n${tag.toSearchKeyword()}', () {
        _hideSuggestions();
        menu.isOpen ? menu.close() : menu.open();
      }),
    );
  }

  Future<void> _browseLibrary() async {
    _hideSuggestions();
    final configured = searchConfig.tags?.map((tag) => tag.searchIdentity).nonNulls.toSet() ?? <SearchTagIdentity>{};
    final picked = await showDialog<List<TagData>>(context: context, builder: (_) => SearchTagLibraryDialog(configured: configured));
    if (!mounted || picked == null || picked.isEmpty) {
      return;
    }
    setState(() {
      final tags = searchConfig.tags ??= [];
      for (final tag in picked) {
        if (configured.add(tag.searchIdentity!)) {
          tags.add(tag.withSearchOperator(_newOperator));
        }
      }
    });
  }

  Widget _buildFavoriteHint() {
    return Text(
      'favoriteHint'.tr,
      style: TextStyle(
        fontSize: 12,
        height: 1.6,
        color: UIConfig.searchConfigDialogHintTextColor,
      ),
    );
  }

  OverlayEntry _buildSuggestions(List<TagAutoCompletionMatch> suggestions, int revision) {
    return OverlayEntry(
      builder: (BuildContext overlayContext) => UnconstrainedBox(
        child: CompositedTransformFollower(
          link: _layerLink,
          showWhenUnlinked: false,
          targetAnchor: Alignment.bottomLeft,
          followerAnchor: Alignment.topLeft,
          child: Material(
            child: Container(
              constraints: BoxConstraints(maxWidth: _layerLink.leaderSize?.width ?? 236, maxHeight: 150),
              decoration: BoxDecoration(
                boxShadow: [
                  BoxShadow(
                    color: UIConfig.searchConfigDialogSuggestionShadowColor(overlayContext),
                    blurRadius: 4,
                    blurStyle: BlurStyle.outer,
                  )
                ],
              ),
              child: TextFieldTapRegion(
                groupId: _keywordController,
                child: SearchSuggestionList(
                  scrollController: _suggestionScrollController,
                  suggestions: suggestions,
                  onTapSuggestion: (match) {
                    if (revision == _suggestionRevision) {
                      _useSuggestion(match);
                    }
                  },
                ),
              ),
            ).fadeIn(),
          ),
        ),
      ),
    );
  }

  Widget _filterTile(String title, Widget trailing) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      horizontalTitleGap: 8,
      title: Text(title.tr, style: const TextStyle(fontSize: 15)),
      trailing: trailing,
    );
  }

  Widget _filterSwitch(String title, bool value, ValueChanged<bool> update) {
    return _filterTile(title, Switch(value: value, onChanged: (next) => setState(() => update(next))));
  }

  Widget _buildLanguageSelector() {
    final languages = LocaleConsts.language2Abbreviation.keys.where((language) => language != 'japanese').toList();
    final currentLanguage = searchConfig.language;
    if (currentLanguage != null && !languages.contains(currentLanguage)) {
      languages.add(currentLanguage);
    }
    final dropdown = DropdownButton<String?>(
      value: currentLanguage,
      elevation: 4,
      isExpanded: true,
      alignment: AlignmentDirectional.centerEnd,
      onChanged: (String? value) => setState(() => searchConfig.language = value),
      menuMaxHeight: 200,
      items: [
        DropdownMenuItem(value: null, child: Text((UIConfig.isMacOS ? 'none' : 'nope').tr)),
        for (final language in languages)
          DropdownMenuItem(
            value: language,
            child: Text(
              UIConfig.isMacOS ? macosSearchLanguageName(language) : language.capitalizeFirst ?? language,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
    return _filterTile('language', FractionallySizedBox(widthFactor: 0.55, child: dropdown));
  }

  Widget _buildPageRangeSelector() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('pagesBetween'.tr, style: const TextStyle(fontSize: 15)),
              GestureDetector(
                onTap: () => toast('pageRangeSelectHint'.tr, isShort: false),
                child: const Icon(Icons.help, size: 15),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [_pageRangeField(_minimumPages), Text('to'.tr), _pageRangeField(_maximumPages)],
          ),
        ],
      ),
    );
  }

  Widget _pageRangeField(_PageCountController controller) {
    return SizedBox(
      width: 40,
      child: CupertinoTextField(
        controller: controller,
        keyboardType: TextInputType.number,
        inputFormatters: [_PageCountController.digits],
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).textTheme.bodyLarge?.color),
      ),
    );
  }

  Widget _buildRatingSelector() {
    return _filterTile(
      'minimumRating',
      SizedBox(
        width: 32 + MediaQuery.textScalerOf(context).scale(18),
        child: DropdownButton<int>(
          value: searchConfig.minimumRating,
          elevation: 4,
          isExpanded: true,
          onChanged: (value) => setState(() => searchConfig.minimumRating = value!),
          items: [for (var rating = 1; rating <= 5; rating++) DropdownMenuItem(value: rating, child: Text('$rating'))],
        ),
      ),
    );
  }

  void _resetAllConfig() {
    _hideSuggestions();
    _replaceInput('');
    _minimumPages.clear();
    _maximumPages.clear();
    setState(() {
      searchConfig = SearchConfig(searchType: searchConfig.searchType, publishDateOrder: searchConfig.publishDateOrder);
      _newOperator = SearchTagOperator.include;
    });
  }

  Future<void> _handleDeleteConfig() async {
    _hideSuggestions();
    final result = await Get.dialog<bool>(EHDialog(title: '${'delete'.tr}?'));

    if (mounted && result == true) {
      backRoute(result: <String, dynamic>{'delete': true});
    }
  }

  void _handleBackspace() {
    if (_keywordController.text.isNotEmpty) {
      return;
    }
    final tags = searchConfig.tags;
    if (tags == null || tags.isEmpty) {
      return;
    }
    final index = UIConfig.isMacOS && _showsAiSwitch ? tags.lastIndexWhere((tag) => !tag.isAiExclusionShortcut) : tags.length - 1;
    if (index < 0) {
      return;
    }
    if (!_isDoubleBackspace) {
      _isDoubleBackspace = true;
      return;
    }
    _isDoubleBackspace = false;
    setState(() => tags.removeAt(index));
  }

  bool get _composing => _isComposing(_keywordController.value);

  void _replaceInput(String text, {int? caret}) {
    searchConfig.keyword = text;
    _isDoubleBackspace = false;
    _previousInput = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: caret ?? text.length));
    _keywordController.value = _previousInput;
  }

  void _inputChanged() {
    final previous = _previousInput;
    final value = _previousInput = _keywordController.value;
    if (previous == value) {
      return;
    }
    if (previous.text != value.text) {
      searchConfig.keyword = value.text;
    }
    _isDoubleBackspace = false;
    if (!_keywordFocus.hasFocus) {
      return;
    }
    final suggestions = _macosSuggestions;
    if (suggestions != null) {
      suggestions.setInput(value);
      return;
    }

    // The mobile lookup completes the suffix only. A caret move invalidates
    // that lookup even if the text later returns to the same value.
    _hideSuggestions();
    final selection = value.selection;
    if (_composing || (previous.text == value.text && previous.composing == value.composing) || value.text.trim().isEmpty) {
      return;
    }
    if (selection.isValid && (!selection.isCollapsed || selection.end != value.text.length)) {
      return;
    }
    final revision = _suggestionRevision;
    _suggestionTimer = Timer(const Duration(milliseconds: 300), () => _loadSuggestions(value.text, revision));
  }

  Future<void> _loadSuggestions(String keyword, int revision) async {
    bool current() => revision == _suggestionRevision && _isCurrent && _keywordFocus.hasFocus;
    if (!current()) {
      return;
    }
    try {
      final matches = await fetchSearchTagSuggestions(keyword);
      if (matches.isEmpty || !current()) {
        return;
      }
      _overlayEntry = _buildSuggestions(matches, revision);
      Overlay.of(context).insert(_overlayEntry!);
    } catch (error, stack) {
      log.error('Could not load tag suggestions', error, stack);
    }
  }

  void _useSuggestion(TagAutoCompletionMatch match) {
    if (!_isCurrent || _composing || _macosSuggestions?.isCurrentMatch(match) == false) {
      return;
    }
    searchConfig.keyword = _keywordController.text;
    if (!searchConfig.applySearchTagSuggestion(
      searchText: match.searchText,
      matchStart: match.matchStart,
      matchEnd: match.matchEnd,
      tag: match.tagData,
      operatorPrefix: match.operator,
      defaultOperator: _newOperator,
    )) {
      return;
    }
    final remaining = searchConfig.keyword!;
    if (UIConfig.isMacOS) {
      focusSearchSuggestionField(_keywordFocus);
    } else {
      _keywordFocus.requestFocus();
    }
    _hideSuggestions();
    _replaceInput(remaining, caret: UIConfig.isMacOS ? match.matchStart : null);
    setState(() {});
  }

  KeyEventResult _handleFieldKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (_composing) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (_macosSuggestions?.hasSuggestionsPanel == true && event.logicalKey == LogicalKeyboardKey.escape) {
      _hideSuggestions();
      return KeyEventResult.handled;
    }
    if (_firstMatchFocus.context != null && event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _firstMatchFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      _handleBackspace();
    } else {
      _isDoubleBackspace = false;
    }
    return KeyEventResult.ignored;
  }

  void _cancelSuggestionLookup() {
    _suggestionTimer?.cancel();
    _suggestionRevision++;
    _overlayEntry?.remove();
    _overlayEntry?.dispose();
    _overlayEntry = null;
  }

  void _hideSuggestions() {
    _cancelSuggestionLookup();
    _macosSuggestions?.clear();
  }

  void _submitKeyword(String keyword) {
    if (_composing) {
      return;
    }
    _hideSuggestions();
    _replaceInput('');
    if (!UIConfig.isMacOS) {
      _keywordFocus.unfocus();
    }
    if (keyword.isEmpty) {
      return;
    }
    final tags = searchConfig.tags ??= [];
    if (!tags.any((tag) => tag.namespace.isEmpty && tag.key == keyword)) {
      setState(() => tags.add(TagData(namespace: '', key: keyword)));
    }
  }

  void _confirm() {
    if (_composing || _isComposing(_nameController?.value) || _isComposing(_minimumPages.value) || _isComposing(_maximumPages.value)) {
      return;
    }
    _hideSuggestions();
    final quickSearchName = _nameController?.text ?? widget.quickSearchName;
    if (widget.type != EHSearchConfigDialogType.filter && (quickSearchName?.isEmpty ?? true)) {
      toast('pleaseInputValidName'.tr);
      return;
    }

    searchConfig
      ..pageAtLeast = _minimumPages.pages
      ..pageAtMost = _maximumPages.pages
      ..commitTagConditions();
    backRoute(result: {'searchConfig': searchConfig, 'quickSearchName': quickSearchName});
  }
}

bool _isComposing(TextEditingValue? value) => value != null && value.isComposingRangeValid && !value.composing.isCollapsed;

class _PageCountController extends TextEditingController {
  _PageCountController(int? pages) : super(text: pages?.toString());

  int? get pages => int.tryParse(text);

  static final digits = TextInputFormatter.withFunction((oldValue, value) {
    return _isComposing(value) ? value : FilteringTextInputFormatter.digitsOnly.formatEditUpdate(oldValue, value);
  });

  // Losing focus or pressing Done can end composition without running the field formatter.
  @override
  void clearComposing() {
    if (_isComposing(value)) {
      value = digits.formatEditUpdate(value, value.copyWith(composing: TextRange.empty));
    } else {
      super.clearComposing();
    }
  }
}

class SearchSuggestionList extends StatelessWidget {
  final List<TagAutoCompletionMatch> suggestions;
  final ValueChanged<TagAutoCompletionMatch> onTapSuggestion;
  final ScrollController scrollController;

  const SearchSuggestionList({
    Key? key,
    required this.suggestions,
    required this.onTapSuggestion,
    required this.scrollController,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return EHWheelSpeedController(
      controller: scrollController,
      child: ListView.builder(
        itemCount: suggestions.length,
        padding: EdgeInsets.zero,
        shrinkWrap: true,
        controller: scrollController,
        itemBuilder: (_, index) {
          return FadeIn(
            duration: const Duration(milliseconds: 400),
            child: ListTile(
              dense: true,
              visualDensity: const VisualDensity(vertical: -4),
              minVerticalPadding: 0,
              title: highlightRawTag(
                context,
                suggestions[index],
                TextStyle(fontSize: UIConfig.searchDialogSuggestionTitleTextSize, color: UIConfig.searchPageSuggestionTitleColor(context)),
                const TextStyle(fontSize: UIConfig.searchDialogSuggestionTitleTextSize, color: UIConfig.searchPageSuggestionHighlightColor),
                singleLine: true,
              ),
              subtitle: suggestions[index].tagData.tagName == null
                  ? null
                  : highlightTranslatedTag(
                      context,
                      suggestions[index],
                      TextStyle(fontSize: UIConfig.searchDialogSuggestionSubTitleTextSize, color: UIConfig.searchPageSuggestionSubTitleColor(context)),
                      const TextStyle(fontSize: UIConfig.searchDialogSuggestionSubTitleTextSize, color: UIConfig.searchPageSuggestionHighlightColor),
                      singleLine: true,
                    ),
              onTap: () => onTapSuggestion(suggestions[index]),
            ),
          );
        },
      ),
    );
  }
}
