import 'dart:async';

import 'package:animate_do/animate_do.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_mixin.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';

import '../config/ui_config.dart';
import '../consts/locale_consts.dart';
import '../database/database.dart';
import '../pages/search/desktop/macos_search_filter_label.dart';
import '../pages/search/mixin/search_page_logic_mixin.dart' show fetchSearchTagSuggestions;
import '../service/log.dart';
import 'eh_gallery_category_tag.dart';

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

  final LayerLink layerLink = LayerLink();
  OverlayEntry? overlayEntry;
  final FocusNode focusNode = FocusNode();
  bool isDoubleBackspace = false;

  bool get _macFilter => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS && widget.type == EHSearchConfigDialogType.filter;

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
  }

  @override
  void dispose() {
    hideSuggestions();
    _keywordController.dispose();
    _bodyScrollController.dispose();
    _suggestionScrollController.dispose();
    focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: _macFilter ? const EdgeInsets.symmetric(horizontal: 16, vertical: 24) : null,
      child: Container(
        height: searchConfig.searchType == SearchType.favorite ? 400 : 500,
        width: _macFilter ? 400 : 200,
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
        if (widget.type == EHSearchConfigDialogType.update) IconButton(icon: const Icon(Icons.delete), onPressed: _handleDeleteConfig),
        if (widget.type == EHSearchConfigDialogType.filter) IconButton(icon: const Icon(Icons.refresh), onPressed: _resetAllConfig),
        if (widget.type == EHSearchConfigDialogType.add) const IconButton(icon: Icon(Icons.close), onPressed: backRoute),
        _macFilter ? Flexible(child: heading) : heading,
        IconButton(icon: const Icon(Icons.check), onPressed: checkAndBack),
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
    return TextField(
      decoration: InputDecoration(
        isDense: true,
        alignLabelWithHint: true,
        labelText: 'quickSearchName'.tr,
        labelStyle: const TextStyle(fontSize: 12),
      ),
      controller: TextEditingController(text: quickSearchName),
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
      child: KeyboardListener(
        focusNode: focusNode,
        onKeyEvent: _handleDeleteTag,
        child: TextField(
          decoration: InputDecoration(
            isDense: true,
            alignLabelWithHint: true,
            labelText: 'keyword'.tr,
            labelStyle: const TextStyle(fontSize: 12),
            helperText: _macFilter ? null : searchConfig.computeTagKeywords(withTranslation: true, separator: '  /  '),
            helperMaxLines: 99,
            hintText: _macFilter || (searchConfig.tags?.isEmpty ?? true) ? null : 'backspace2DeleteTag'.tr,
            hintStyle: TextStyle(fontSize: 12, color: UIConfig.searchConfigDialogFieldHintTextColor(context)),
          ),
          controller: _keywordController,
          onTap: hideSuggestions,
          onChanged: (keyword) {
            searchConfig.keyword = keyword;
            waitAndSearchTags(keyword);
          },
          onSubmitted: (keyword) {
            searchConfig.keyword = '';
            _keywordController.clear();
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
    if (!_macFilter) {
      return field;
    }
    final tags = searchConfig.tags;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tags != null && tags.isNotEmpty) ...[
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (int i = 0; i < tags.length; i++)
                InputChip(
                  label: Text(macosSearchTagLabel(tags[i]), maxLines: 1, overflow: TextOverflow.ellipsis),
                  deleteIcon: Icon(Icons.close, key: ValueKey('macos-search-dialog-remove-tag-$i'), size: 16),
                  deleteButtonTooltipMessage: 'removeSearchFilter'.trParams({'filter': macosSearchTagLabel(tags[i])}),
                  visualDensity: VisualDensity.compact,
                  onDeleted: () {
                    hideSuggestions();
                    setState(() => tags.removeAt(i));
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        field,
      ],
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

  OverlayEntry _buildSuggestions(String keyword, List<TagAutoCompletionMatch> suggestions) {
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
                currentKeyword: keyword,
                suggestions: suggestions,
                onTapSuggestion: (TagData tagData) {
                  hideSuggestions();
                  searchConfig.keyword = '';
                  _keywordController.clear();
                  addSearchTag(tagData);
                },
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
    if (_macFilter && currentLanguage != null && !languages.contains(currentLanguage)) {
      languages.add(currentLanguage);
    }
    final dropdown = DropdownButton<String?>(
      value: currentLanguage,
      elevation: 4,
      isExpanded: _macFilter,
      alignment: AlignmentDirectional.centerEnd,
      onChanged: (String? value) => setState(() => searchConfig.language = value),
      menuMaxHeight: 200,
      items: [
        DropdownMenuItem(value: null, child: Text((_macFilter ? 'none' : 'nope').tr)),
        for (final language in languages)
          DropdownMenuItem(
            value: language,
            child: Text(_macFilter ? macosSearchLanguageName(language) : language.capitalizeFirst!, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
    );
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('language'.tr, style: const TextStyle(fontSize: 15)),
      trailing: _macFilter ? FractionallySizedBox(widthFactor: 0.55, child: dropdown) : dropdown,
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
    if (_macFilter) {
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
        width: _macFilter ? 32 + MediaQuery.textScalerOf(context).scale(18) : 50,
        child: DropdownButton<int>(
          value: searchConfig.minimumRating,
          elevation: 4,
          isExpanded: _macFilter,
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
      category: _macFilter && color == null ? category.tr : category,
      width: _macFilter ? null : 115,
      height: _macFilter ? null : 30,
      enabled: enabled,
      color: color ?? UIConfig.galleryCategoryColor[category],
      textStyle: const TextStyle(height: 1, fontSize: 16, color: UIConfig.galleryCategoryTagTextColor),
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTap: onSecondaryTap,
    );
    if (!_macFilter) {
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
    _keywordController.clear();
    setState(() {
      searchConfig = SearchConfig(searchType: searchConfig.searchType, publishDateOrder: searchConfig.publishDateOrder);
      isDoubleBackspace = false;
    });
  }

  Future<void> _handleDeleteConfig() async {
    hideSuggestions();
    bool? result = await Get.dialog(EHDialog(title: 'delete'.tr + '?'));

    if (mounted && result == true) {
      quickSearchService.removeQuickSearch(quickSearchName!);
      backRoute();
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

  void waitAndSearchTags(String keyword) {
    hideSuggestions();
    if (keyword.trim().isEmpty) {
      return;
    }

    final revision = _suggestionRevision;
    _suggestionTimer = Timer(const Duration(milliseconds: 300), () async {
      try {
        final matches = await fetchSearchTagSuggestions(keyword);
        if (!mounted || revision != _suggestionRevision || matches.isEmpty || ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        overlayEntry = _buildSuggestions(keyword, matches);
        Overlay.of(context).insert(overlayEntry!);
      } catch (error, stack) {
        log.error('Could not load tag suggestions', error, stack);
      }
    });
  }

  void hideSuggestions() {
    _suggestionTimer?.cancel();
    _suggestionRevision++;
    overlayEntry?.remove();
    overlayEntry?.dispose();
    overlayEntry = null;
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
  final String currentKeyword;
  final List<TagAutoCompletionMatch> suggestions;
  final ValueChanged<TagData> onTapSuggestion;
  final ScrollController scrollController;

  const SearchSuggestionList({
    Key? key,
    required this.currentKeyword,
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
              onTap: () => onTapSuggestion(suggestions[index].tagData),
            ),
          );
        },
      ),
    );
  }
}
