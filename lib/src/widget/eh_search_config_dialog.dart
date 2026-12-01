import 'dart:async';

import 'package:animate_do/animate_do.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_mixin.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';

import '../config/ui_config.dart';
import '../consts/locale_consts.dart';
import '../database/database.dart';
import '../model/search_tag.dart';
import '../pages/search/desktop/macos_search_filter_label.dart';
import '../pages/search/mixin/search_page_logic_mixin.dart' show fetchOfficialSearchTagSuggestions, fetchSearchTagSuggestions;
import '../service/log.dart';
import 'eh_gallery_category_tag.dart';
import 'search_tag_library_dialog.dart';

enum EHSearchConfigDialogType { update, add, filter }

class EHSearchConfigDialog extends StatefulWidget {
  final EHSearchConfigDialogType type;
  final String? quickSearchName;
  final SearchConfig? searchConfig;

  const EHSearchConfigDialog({Key? key, required this.type, this.quickSearchName, this.searchConfig}) : super(key: key);

  @override
  _EHSearchConfigDialogState createState() => _EHSearchConfigDialogState();
}

class _EHSearchConfigDialogState extends State<EHSearchConfigDialog> {
  String? quickSearchName;
  late SearchConfig searchConfig;

  final ScrollController _bodyScrollController = ScrollController();
  final ScrollController _suggestionScrollController = ScrollController();

  late final TextEditingController _keywordController;
  Timer? _suggestionTimer;
  int _suggestionRevision = 0;
  late TextEditingValue _previousInput;
  List<TagAutoCompletionMatch>? _inlineSuggestions;
  final _suggestionFocus = FocusNode(skipTraversal: true);
  SearchTagOperator _newOperator = SearchTagOperator.include;

  final LayerLink layerLink = LayerLink();
  OverlayEntry? overlayEntry;
  final FocusNode focusNode = FocusNode();
  bool isDoubleBackspace = false;

  @override
  void initState() {
    super.initState();

    if (widget.searchConfig == null) {
      searchConfig = SearchConfig();
    } else {
      searchConfig = widget.searchConfig!.copyWith();
    }

    quickSearchName = widget.quickSearchName;
    final keyword = searchConfig.keyword ?? '';
    _keywordController = TextEditingController.fromValue(TextEditingValue(text: keyword, selection: TextSelection.collapsed(offset: keyword.length)));
    _previousInput = _keywordController.value;
    _keywordController.addListener(_inputChanged);
  }

