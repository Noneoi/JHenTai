import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../../../setting/read_setting.dart';
import '../base/base_layout_logic.dart';
import '../base/list_layout_logic_mixin.dart';

class VerticalListLayoutLogic extends BaseLayoutLogic with ListLayoutLogicMixin {
  final String verticalLayoutId = 'verticalLayoutId';
  Worker? _widthListener;

  @override
  void onInit() {
    super.onInit();
    _widthListener = everAll([
      readSetting.imageRegionWidthRatio,
      readSetting.portraitImageRegionWidthRatio,
      readSetting.landscapeImageRegionWidthRatio,
    ], (_) {
      readPageLogic.clearImageContainerSized();
      updateSafely([verticalLayoutId]);
    });
  }

  @override
  void onClose() {
    _widthListener?.dispose();
    super.onClose();
  }

  @override
  bool handlesDirection(ReadDirection direction) => direction == ReadDirection.top2bottomList;

  @override
  int nextImage(List<ItemPosition> items) {
    final last = items.last;
    return last.itemLeadingEdge > 0 && last.itemTrailingEdge > 1 ? last.index : last.index + 1;
  }

  @override
  double screenDistance(ScrollPosition position) {
    final context = position.context.notificationContext;
    final padding = context == null ? EdgeInsets.zero : MediaQuery.maybePaddingOf(context) ?? EdgeInsets.zero;
    final top = readSetting.enableImmersiveMode.value ? 0.0 : padding.top;
    final height = position.viewportDimension - padding.bottom - top;
    return height > 0 ? height : position.viewportDimension;
  }

  double get _imageWidth => readPageState.displayRegionSize.width * readPageLogic.effectiveImageRegionWidthRatio / 100;

  @override
  Size getPlaceHolderSize(int imageIndex) => readPageState.imageContainerSizes[imageIndex] ?? Size(_imageWidth, readPageState.displayRegionSize.height / 2);

  @override
  Size getImageLayoutLimit(Size originalSize) => Size(_imageWidth, double.infinity);
}
