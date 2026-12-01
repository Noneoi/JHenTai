import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/setting/read_setting.dart';

import '../base/base_layout_logic.dart';
import 'horizontal_page_layout_state.dart';

class HorizontalPageLayoutLogic extends BaseLayoutLogic {
  HorizontalPageLayoutState state = HorizontalPageLayoutState();

  late PageController pageController;

  @override
  void onInit() {
    super.onInit();

    pageController = PageController(
      initialPage: readPageState.readPageInfo.currentImageIndex,
      onAttach: (position) {
        if (GetPlatform.isMacOS) {
          readPageLogic.singlePageZoom.attach(pageController, position);
        }
        pageController.jumpToPage(readPageState.readPageInfo.currentImageIndex);
      },
      onDetach: GetPlatform.isMacOS ? readPageLogic.singlePageZoom.detach : null,
    );
  }

  @override
  void onClose() {
    pageController.dispose();
    super.onClose();
  }

  @override
  void toLeft() {
    if (readPageLogic.isInRight2LeftDirection) {
      toNext();
    } else {
      toPrev();
    }
  }

  @override
  void toRight() {
    if (readPageLogic.isInRight2LeftDirection) {
      toPrev();
    } else {
      toNext();
    }
  }

  @override
  void toPrev() {
    int currentPage = pageController.page!.toInt();
    if (currentPage <= 0) {
      return readPageLogic.handleTurnPageBeyondBoundary(false);
    }

    toImageIndex(currentPage - 1);
  }

  @override
  void toNext() {
    int currentPage = pageController.page!.toInt();
    if (currentPage >= readPageState.readPageInfo.pageCount - 1) {
      return readPageLogic.handleTurnPageBeyondBoundary(true);
    }

    toImageIndex(currentPage + 1);
  }

  @override
  void jump2ImageIndex(int pageIndex) {
    pageController.jumpToPage(pageIndex);
    super.jump2ImageIndex(pageIndex);
  }

  @override
  void scroll2ImageIndex(int pageIndex, [Duration? duration]) {
    pageController.animateToPage(
      pageIndex,
      duration: duration ?? const Duration(milliseconds: 200),
      curve: Curves.ease,
    );
    super.scroll2ImageIndex(pageIndex, duration);
  }

  @override
  void enterAutoMode() {
    _enterAutoModeByTurnPage();
  }

  void _enterAutoModeByTurnPage() {
    readPageLogic.toggleMenu();

    autoModeTimer = Timer.periodic(
      Duration(milliseconds: (readSetting.autoModeInterval.value * 1000).toInt()),
      (_) {
        /// changed read setting
        if (!readPageLogic.isInSinglePageReadDirection) {
          Get.engine.addPostFrameCallback((_) {
            readPageLogic.closeAutoMode();
          });
          autoModeTimer?.cancel();
          return;
        }

        /// stop when at last
        if (readPageState.readPageInfo.currentImageIndex == readPageState.readPageInfo.pageCount - 1) {
          Get.engine.addPostFrameCallback((_) {
            readPageLogic.closeAutoMode();
          });
          autoModeTimer?.cancel();
          return;
        }

        toNext();
      },
    );
  }
}