  @override
  void dispose() {
    _cancelSuggestionLookup();
    _suggestionFocus.dispose();
    _keywordController.dispose();
    _bodyScrollController.dispose();
    _suggestionScrollController.dispose();
    focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: UIConfig.isMacOS ? const EdgeInsets.symmetric(horizontal: 16, vertical: 24) : null,
      child: Container(
        height: searchConfig.searchType == SearchType.favorite ? 400 : 500,
        width: UIConfig.isMacOS ? 400 : 200,
        padding: const EdgeInsets.only(top: 24, bottom: 24, left: 12, right: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            buildHeader(),
            Expanded(child: buildBody()),
          ],
        ),
      ),
    ).enableMouseDrag(withScrollBar: false);
  }

  Widget buildHeader() {
    String title = () {
      switch (widget.type) {
        case EHSearchConfigDialogType.update:
          return 'updateQuickSearch'.tr;
        case EHSearchConfigDialogType.add:
          return 'addQuickSearch'.tr;
        case EHSearchConfigDialogType.filter:
          return 'filter'.tr;
      }
    }();

    final heading = Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold));
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        if (UIConfig.isMacOS || widget.type == EHSearchConfigDialogType.add)
          IconButton(tooltip: 'cancel'.tr, icon: const Icon(Icons.close), onPressed: backRoute),
        if (widget.type == EHSearchConfigDialogType.update) IconButton(tooltip: 'delete'.tr, icon: const Icon(Icons.delete), onPressed: _handleDeleteConfig),
        if (widget.type == EHSearchConfigDialogType.filter) IconButton(tooltip: 'reset'.tr, icon: const Icon(Icons.refresh), onPressed: _resetAllConfig),
        UIConfig.isMacOS ? Flexible(child: heading) : heading,
        IconButton(tooltip: 'OK'.tr, icon: const Icon(Icons.check), onPressed: checkAndBack),
      ],
    );
  }

  Widget buildBody() {
    return EHWheelSpeedController(
      controller: _bodyScrollController,
      child: ListView(
        controller: _bodyScrollController,
        scrollCacheExtent: const ScrollCacheExtent.pixels(3000),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        children: [
          if (widget.type != EHSearchConfigDialogType.filter) _buildSearchConfigName(),
          if (widget.type == EHSearchConfigDialogType.add) _buildSearchTypeSelector().marginOnly(top: 16),
          if (searchConfig.searchType == SearchType.favorite)
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildFavoriteTags().marginOnly(top: 20),
                _buildKeywordTextField().marginOnly(top: 20),
                _buildFavoriteHint().marginOnly(top: 8),
              ],
            )
          else
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildCategoryTags().marginOnly(top: 20),
                _buildKeywordTextField().marginOnly(top: 12),
                _buildLanguageSelector().marginOnly(top: 20),
                _buildSearchExpungedGalleriesSwitch(),
                _buildOnlySearchGalleriesWithTorrentsSwitch(),
                _buildPageRangeSelector(),
                _buildRatingSelector(),
                _buildDisableFilterForLanguageSwitch(),
                _buildDisableFilterForUploaderSwitch(),
                _buildDisableFilterForTagsSwitch(),
              ],
            ),
        ],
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
      initialValue: quickSearchName,
      onChanged: (title) => quickSearchName = title,
    );
  }

  Widget _buildSearchTypeSelector() {
    return Center(
      child: CupertinoSlidingSegmentedControl<SearchType>(
        groupValue: searchConfig.searchType,
        children: {
          SearchType.gallery: ConstrainedBox(constraints: const BoxConstraints(minWidth: 44), child: Center(child: Text('gallery'.tr))),
          SearchType.favorite: ConstrainedBox(constraints: const BoxConstraints(minWidth: 44), child: Center(child: Text('favorite'.tr))),
          SearchType.watched: ConstrainedBox(constraints: const BoxConstraints(minWidth: 44), child: Center(child: Text('watched'.tr))),
        },
        onValueChanged: (type) => setState(() => searchConfig.searchType = type!),
      ),
    );
  }

  Widget _buildFavoriteTags() {
    return Column(
      children: [0, 2, 4, 6, 8]
          .map((tagIndex) => Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _buildTag(
                    category: favoriteSetting.favoriteTagNames[tagIndex],
                    enabled: (searchConfig.searchFavoriteCategoryIndex ?? tagIndex) == tagIndex,
                    color: UIConfig.favoriteTagColor[tagIndex],
                    onTap: () => setState(() {
                      if (searchConfig.searchFavoriteCategoryIndex == tagIndex) {
                        searchConfig.searchFavoriteCategoryIndex = null;
                      } else {
                        searchConfig.searchFavoriteCategoryIndex = tagIndex;
                      }
                    }),
                  ),
                  _buildTag(
                    category: favoriteSetting.favoriteTagNames[tagIndex + 1],
                    enabled: (searchConfig.searchFavoriteCategoryIndex ?? tagIndex + 1) == tagIndex + 1,
                    color: UIConfig.favoriteTagColor[tagIndex + 1],
                    onTap: () {
                      setState(() {
                        if (searchConfig.searchFavoriteCategoryIndex == tagIndex + 1) {
                          searchConfig.searchFavoriteCategoryIndex = null;
                        } else {
                          searchConfig.searchFavoriteCategoryIndex = tagIndex + 1;
                        }
                      });
                    },
                  ),
                ],
              ).marginOnly(top: tagIndex == 0 ? 0 : 4))
          .toList(),
    );
  }

  Widget _buildKeywordTextField() {
    final field = CompositedTransformTarget(
      key: const ValueKey('search-config-keyword'),
      link: layerLink,
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: _handleFieldKey,
        child: TextField(
          focusNode: focusNode,
          decoration: InputDecoration(
            isDense: true,
            alignLabelWithHint: true,
            labelText: 'keyword'.tr,
            suffixIcon: UIConfig.isMacOS && !tagTranslationService.isReady ? _siteSuggestionButton() : null,
            labelStyle: const TextStyle(fontSize: 12),
            helperText: UIConfig.isMacOS ? null : searchConfig.computeTagKeywords(withTranslation: true, separator: '  /  '),
            helperMaxLines: 99,
            hintText: UIConfig.isMacOS || (searchConfig.tags?.isEmpty ?? true) ? null : 'backspace2DeleteTag'.tr,
            hintStyle: TextStyle(fontSize: 12, color: UIConfig.searchConfigDialogFieldHintTextColor(context)),
          ),
          controller: _keywordController,
          onTap: hideSuggestions,
          onEditingComplete: UIConfig.isMacOS ? () {} : null,
          onSubmitted: (keyword) {
            if (_composing) {
              return;
            }
            _replaceInput('');
            hideSuggestions();

            if (keyword.isEmpty) {
              return;
            }

            /// simulate a TagData
            addSearchTag(TagData(namespace: '', key: keyword));
          },
        ),
      ),
    );
    if (!UIConfig.isMacOS) {
      return field;
    }
    final tags = searchConfig.tags ?? const <TagData>[];
    final matches = _inlineSuggestions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Actions(
          actions: {
            DismissIntent: CallbackAction<DismissIntent>(onInvoke: (intent) {
              if (_composing) {
                return null;
              }
              if (_inlineSuggestions != null) {
                hideSuggestions();
                return null;
              }
              return Actions.maybeInvoke(context, intent);
            }),
          },
          child: field,
        ),
        if (matches != null)
          matches.isEmpty
              ? Text('noData'.tr, style: Theme.of(context).textTheme.bodySmall)
              : Focus(
                  focusNode: _suggestionFocus,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 144),
                    child: SearchSuggestionList(
                      suggestions: matches,
                      scrollController: _suggestionScrollController,
                      onTapSuggestion: _useSuggestion,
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
              child: DropdownButtonHideUnderline(
                child: DropdownButton<SearchTagOperator>(
                  isDense: true,
                  value: _newOperator,
                  onTap: hideSuggestions,
                  items: [
                    for (final op in SearchTagOperator.values) DropdownMenuItem(value: op, child: Text(_conditionLabel(op))),
                  ],
                  onChanged: (op) => setState(() => _newOperator = op!),
                ),
              ),
            ),
          ],
        ),
        if (tags.isNotEmpty)
          Wrap(
            spacing: 4,
            runSpacing: 2,
            children: [for (int i = 0; i < tags.length; i++) _tagChip(tags[i], i)],
          ),
      ],
    );
  }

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
            hideSuggestions();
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
        hideSuggestions();
        menu.isOpen ? menu.close() : menu.open();
      }),
    );
  }

  Future<void> _browseLibrary() async {
    hideSuggestions();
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

  Widget _siteSuggestionButton() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _keywordController,
      builder: (_, value, __) => IconButton(
        tooltip: 'lookupSiteTagSuggestions'.tr,
        icon: const Icon(Icons.travel_explore, size: 19),
        onPressed: value.text.trim().isEmpty || _composing
            ? null
            : () {
                hideSuggestions();
                _loadSuggestions(value.text, _suggestionRevision, fromSite: true);
              },
      ),
    );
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

  OverlayEntry _buildSuggestions(List<TagAutoCompletionMatch> suggestions) {
    return OverlayEntry(
      builder: (BuildContext overlayContext) => UnconstrainedBox(
        child: CompositedTransformFollower(
          link: layerLink,
          showWhenUnlinked: false,
          targetAnchor: Alignment.bottomLeft,
          followerAnchor: Alignment.topLeft,
          child: Material(
            child: Container(
              constraints: BoxConstraints(maxWidth: layerLink.leaderSize?.width ?? 236, maxHeight: 150),
              decoration: BoxDecoration(
                boxShadow: [
                  BoxShadow(
                    color: UIConfig.searchConfigDialogSuggestionShadowColor(overlayContext),
                    blurRadius: 4,
                    blurStyle: BlurStyle.outer,
                  )
                ],
              ),
              child: SearchSuggestionList(
                scrollController: _suggestionScrollController,
                suggestions: suggestions,
                onTapSuggestion: _useSuggestion,
              ),
            ).fadeIn(),
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryTags() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Doujinshi',
              enabled: searchConfig.includeDoujinshi,
              onTap: () => setState(() => searchConfig.includeDoujinshi = !searchConfig.includeDoujinshi),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeDoujinshi = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeDoujinshi = true;
                });
              },
            ),
            _buildTag(
              category: 'Manga',
              enabled: searchConfig.includeManga,
              onTap: () => setState(() => searchConfig.includeManga = !searchConfig.includeManga),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeManga = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeManga = true;
                });
              },
            ),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Image Set',
              enabled: searchConfig.includeImageSet,
              onTap: () => setState(() => searchConfig.includeImageSet = !searchConfig.includeImageSet),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeImageSet = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeImageSet = true;
                });
              },
            ),
            _buildTag(
              category: 'Game CG',
              enabled: searchConfig.includeGameCg,
              onTap: () => setState(() => searchConfig.includeGameCg = !searchConfig.includeGameCg),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeGameCg = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeGameCg = true;
                });
              },
            ),
          ],
        ).marginOnly(top: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Artist CG',
              enabled: searchConfig.includeArtistCG,
              onTap: () => setState(() => searchConfig.includeArtistCG = !searchConfig.includeArtistCG),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeArtistCG = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeArtistCG = true;
                });
              },
            ),
            _buildTag(
              category: 'Cosplay',
              enabled: searchConfig.includeCosplay,
              onTap: () => setState(() => searchConfig.includeCosplay = !searchConfig.includeCosplay),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeCosplay = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeCosplay = true;
                });
              },
            ),
          ],
        ).marginOnly(top: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Non-H',
              enabled: searchConfig.includeNonH,
              onTap: () => setState(() => searchConfig.includeNonH = !searchConfig.includeNonH),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeNonH = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeNonH = true;
                });
              },
            ),
            _buildTag(
              category: 'Asian Porn',
              enabled: searchConfig.includeAsianPorn,
              onTap: () => setState(() => searchConfig.includeAsianPorn = !searchConfig.includeAsianPorn),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeAsianPorn = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeAsianPorn = true;
                });
              },
            ),
          ],
        ).marginOnly(top: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Western',
              enabled: searchConfig.includeWestern,
              onTap: () => setState(() => searchConfig.includeWestern = !searchConfig.includeWestern),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeWestern = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeWestern = true;
                });
              },
            ),
            _buildTag(
              category: 'Misc',
              enabled: searchConfig.includeMisc,
              onTap: () => setState(() => searchConfig.includeMisc = !searchConfig.includeMisc),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeMisc = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeMisc = true;
                });
              },
            ),
          ],
        ).marginOnly(top: 4),
      ],
    );
  }

  Widget _buildLanguageSelector() {
    final languages = LocaleConsts.language2Abbreviation.keys.where((language) => language != 'japanese').toList();
    final currentLanguage = searchConfig.language;
    if (UIConfig.isMacOS && currentLanguage != null && !languages.contains(currentLanguage)) {
      languages.add(currentLanguage);
    }
    final dropdown = DropdownButton<String?>(
      value: currentLanguage,
      elevation: 4,
      isExpanded: UIConfig.isMacOS,
      alignment: AlignmentDirectional.centerEnd,
      onChanged: (String? value) => setState(() => searchConfig.language = value),
      menuMaxHeight: 200,
      items: [
        DropdownMenuItem(value: null, child: Text((UIConfig.isMacOS ? 'none' : 'nope').tr)),
        for (final language in languages)
          DropdownMenuItem(
            value: language,
            child: Text(UIConfig.isMacOS ? macosSearchLanguageName(language) : language.capitalizeFirst!, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
    );
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('language'.tr, style: const TextStyle(fontSize: 15)),
      trailing: UIConfig.isMacOS ? FractionallySizedBox(widthFactor: 0.55, child: dropdown) : dropdown,
    );
  }

  Widget _buildSearchExpungedGalleriesSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('onlySearchExpungedGalleries'.tr, style: const TextStyle(fontSize: 15)),
      trailing: Switch(
        value: searchConfig.onlySearchExpungedGalleries,
        onChanged: (bool value) => setState(() => searchConfig.onlySearchExpungedGalleries = value),
      ),
    );
  }

  Widget _buildOnlySearchGalleriesWithTorrentsSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('onlyShowGalleriesWithTorrents'.tr, style: const TextStyle(fontSize: 15)),
      trailing: Switch(
        value: searchConfig.onlyShowGalleriesWithTorrents,
        onChanged: (bool value) => setState(() => searchConfig.onlyShowGalleriesWithTorrents = value),
      ),
    );
  }

  Widget _buildPageRangeSelector() {
    final label = [
      Text('pagesBetween'.tr, style: const TextStyle(fontSize: 15)),
      GestureDetector(
        child: const Icon(Icons.help, size: 15).marginOnly(left: 4),
        onTap: () => toast('pageRangeSelectHint'.tr, isShort: false),
      ),
    ];
    final fields = [
      _pageRangeField(searchConfig.pageAtLeast, (value) => searchConfig.pageAtLeast = value),
      Text('to'.tr),
      _pageRangeField(searchConfig.pageAtMost, (value) => searchConfig.pageAtMost = value),
    ];
    if (UIConfig.isMacOS) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: label),
            Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: fields),
          ],
        ),
      );
    }
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Row(mainAxisSize: MainAxisSize.min, children: label),
      trailing: SizedBox(width: 110, child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: fields)),
    );
  }

  Widget _pageRangeField(int? initial, ValueChanged<int?> onChanged) {
    return SizedBox(
      width: 40,
      child: CupertinoTextField(
        controller: TextEditingController(text: initial?.toString()),
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).textTheme.bodyLarge?.color),
        onChanged: (value) => onChanged(int.tryParse(value)),
      ),
    );
  }

  Widget _buildRatingSelector() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('minimumRating'.tr, style: const TextStyle(fontSize: 15)),
      trailing: SizedBox(
        width: UIConfig.isMacOS ? 32 + MediaQuery.textScalerOf(context).scale(18) : 50,
        child: DropdownButton<int>(
          value: searchConfig.minimumRating,
          elevation: 4,
          isExpanded: UIConfig.isMacOS,
          onChanged: (int? newValue) {
            setState(() {
              searchConfig.minimumRating = newValue!;
            });
          },
          items: const [
            DropdownMenuItem(child: Text('1'), value: 1),
            DropdownMenuItem(child: Text('2'), value: 2),
            DropdownMenuItem(child: Text('3'), value: 3),
            DropdownMenuItem(child: Text('4'), value: 4),
            DropdownMenuItem(child: Text('5'), value: 5),
          ],
        ),
      ),
    );
  }

  Widget _buildDisableFilterForLanguageSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('disableFilterForLanguage'.tr, style: const TextStyle(fontSize: 15)),
      trailing: Switch(
        value: searchConfig.disableFilterForLanguage,
        onChanged: (bool value) => setState(() => searchConfig.disableFilterForLanguage = value),
      ),
    );
  }

  Widget _buildDisableFilterForUploaderSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('disableFilterForUploader'.tr, style: const TextStyle(fontSize: 15)),
      trailing: Switch(
        value: searchConfig.disableFilterForUploader,
        onChanged: (bool value) => setState(() => searchConfig.disableFilterForUploader = value),
      ),
    );
  }

  Widget _buildDisableFilterForTagsSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('disableFilterForTags'.tr, style: const TextStyle(fontSize: 15)),
      trailing: Switch(
        value: searchConfig.disableFilterForTags,
        onChanged: (bool value) => setState(() => searchConfig.disableFilterForTags = value),
      ),
    );
  }

  Widget _buildTag({
    required String category,
    required bool enabled,
    Color? color,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
    VoidCallback? onSecondaryTap,
  }) {
    final tag = EHGalleryCategoryTag(
      category: UIConfig.isMacOS && color == null ? category.tr : category,
      width: UIConfig.isMacOS ? null : 115,
      height: UIConfig.isMacOS ? null : 30,
      enabled: enabled,
      color: color ?? UIConfig.galleryCategoryColor[category],
      textStyle: const TextStyle(height: 1, fontSize: 16, color: UIConfig.galleryCategoryTagTextColor),
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTap: onSecondaryTap,
    );
    if (!UIConfig.isMacOS) {
      return tag;
    }
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 30), child: tag),
      ),
    );
  }

  void _resetAllConfig() {
    hideSuggestions();
    _replaceInput('');
    setState(() {
      searchConfig = SearchConfig(searchType: searchConfig.searchType, publishDateOrder: searchConfig.publishDateOrder);
      isDoubleBackspace = false;
      _newOperator = SearchTagOperator.include;
    });
  }

  Future<void> _handleDeleteConfig() async {
    hideSuggestions();
    bool? result = await Get.dialog(EHDialog(title: 'delete'.tr + '?'));

    if (mounted && result == true) {
      backRoute(result: <String, dynamic>{'delete': true});
    }
  }

  /// double backspace to delete last selected tag
  void _handleDeleteTag(KeyEvent event) {
    if (event is! KeyDownEvent) {
      return;
    }
    if (event.logicalKey != LogicalKeyboardKey.backspace) {
      return;
    }
    if (searchConfig.keyword?.isNotEmpty ?? false) {
      return;
    }
    if (searchConfig.tags?.isEmpty ?? true) {
      return;
    }
    if (!isDoubleBackspace) {
      isDoubleBackspace = true;
      return;
    }
    isDoubleBackspace = false;
    setState(() => searchConfig.tags!.removeLast());
  }

  bool get _composing => _keywordController.value.isComposingRangeValid && !_keywordController.value.composing.isCollapsed;

  void _replaceInput(String text) {
    searchConfig.keyword = text;
    _previousInput = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    _keywordController.value = _previousInput;
  }

  void _inputChanged() {
    final previous = _previousInput;
    final value = _previousInput = _keywordController.value;
    if (previous.text == value.text && previous.composing == value.composing) {
      return;
    }
    searchConfig.keyword = value.text;
    isDoubleBackspace = false;
    hideSuggestions();
    // Editing a Mac filter or saved search is local. The site lookup requires an explicit click.
    if (_composing || value.text.trim().isEmpty || (UIConfig.isMacOS && !tagTranslationService.isReady)) {
      return;
    }
    final revision = _suggestionRevision;
    _suggestionTimer = Timer(const Duration(milliseconds: 300), () => _loadSuggestions(value.text, revision));
  }

  Future<void> _loadSuggestions(String keyword, int revision, {bool fromSite = false}) async {
    try {
      final List<TagAutoCompletionMatch> matches;
      if (fromSite) {
        matches = await fetchOfficialSearchTagSuggestions(keyword);
      } else if (UIConfig.isMacOS) {
        matches = await tagTranslationService.searchTags(keyword, limit: 100);
      } else {
        matches = await fetchSearchTagSuggestions(keyword);
      }
      if (!mounted || revision != _suggestionRevision || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (UIConfig.isMacOS) {
        if (matches.isNotEmpty || fromSite) {
          setState(() => _inlineSuggestions = matches);
        }
      } else if (matches.isNotEmpty) {
        overlayEntry = _buildSuggestions(matches);
        Overlay.of(context).insert(overlayEntry!);
      }
    } catch (error, stack) {
      log.error('Could not load tag suggestions', error, stack);
    }
  }

  void _useSuggestion(TagAutoCompletionMatch match) {
    if (_composing) {
      return;
    }
    searchConfig.keyword = _keywordController.text;
    if (!searchConfig.applySearchTagSuggestion(
      searchText: match.searchText,
      matchStart: match.matchStart,
      tag: match.tagData,
      operatorPrefix: match.operator,
      defaultOperator: _newOperator,
    )) {
      return;
    }
    hideSuggestions();
    _replaceInput(searchConfig.keyword!);
    setState(() {});
    focusNode.requestFocus();
  }

  KeyEventResult _handleFieldKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (_composing) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (_inlineSuggestions != null && event.logicalKey == LogicalKeyboardKey.escape) {
      hideSuggestions();
      return KeyEventResult.handled;
    }
    if (_inlineSuggestions?.isNotEmpty == true && event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _suggestionFocus.traversalDescendants.firstOrNull?.requestFocus();
      return KeyEventResult.handled;
    }
    _handleDeleteTag(event);
    return KeyEventResult.ignored;
  }

  void _cancelSuggestionLookup() {
    _suggestionTimer?.cancel();
    _suggestionRevision++;
    overlayEntry?.remove();
    overlayEntry?.dispose();
    overlayEntry = null;
  }

  void hideSuggestions() {
    _cancelSuggestionLookup();
    if (_inlineSuggestions != null) {
      setState(() => _inlineSuggestions = null);
    }
  }

  void addSearchTag(TagData tag) {
    searchConfig.tags ??= [];
    if (searchConfig.tags!.any((t) => t.namespace == tag.namespace && t.key == tag.key)) {
      return;
    }

    setState(() {
      searchConfig.tags!.add(tag);
    });
  }

  void checkAndBack() {
    hideSuggestions();
    if (widget.type == EHSearchConfigDialogType.filter) {
      backRoute(result: {'searchConfig': searchConfig, 'quickSearchName': quickSearchName});
      return;
    }

    if (quickSearchName?.isEmpty ?? true) {
      toast('pleaseInputValidName'.tr);
      return;
    }

    backRoute(result: {'searchConfig': searchConfig, 'quickSearchName': quickSearchName});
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
