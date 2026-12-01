import 'package:animate_do/animate_do.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/pages/base/base_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/gallery_image/gallery_image_page_logic.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_logic_mixin.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_state_mixin.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/search_util.dart';

import '../../../routes/routes.dart';
import '../../../service/tag_translation_service.dart';
import '../../../utils/route_util.dart';
import '../../../widget/eh_gallery_collection.dart';
import '../../../widget/eh_gallery_list_card_.dart';
import '../../../widget/eh_search_config_dialog.dart';
import '../../../widget/eh_wheel_speed_controller.dart';
import '../../../widget/gallery_viewport.dart';
import '../macos_search_card_download.dart';
import '../search_history_controls.dart';
import '../search_resume_controls.dart';
import '../search_page_navigation.dart';

mixin SearchPageMixin<L extends SearchPageLogicMixin, S extends SearchPageStateMixin> on BasePage<L, S> {
  @override
  L get logic;

  @override
  S get state;

  bool get _macGallerySearch => UIConfig.isMacOS && logic.isGalleryQuery;

  @override
  GalleryCoverBuilder? get decorateGalleryCover => _macGallerySearch ? buildMacosSearchCardCover : null;

  @override
  GalleryCardBuilder? get decorateGalleryCard {
    final target = logic.searchResumeResult.value?.gallery;
    if (target == null) {
      return null;
    }
    return (row, _, card) => identical(row, target)
        ? Builder(
            key: ValueKey('search-position-gallery-${row.gid}-${row.token}'),
            builder: (context) => Semantics(
              container: true,
              label: 'GID ${row.gid}',
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(border: Border.all(color: Theme.of(context).colorScheme.primary, width: 2)),
                child: card,
              ),
            ),
          )
        : card;
  }

  @override
  GalleryViewportController? get galleryViewport => _macGallerySearch ? state.galleryViewport : null;

  @override
  VoidCallback? get autoLoadMore {
    if (!_macGallerySearch) {
      return super.autoLoadMore;
    }
    return logic.autoLoadSearchPage;
  }

  @override
  Widget buildListBody(BuildContext context) {
    final results = super.buildListBody(context);
    if (!_macGallerySearch) {
      return results;
    }
    // Keep card feedback in its own search pane.
    return ScaffoldMessenger(child: Scaffold(backgroundColor: Colors.transparent, body: SearchResumeResults(logic: logic, child: results)));
  }

  List<Widget> buildActionButtons(BuildContext context, {VisualDensity? visualDensity, double? compactSize, double? spacing}) {
    final BoxConstraints? buttonConstraints = compactSize == null ? null : BoxConstraints.tightFor(width: compactSize, height: compactSize);
    final EdgeInsetsGeometry? buttonPadding = compactSize == null ? null : EdgeInsets.zero;

    final List<Widget> buttons = [
      IconButton(
        icon: const Icon(Icons.attach_file),
        onPressed: logic.handleFileSearch,
        visualDensity: visualDensity,
        constraints: buttonConstraints,
        padding: buttonPadding,
      ),
      IconButton(
        icon: const Icon(Icons.restore),
        onPressed: logic.handleTapJumpButton,
        visualDensity: visualDensity,
        constraints: buttonConstraints,
        padding: buttonPadding,
      ),
      IconButton(
        icon: Icon(state.bodyType == SearchPageBodyType.galleries ? Icons.search : Icons.image_outlined),
        onPressed: logic.toggleBodyType,
        visualDensity: visualDensity,
        constraints: buttonConstraints,
        padding: buttonPadding,
      ),
      IconButton(
        icon: Icon(logic.searchFiltersSuspended ? Icons.filter_alt_off_outlined : Icons.filter_alt_outlined),
        tooltip: (logic.searchFiltersSuspended ? 'searchFiltersPaused' : 'filter').tr,
        onPressed: () => logic.handleTapFilterButton(EHSearchConfigDialogType.filter),
        visualDensity: visualDensity,
        constraints: buttonConstraints,
        padding: buttonPadding,
      ),
      if (UIConfig.isMacOS)
        PopupMenuButton<VoidCallback>(
          key: const ValueKey('search-position-menu'),
          tooltip: 'searchMoreActions'.tr,
          icon: const Icon(Icons.manage_search),
          style: IconButton.styleFrom(visualDensity: visualDensity),
          onSelected: (run) => run(),
          itemBuilder: (_) => [
            ...adjacentSearchPageItems(context, logic),
            ...temporarySearchFilterItems(context, logic),
            PopupMenuItem(
              enabled: state.redirectUrl == null,
              value: () {
                if (context.mounted && isSearchPageVisible(context, logic)) {
                  handleAddQuickSearch();
                }
              },
              child: Text('saveAsQuickSearch'.tr),
            ),
            PopupMenuItem(value: () => chooseSearchPosition(context, logic), enabled: logic.canSaveSearchResumePosition, child: Text('saveSearchPosition'.tr)),
            PopupMenuItem(value: () => showSearchPositions(context), child: Text('savedSearchPositions'.tr)),
          ],
        ),
      IconButton(
        icon: const Icon(Icons.more_vert),
        tooltip: 'quickSearch'.tr,
        onPressed: () => toRoute(Routes.quickSearch),
        visualDensity: visualDensity,
        constraints: buttonConstraints,
        padding: buttonPadding,
      ),
    ];

    if (spacing == null) {
      return buttons;
    }

    return [
      for (var i = 0; i < buttons.length; i++) ...[
        if (i > 0) SizedBox(width: spacing),
        buttons[i],
      ],
    ];
  }

  TextEditingController _searchInputController() {
    final text = state.searchConfig.keyword ?? '';
    final controller = UIConfig.isMacOS ? (state.searchInputController ??= TextEditingController()) : TextEditingController();
    if (controller.text != text || !controller.selection.isValid) {
      controller.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    }
    return controller;
  }

  bool get _composing {
    final value = state.searchInputController?.value;
    return value != null && value.isComposingRangeValid && !value.composing.isCollapsed;
  }

  Widget buildSearchField() {
    return GetBuilder<L>(
      global: false,
      init: logic,
      id: logic.searchFieldId,
      builder: (_) => SizedBox(
        height: styleSetting.isInDesktopLayout ? UIConfig.desktopSearchBarHeight : UIConfig.mobileV2SearchBarHeight,
        child: FutureBuilder(
          future: state.searchConfigInitCompleter.future,
          builder: (_, __) => TextField(
            focusNode: state.searchFieldFocusNode,
            textInputAction: TextInputAction.search,
            controller: _searchInputController(),
            style: const TextStyle(fontSize: 15),
            textAlignVertical: TextAlignVertical.center,
            decoration: InputDecoration(
              isDense: true,
              hintText: 'search'.tr,
              contentPadding: EdgeInsets.zero,
              labelStyle: const TextStyle(fontSize: 15),
              floatingLabelStyle: const TextStyle(fontSize: 10),
              labelText: state.searchConfig.tags?.isEmpty ?? true ? null : state.searchConfig.computeTagKeywords(withTranslation: false, separator: ' / '),
              prefixIcon: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(child: const Icon(Icons.search), onTap: logic.handleClearAndRefresh),
              ),
              prefixIconConstraints: BoxConstraints(
                minHeight: styleSetting.isInDesktopLayout ? UIConfig.desktopSearchBarHeight : UIConfig.mobileV2SearchBarHeight,
                minWidth: styleSetting.isInDesktopLayout ? 32 : 52,
              ),
              suffixIcon: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(child: const Icon(Icons.cancel), onTap: logic.handleTapClearButton),
              ),
              suffixIconConstraints: BoxConstraints(
                minHeight: styleSetting.isInDesktopLayout ? UIConfig.desktopSearchBarHeight : UIConfig.mobileV2SearchBarHeight,
                minWidth: styleSetting.isInDesktopLayout ? 24 : 40,
              ),
            ),
            onTap: () {
              if (state.bodyType == SearchPageBodyType.galleries) {
                state.hideSearchHistory = false;
                logic.toggleBodyType();
              }
            },
            onChanged: logic.onInputChanged,
            onEditingComplete: UIConfig.isMacOS ? () {} : null,
            onSubmitted: (_) {
              if (!_composing) {
                logic.handleClearAndRefresh();
              }
            },
          ),
        ),
      ),
    );
  }

  Widget buildOpenGalleryArea() {
    if (state.inputGalleryUrl == null && state.inputGalleryImagePageUrl == null) {
      return const SizedBox();
    }

    return Container(
      margin: const EdgeInsets.only(top: 8),
      child: ListTile(
        title: Text('openGallery'.tr),
        subtitle: Text(state.inputGalleryUrl?.url ?? state.inputGalleryImagePageUrl!.url, maxLines: 1, overflow: TextOverflow.ellipsis),
        leading: const Icon(Icons.open_in_new),
        onTap: () {
          state.searchFieldFocusNode.unfocus();

          if (state.inputGalleryUrl != null) {
            toRoute(Routes.details, arguments: DetailsPageArgument(galleryUrl: state.inputGalleryUrl!));
          } else if (state.inputGalleryImagePageUrl != null) {
            openGalleryImageLink(state.inputGalleryImagePageUrl!);
          }
        },
      ),
    );
  }

  Widget buildSuggestionAndHistoryBody(BuildContext context) {
    return EHWheelSpeedController(
      controller: state.scrollController,
      child: CustomScrollView(
        key: const PageStorageKey('suggestionBody'),
        controller: state.scrollController,
        scrollBehavior: UIConfig.scrollBehaviourWithScrollBarWithMouse,
        slivers: [
          SearchHistorySection(
            logic: logic,
            draft: state.searchConfig.keyword ?? '',
            onUse: (raw) {
              if (UIConfig.isMacOS) {
                _fillHistory(raw);
              } else {
                newSearch(keyword: '$raw ');
              }
            },
            onAppend: (raw) => _fillHistory('${(state.searchConfig.keyword ?? '').trimRight()} $raw'.trimLeft()),
          ),
          buildSuggestions(context),
        ],
      ),
    );
  }

  void _fillHistory(String value) {
    if (!state.searchConfigInitCompleter.isCompleted) {
      return;
    }
    state.searchConfig.keyword = value;
    logic.update([logic.searchFieldId, logic.suggestionBodyId]);
    if (UIConfig.isMacOS) {
      state.searchFieldFocusNode.requestFocus();
    }
  }

  Widget buildSuggestions(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.only(top: 16, bottom: 400),
      sliver: SliverList.builder(
        itemBuilder: (context, index) {
          final match = state.suggestions[index];
          return FadeIn(
            duration: const Duration(milliseconds: 400),
            child: ListTile(
              title: highlightRawTag(
                context,
                match,
                TextStyle(fontSize: UIConfig.searchPageSuggestionTitleTextSize, color: UIConfig.searchPageSuggestionTitleColor(context)),
                const TextStyle(fontSize: UIConfig.searchPageSuggestionTitleTextSize, color: UIConfig.searchPageSuggestionHighlightColor),
              ),
              subtitle: match.tagData.tagName == null
                  ? null
                  : highlightTranslatedTag(
                      context,
                      match,
                      TextStyle(fontSize: UIConfig.searchPageSuggestionSubTitleTextSize, color: UIConfig.searchPageSuggestionSubTitleColor(context)),
                      const TextStyle(fontSize: UIConfig.searchPageSuggestionSubTitleTextSize, color: UIConfig.searchPageSuggestionHighlightColor),
                    ),
              leading: Icon(Icons.search, color: UIConfig.searchPageSuggestionTitleColor(context)),
              dense: true,
              minLeadingWidth: 20,
              visualDensity: const VisualDensity(vertical: -1),
              onTap: () {
                if (!_composing && state.searchConfigInitCompleter.isCompleted && state.searchConfig.keyword == match.searchText) {
                  final prefix = match.searchText.substring(0, match.matchStart);
                  state.searchConfig.keyword = '$prefix${match.operator ?? ''}${match.tagData.namespace}:"${match.tagData.key}\$" ';
                  state.searchFieldFocusNode.requestFocus();
                  logic.update([logic.searchFieldId]);
                }
              },
            ),
          );
        },
        itemCount: state.suggestions.length,
      ),
    );
  }
}

