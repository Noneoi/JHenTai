import 'package:flutter/widgets.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../../../setting/read_setting.dart';
import '../../../../utils/screen_size_util.dart';
import '../base/base_layout_logic.dart';
import '../base/list_layout_logic_mixin.dart';

class HorizontalListLayoutLogic extends BaseLayoutLogic with ListLayoutLogicMixin {
  @override
  bool handlesDirection(ReadDirection direction) => direction == ReadDirection.left2rightList || direction == ReadDirection.right2leftList;

  @override
  int nextImage(List<ItemPosition> items) => items.first.index + 1;

  @override
  Size getPlaceHolderSize(int imageIndex) =>
      readPageState.imageContainerSizes[imageIndex] ?? Size((fullScreenWidth - readSetting.imageSpace.value) / 2, double.infinity);

  @override
  Size getImageLayoutLimit(Size originalSize) => Size(double.infinity, readPageState.displayRegionSize.height);
}
