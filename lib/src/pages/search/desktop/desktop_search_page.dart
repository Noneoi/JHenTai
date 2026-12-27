import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/extension/string_extension.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:jhentai/src/widget/fade_slide_widget.dart';

import '../../../config/ui_config.dart';
import '../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../mixin/scroll_to_top_page_mixin.dart';
import '../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../widget/mac_workspace_tab.dart';
import 'desktop_search_page_logic.dart';
import 'desktop_search_page_state.dart';
import 'desktop_search_page_tab_logic.dart';

class DesktopSearchPage extends StatelessWidget with Scroll2TopPageMixin {
  const DesktopSearchPage({Key? key}) : super(key: key);

  DesktopSearchPageLogic get logic => Get.isRegistered<DesktopSearchPageLogic>()
      ? Get.find<DesktopSearchPageLogic>()
      : Get.put<DesktopSearchPageLogic>(DesktopSearchPageLogic(), permanent: true);

  DesktopSearchPageState get state => Get.find<DesktopSearchPageLogic>().state;

  @override
  Scroll2TopLogicMixin get scroll2TopLogic => logic;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  Widget build(BuildContext context) {
    return GetBuilder<DesktopSearchPageLogic>(
      global: false,
      init: logic,
      id: logic.pageId,
      builder: (_) => Scaffold(
        backgroundColor: UIConfig.backGroundColor(context),
        body: SafeArea(
          child: Column(
            children: [
              buildTabBar(context).marginOnly(bottom: 8),
              buildTabView(),
            ],
          ),
        ),
        floatingActionButton: buildFloatingActionButton(),
      ),
    );
  }

  Widget buildTabBar(BuildContext context) {
    return GetBuilder<DesktopSearchPageLogic>(
      id: logic.tabBarId,
      builder: (_) => Container(
        color: usesMacosSearchWorkspace ? Theme.of(context).colorScheme.surfaceContainerLow : null,
        height: usesMacosSearchWorkspace ? MacWorkspaceTab.stripHeight(context) : UIConfig.desktopSearchTabHeight,
        padding: usesMacosSearchWorkspace ? const EdgeInsets.all(4) : null,
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: constraints.maxWidth - UIConfig.desktopSearchTabRemainingWidth),
                child: EHWheelSpeedController(
                  controller: state.tabController,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    controller: state.tabController,
                    shrinkWrap: true,
                    children: _buildTabs(context),
                  ).enableMouseDrag(withScrollBar: false),
                ),
              ),
              IconButton(
                key: usesMacosSearchWorkspace ? const ValueKey('macos-search-add-tab') : null,
                tooltip: usesMacosSearchWorkspace ? 'newSearchTab'.tr : null,
                onPressed: () => logic.addNewTab(keyword: '', loadImmediately: false),
                icon: const Icon(Icons.add),
                constraints: const BoxConstraints.tightFor(width: UIConfig.desktopSearchTabHeight, height: UIConfig.desktopSearchTabHeight),
                padding: EdgeInsets.zero,
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildTabs(BuildContext context) {
    final tabs = state.tabLogics
        .mapIndexed<Widget>(
          (index, tabLogic) => FadeSlideWidget(
            key: ValueKey(tabLogic),
            show: true,
            animateWhenInitialization: !usesMacosSearchWorkspace,
            enableOpacityTransition: false,
            slideCurve: Curves.ease,
            axis: Axis.horizontal,
            duration: UIConfig.desktopSearchTabAnimationDuration,
            child: GetBuilder<DesktopSearchPageTabLogic>(
              global: false,
              init: tabLogic,
              builder: (_) => FutureBuilder(
                future: tabLogic.state.searchConfigInitCompleter.future,
                builder: (_, __) => _SearchTab(
                  name: _tabName(index, tabLogic),
                  selected: index == state.currentTabIndex,
                  selectedColor: UIConfig.desktopSearchTabSelectedBackGroundColor(context),
                  unSelectedColor: UIConfig.desktopSearchTabUnSelectedBackGroundColor(context),
                  selectedTextColor: UIConfig.desktopSearchTabSelectedTextColor(context),
                  unSelectedTextColor: UIConfig.desktopSearchTabUnSelectedTextColor(context),
                  onTap: () => logic.handleTapTab(index),
                  closeKey: usesMacosSearchWorkspace ? ValueKey('macos-search-close-tab-$index') : null,
                  onDelete: usesMacosSearchWorkspace && state.tabs.length == 1 ? null : () => logic.deleteTab(index),
                ),
              ),
            ),
          ),
        )
        .toList();
    if (usesMacosSearchWorkspace) {
      return tabs;
    }
    return tabs.joinNewElementIndexed(
      (index) => _SearchTabDivider(
        hasLeftTab: index >= 0,
        hasRightTab: index != state.tabLogics.length - 1,
        leftTabIsSelected: index == state.currentTabIndex,
        rightTabIsSelected: index == state.currentTabIndex - 1,
        selectedColor: UIConfig.desktopSearchTabSelectedBackGroundColor(context),
        unSelectedColor: UIConfig.desktopSearchTabUnSelectedBackGroundColor(context),
        backgroundColor: UIConfig.desktopSearchTabDividerBackGroundColor(context),
      ),
      joinAtFirst: true,
      joinAtLast: true,
    );
  }

  String _tabName(int index, DesktopSearchPageTabLogic tabLogic) {
    final keywords = tabLogic.state.searchConfig.computeFullKeywords();
    final fallback = '${'tab'.tr} ${index + 1}';
    if (usesMacosSearchWorkspace) {
      if (tabLogic.isImageQuery) {
        return 'searchByImage'.tr;
      }
      return tabLogic.savedSearchName ?? (keywords.isEmpty ? fallback : keywords);
    }
    if (index == state.currentTabIndex && tabLogic.state.totalCount != null) {
      return tabLogic.state.totalCount!.toPrintString();
    }
    return keywords.defaultIfEmpty(fallback);
  }

  Widget buildTabView() {
    return GetBuilder<DesktopSearchPageLogic>(
      id: logic.tabViewId,
      builder: (_) => usesMacosSearchWorkspace
          ? Expanded(child: state.tabs[state.currentTabIndex])
          : Expanded(
              key: state.tabViewKey,
              child: PageView(
                controller: state.pageController,
                physics: GetPlatform.isDesktop ? const NeverScrollableScrollPhysics() : null,
                onPageChanged: logic.onPageChanged,
                children: state.tabs,
              ),
            ),
    );
  }
}

/// imitate chrome style
class _SearchTab extends StatelessWidget {
  const _SearchTab({
    Key? key,
    required this.name,
    required this.selected,
    required this.selectedColor,
    required this.unSelectedColor,
    required this.selectedTextColor,
    required this.unSelectedTextColor,
    required this.onTap,
    required this.onDelete,
    this.closeKey,
  }) : super(key: key);