RichText highlightRawTag(BuildContext context, TagAutoCompletionMatch match, TextStyle? style, TextStyle? highlightStyle, {bool singleLine = false}) {
  final children = <TextSpan>[if (match.operator != null) TextSpan(text: match.operator, style: style)];

  if (match.namespaceMatch == null) {
    children.add(TextSpan(text: match.tagData.namespace, style: style));
  } else {
    children.addAll(
      [
        TextSpan(text: match.tagData.namespace.substring(0, match.namespaceMatch!.start), style: style),
        TextSpan(text: match.tagData.namespace.substring(match.namespaceMatch!.start, match.namespaceMatch!.end), style: highlightStyle),
        TextSpan(text: match.tagData.namespace.substring(match.namespaceMatch!.end), style: style),
      ],
    );
  }

  bool namespaceTotalMatch = match.namespaceMatch != null && match.namespaceMatch!.start == 0 && match.namespaceMatch!.end == match.tagData.namespace.length;
  children.add(TextSpan(text: ' : ', style: namespaceTotalMatch ? highlightStyle : style));

  if (match.keyMatch == null) {
    children.add(TextSpan(text: match.tagData.key, style: style));
  } else {
    children.addAll(
      [
        TextSpan(text: match.tagData.key.substring(0, match.keyMatch!.start), style: style),
        TextSpan(text: match.tagData.key.substring(match.keyMatch!.start, match.keyMatch!.end), style: highlightStyle),
        TextSpan(text: match.tagData.key.substring(match.keyMatch!.end), style: style),
      ],
    );
  }

  return RichText(
    text: TextSpan(children: children),
    maxLines: singleLine ? 1 : null,
    overflow: TextOverflow.ellipsis,
  );
}

