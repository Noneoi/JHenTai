import 'package:extended_image/extended_image.dart' show ExtendedRawImage;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/widget/eh_wheel_scroll_listener.dart';
import 'package:photo_view/photo_view_gallery.dart';

import '../../../../setting/read_setting.dart';
import '../base/base_layout.dart';
import 'horizontal_page_layout_logic.dart';
import 'horizontal_page_layout_state.dart';
import 'reader_hold_zoom.dart';
import 'reader_single_page.dart';

class HorizontalPageLayout extends BaseLayout {
  HorizontalPageLayout({Key? key}) : super(key: key);

  @override
  final HorizontalPageLayoutLogic logic = Get.put<HorizontalPageLayoutLogic>(HorizontalPageLayoutLogic(), permanent: true);

  final HorizontalPageLayoutState state = Get.find<HorizontalPageLayoutLogic>().state;

  @override
  Widget wrapDecodedPage(int index, Widget frame, {ExtendedRawImage? original}) {
    if (!GetPlatform.isMacOS) {
      return frame;
    }
    final pixels = original?.image;
    final source = original?.sourceRect?.size ?? (pixels == null ? null : Size(pixels.width.toDouble(), pixels.height.toDouble()));
    final gestures = Obx(() => ReaderHoldZoom(
          enabled: readSetting.holdToZoom.value,
          page: index,
          pages: logic.pageController,
          focus: readPageState.focusNode,
          child: frame,
        ));
    return ReaderSinglePage.decoded(source, original?.fit ?? BoxFit.contain, frame, interactiveFrame: gestures);
  }

  @override
  Widget buildBody(BuildContext context) {
    return EHWheelListener(
      onPointerScroll: logic.readPageLogic.isInFitWidthReadDirection ? null : logic.onPointerScroll,
      child: PhotoViewGallery.builder(
        backgroundDecoration: const BoxDecoration(),
        itemCount: readPageState.readPageInfo.pageCount,
        scrollPhysics: const ClampingScrollPhysics(),
        pageController: logic.pageController,
        cacheExtent: readPageState.readPageInfo.mode == ReadMode.online
            ? readSetting.preloadPageCount.value.toDouble()
            : readSetting.preloadPageCountLocal.value.toDouble(),
        reverse: logic.readPageLogic.isInRight2LeftDirection,
        builder: (context, index) => zoomPage(
          child: Obx(() {
            Widget item = buildItem(context, index);

            if (GetPlatform.isMacOS) {
              return ReaderSinglePage(
                key: ValueKey(index),
                session: readPageLogic.singlePageZoom,
                index: index,
                fitWidth: readPageLogic.isInFitWidthReadDirection,
                corner: readSetting.singlePageStartCorner.value,
                child: item,
              );
            }
            if (logic.readPageLogic.isInFitWidthReadDirection) {
              item = Center(child: SingleChildScrollView(controller: ScrollController(), child: item));
            }

            return item;
          }),
        ),
      ),
    );
  }
}
