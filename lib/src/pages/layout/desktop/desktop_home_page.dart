import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../config/ui_config.dart';
import '../../download/download_base_page.dart';
import '../../download/mixin/gallery/gallery_download_selection.dart';
import '../home_tab_scope.dart';
import 'desktop_layout_page_logic.dart';
import 'desktop_layout_page_state.dart';

class DesktopHomePage extends StatelessWidget {
  final DesktopLayoutPageLogic logic = Get.find();
  final DesktopLayoutPageState state = Get.find<DesktopLayoutPageLogic>().state;

  DesktopHomePage({super.key});

  @override
  Widget build(BuildContext context) {
    return HomeTabScope(
      selectedRoute: state.selectedHomeRoute,
      child: GetBuilder<DesktopLayoutPageLogic>(
        id: logic.leftColumnId,
        builder: (_) => Stack(
          children: state.icons.where((icon) => icon.shouldRender).mapIndexed((index, icon) {
            final isActive = state.selectedTabOrder == index;
            final page = icon.page();
            final child = usesMacosDownloadSelection && page is DownloadPage ? DownloadPage(key: state.downloadTabKey, isActive: isActive) : page;
            return Offstage(
              key: UIConfig.isMacOS ? ValueKey(icon.name) : null,
              offstage: !isActive,
              child: UIConfig.isMacOS ? ExcludeFocus(excluding: !isActive, child: child) : child,
            );
          }).toList(),
        ),
      ),
    );
  }
}