RichText highlightTranslatedTag(BuildContext context, TagAutoCompletionMatch match, TextStyle? style, TextStyle? highlightStyle, {bool singleLine = false}) {
  final children = <TextSpan>[if (match.operator != null) TextSpan(text: match.operator, style: style)];
  final namespace = match.tagData.translatedNamespace;
  if (match.tagData.tagName == null) {
    return RichText(text: TextSpan(children: children));
  }
  if (namespace != null) {
    final range = match.translatedNamespaceMatch;
    if (range == null) {
      children.add(TextSpan(text: namespace, style: style));
    } else {
      children.addAll([
        TextSpan(text: namespace.substring(0, range.start), style: style),
        TextSpan(text: namespace.substring(range.start, range.end), style: highlightStyle),
        TextSpan(text: namespace.substring(range.end), style: style),
      ]);
    }
    final fullMatch = range != null && range.start == 0 && range.end == namespace.length;
    children.add(TextSpan(text: ' : ', style: fullMatch ? highlightStyle : style));
  }

  if (match.tagNameMatch == null) {
    children.add(TextSpan(text: match.tagData.tagName!, style: style));
  } else {
    children.addAll(
      [
        TextSpan(text: match.tagData.tagName!.substring(0, match.tagNameMatch!.start), style: style),
        TextSpan(text: match.tagData.tagName!.substring(match.tagNameMatch!.start, match.tagNameMatch!.end), style: highlightStyle),
        TextSpan(text: match.tagData.tagName!.substring(match.tagNameMatch!.end), style: style),
      ],
    );
  }

  return RichText(
    text: TextSpan(children: children),
    maxLines: singleLine ? 1 : null,
    overflow: TextOverflow.ellipsis,
  );
}