  final String name;
  final bool selected;
  final Color selectedColor;
  final Color unSelectedColor;
  final Color selectedTextColor;
  final Color unSelectedTextColor;
  final VoidCallback onTap;
  final VoidCallback? onDelete;
  final Key? closeKey;

  @override
  Widget build(BuildContext context) {
    if (usesMacosSearchWorkspace) {
      // Match the scroll step used to reveal a newly selected tab.
      return SizedBox(
        width: UIConfig.desktopSearchTabWidth + UIConfig.desktopSearchTabDividerWidth,
        child: MacWorkspaceTab(title: name, selected: selected, onSelect: onTap, onClose: onDelete, closeKey: closeKey),
      );
    }
    final content = Container(
      width: UIConfig.desktopSearchTabWidth,
      decoration: BoxDecoration(
        color: selected ? selectedColor : unSelectedColor,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: selected ? selectedTextColor : unSelectedTextColor, letterSpacing: 0.1),
            ).marginOnly(left: 2),
          ),
          if (onDelete != null)
            IconButton(
              onPressed: onDelete,
              icon: Icon(
                Icons.clear,
                color: selected ? selectedTextColor : unSelectedTextColor,
                size: UIConfig.desktopSearchTabIconSize,
              ),
              constraints: const BoxConstraints.tightFor(width: UIConfig.desktopSearchTabHeight, height: UIConfig.desktopSearchTabHeight),
              padding: EdgeInsets.zero,
            ),
        ],
      ),
    );
    return GestureDetector(onTap: onTap, child: content);
  }
}

/// implemented by 5 container
class _SearchTabDivider extends StatelessWidget {
  const _SearchTabDivider({
    Key? key,
    required this.hasLeftTab,
    required this.hasRightTab,
    required this.leftTabIsSelected,
    required this.rightTabIsSelected,
    required this.selectedColor,
    required this.unSelectedColor,
    required this.backgroundColor,
  }) : super(key: key);

  final bool hasLeftTab;

  final bool hasRightTab;

  final bool leftTabIsSelected;

  final bool rightTabIsSelected;

  final Color selectedColor;

  final Color unSelectedColor;

  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Column(
          children: [
            Container(
              width: UIConfig.desktopSearchTabDividerWidth / 2,
              height: UIConfig.desktopSearchTabHeight / 2,
              foregroundDecoration: hasLeftTab
                  ? BoxDecoration(
                      color: leftTabIsSelected ? selectedColor : unSelectedColor,
                      borderRadius: const BorderRadius.only(topRight: Radius.circular(UIConfig.desktopSearchTabDividerBorderRadius)),
                    )
                  : null,
            ),
            Container(
              width: UIConfig.desktopSearchTabDividerWidth / 2,
              height: UIConfig.desktopSearchTabHeight / 2,
              color: leftTabIsSelected || rightTabIsSelected ? selectedColor : unSelectedColor,
              foregroundDecoration: BoxDecoration(
                color: !hasLeftTab
                    ? backgroundColor
                    : rightTabIsSelected
                        ? unSelectedColor
                        : null,
                borderRadius: !hasLeftTab || rightTabIsSelected
                    ? const BorderRadius.only(bottomRight: Radius.circular(UIConfig.desktopSearchTabDividerBorderRadius))
                    : null,
              ),
            ),
          ],
        ),
        Column(
          children: [
            Container(
              width: UIConfig.desktopSearchTabDividerWidth / 2,
              height: UIConfig.desktopSearchTabHeight / 2,
              foregroundDecoration: hasRightTab
                  ? BoxDecoration(
                      color: rightTabIsSelected ? selectedColor : unSelectedColor,
                      borderRadius: const BorderRadius.only(topLeft: Radius.circular(UIConfig.desktopSearchTabDividerBorderRadius)),
                    )
                  : null,
            ),
            Container(
              width: UIConfig.desktopSearchTabDividerWidth / 2,
              height: UIConfig.desktopSearchTabHeight / 2,
              color: leftTabIsSelected || rightTabIsSelected ? selectedColor : unSelectedColor,
              foregroundDecoration: BoxDecoration(
                color: !hasRightTab
                    ? backgroundColor
                    : rightTabIsSelected
                        ? selectedColor
                        : unSelectedColor,
                borderRadius: !hasRightTab || leftTabIsSelected
                    ? const BorderRadius.only(bottomLeft: Radius.circular(UIConfig.desktopSearchTabDividerBorderRadius))
                    : null,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
