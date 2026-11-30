import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_logic.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_state.dart';
import '../../../config/ui_config.dart';
import '../../../routes/routes.dart';
import '../../../utils/route_util.dart';
import '../../base/base_page.dart';
import '../../layout/macos_page_scroll.dart';

/// For desktop layout
class GalleryPage extends BasePage {
  const GalleryPage({Key? key}) : super(key: key, showFilterButton: true, showScroll2TopButton: true);

  @override
  GalleryPageLogic get logic => Get.put<GalleryPageLogic>(GalleryPageLogic(), permanent: true);

  @override
  GalleryPageState get state => Get.find<GalleryPageLogic>().state;

  @override
  Widget buildBody(BuildContext context) => MacosPageScroll(controller: state.scrollController, route: state.route, child: super.buildBody(context));

  @override
  List<Widget> buildAppBarActions() => [
        if (UIConfig.isMacOS)
          IconButton(
            key: const ValueKey('home-quick-search'),
            tooltip: 'quickSearch'.tr,
            icon: const Icon(Icons.bookmarks_outlined),
            onPressed: () => toRoute(Routes.quickSearch),
          ),
        ...super.buildAppBarActions(),
      ];
}
