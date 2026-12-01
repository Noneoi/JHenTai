import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout_state.dart';
import 'package:jhentai/src/widget/eh_wheel_scroll_listener.dart';
import 'package:photo_view/photo_view_gallery.dart';

import '../../../../setting/read_setting.dart';
import '../base/base_layout.dart';
import 'horizontal_double_column_layout_logic.dart';

class HorizontalDoubleColumnLayout extends BaseLayout {
  HorizontalDoubleColumnLayout({Key? key}) : super(key: key);

  @override
  final HorizontalDoubleColumnLayoutLogic logic = Get.put<HorizontalDoubleColumnLayoutLogic>(HorizontalDoubleColumnLayoutLogic(), permanent: true);

  final HorizontalDoubleColumnLayoutState state = Get.find<HorizontalDoubleColumnLayoutLogic>().state;

  @override
  Widget buildBody(BuildContext context) {
    return EHWheelListener(
      onPointerScroll: logic.onPointerScroll,
      child: FutureBuilder(
        future: logic.initCompleter.future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.done) {
            return PhotoViewGallery.builder(
              backgroundDecoration: const BoxDecoration(),
              enableCtrlScrollZoom: true,
              scrollPhysics: const ClampingScrollPhysics(),
              pageController: state.pageController,
              cacheExtent: readPageState.readPageInfo.mode == ReadMode.online
                  ? (readSetting.preloadPageCount.value.toDouble() + 1) / 2
                  : (readSetting.preloadPageCountLocal.value.toDouble() + 1) / 2,
              reverse: logic.readPageLogic.isInRight2LeftDirection,
              itemCount: state.pageCount,
              builder: (context, index) => PhotoViewGalleryPageOptions.customChild(
                initialScale: 1.0,
                minScale: 1.0,
                maxScale: 2.5,
                scaleStateCycle: readSetting.enableDoubleTapToScaleUp.isTrue ? logic.scaleStateCycle : null,
                enableTapDragZoom: readSetting.enableTapDragToScaleUp.isTrue,
                child: _buildDoubleColumnItem(context, index),
              ),
            );
          }
          return Container();
        },
      ),
    );
  }

  Widget? _buildDoubleColumnItem(BuildContext context, int pageIndex) {
    List<int> displayImageIndexes = logic.computeImagesInPageIndex(pageIndex);
    if (displayImageIndexes.isEmpty) {
      return null;
    }

    if (logic.readPageLogic.isInRight2LeftDirection) {
      displayImageIndexes.reverseRange(0, displayImageIndexes.length);
    }

    if (displayImageIndexes.length == 1) {
      return Center(child: buildItem(context, displayImageIndexes[0]));
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        buildItem(context, displayImageIndexes[0]),
        SizedBox(width: readSetting.imageSpace.value.toDouble()),
        buildItem(context, displayImageIndexes[1]),
      ],
    );
  }

  @override
  void onImageSized(int index, Size imageSize) {
    if (imageSize.width > imageSize.height && !state.isSpreadPage[index]) {
      logic.updateSpreadPage(index);
    } else {
      super.onImageSized(index, imageSize);
    }
  }
}
