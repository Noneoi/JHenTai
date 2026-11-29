import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/utils/screen_size_util.dart';

import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../setting/read_setting.dart';
import '../base/base_layout_logic.dart';
import 'horizontal_double_column_layout_state.dart';

class HorizontalDoubleColumnLayoutLogic extends BaseLayoutLogic {
  HorizontalDoubleColumnLayoutState state = HorizontalDoubleColumnLayoutState();

  Completer<void> initCompleter = Completer<void>();
  int? _requestedImage;
  int? _reflowAnchor;
  ({int original, int page, Future<void> done})? _pageTurn;

  @override
  Future<void> onInit() async {
    super.onInit();

    String? cacheString = await localConfigService.read(
      configKey: ConfigEnum.isSpreadPage,
      subConfigKey: readPageState.readPageInfo.readProgressRecordStorageKey,
    );
    if (isClosed) {
      state.isSpreadPageCompleter.complete();
      initCompleter.complete();
      return;
    }
    // A downloaded or unpacked copy of this gallery can have a different number of images.
    final List<dynamic> cachedFlags = cacheString == null ? const [] : jsonDecode(cacheString);
    state.isSpreadPage = List.generate(
      readPageState.readPageInfo.pageCount,
      (index) => index < cachedFlags.length && cachedFlags[index] == 1,
    );
    state.isSpreadPageCompleter.complete();

    state.pageCount = computePageCount();

    state.pageController = PageController(
      initialPage: computePageIndexOfImage(readPageState.readPageInfo.initialIndex),
      onAttach: (_) {
        final original = _requestedImage ?? readPageState.readPageInfo.currentImageIndex;
        _setRequestedImage(original);
        state.pageController.jumpToPage(computePageIndexOfImage(original));
      },
      onDetach: (_) => _setRequestedImage(null),
    );

    initCompleter.complete();
  }

  @override
  void onClose() {
    if (initCompleter.isCompleted) {
      state.pageController.dispose();
    }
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
    int currentPage = state.pageController.page!.toInt();
    if (currentPage <= 0) {
      return readPageLogic.handleTurnPageBeyondBoundary(false);
    }

    int targetIndex = computeImagesInPageIndex(currentPage - 1).first;
    toImageIndex(targetIndex);
  }

  @override
  void toNext() {
    int currentPage = state.pageController.page!.toInt();
    if (currentPage >= state.pageCount - 1) {
      return readPageLogic.handleTurnPageBeyondBoundary(true);
    }

    int targetIndex = computeImagesInPageIndex(currentPage + 1).first;
    toImageIndex(targetIndex);
  }

  void _setRequestedImage(int? imageIndex) {
    _requestedImage = imageIndex;
    _reflowAnchor = null;
    _pageTurn = null;
  }

  @override
  Future<void> jump2ImageIndex(int imageIndex) async {
    _setRequestedImage(imageIndex);
    await state.isSpreadPageCompleter.future;
    if (isClosed || _requestedImage != imageIndex || !state.pageController.hasClients) {
      return;
    }
    state.pageController.jumpToPage(computePageIndexOfImage(imageIndex));
    super.jump2ImageIndex(imageIndex);
  }

  @override
  Future<void> scroll2ImageIndex(int imageIndex, [Duration? duration]) async {
    _setRequestedImage(imageIndex);
    await state.isSpreadPageCompleter.future;
    if (isClosed || _requestedImage != imageIndex || !state.pageController.hasClients) {
      return;
    }
    final page = computePageIndexOfImage(imageIndex);
    final done = state.pageController.animateToPage(
      page,
      duration: duration ?? const Duration(milliseconds: 200),
      curve: Curves.ease,
    );
    _pageTurn = (original: imageIndex, page: page, done: done);
    super.scroll2ImageIndex(imageIndex, duration);
    try {
      await done;
    } finally {
      if (identical(_pageTurn?.done, done)) {
        _pageTurn = null;
      }
    }
  }

  @override
  Future<void> toggleDisplayFirstPageAlone() async {
    await state.isSpreadPageCompleter.future;

    if (!isClosed) {
      _refreshPagination(_pageTurn?.original ?? readPageState.readPageInfo.currentImageIndex);
    }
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
        /// changed read direction
        if (!readPageLogic.isInDoubleColumnReadDirection) {
          Get.engine.addPostFrameCallback((_) {
            readPageLogic.closeAutoMode();
          });
          autoModeTimer?.cancel();
          return;
        }

        /// stop when at last
        if (state.pageController.page!.toInt() == state.pageCount - 1) {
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

  @override
  Size getPlaceHolderSize(int imageIndex) {
    if (readPageState.imageContainerSizes[imageIndex] != null) {
      return readPageState.imageContainerSizes[imageIndex]!;
    }
    return Size((fullScreenWidth - readSetting.imageSpace.value) / 2, double.infinity);
  }

  @override
  FittedSizes getImageFittedSize(Size imageSize) {
    final isSpreadPage = imageSize.width > imageSize.height;
    return applyBoxFit(
      BoxFit.contain,
      Size(imageSize.width, imageSize.height),
      Size(
        isSpreadPage ? readPageState.displayRegionSize.width : (readPageState.displayRegionSize.width - readSetting.imageSpace.value) / 2,
        readPageState.displayRegionSize.height,
      ),
    );
  }

  Future<void> updateSpreadPage(int imageIndex) async {
    await state.isSpreadPageCompleter.future;
    if (isClosed || readPageLogic.isClosed) {
      return;
    }

    /// has recognized from cache
    if (state.isSpreadPage[imageIndex]) {
      galleryDownloadService.updateSafely(['${galleryDownloadService.downloadImageId}::${readPageState.readPageInfo.gid}::$imageIndex']);
      return;
    }

    final anchor = _originalInCurrentSpread();
    state.isSpreadPage[imageIndex] = true;
    _refreshPagination(anchor);

    await localConfigService.write(
      configKey: ConfigEnum.isSpreadPage,
      subConfigKey: readPageState.readPageInfo.readProgressRecordStorageKey,
      value: jsonEncode(state.isSpreadPage.map((e) => e ? 1 : 0).toList()),
    );
  }

  int _originalInCurrentSpread() {
    final turn = _pageTurn;
    if (turn != null) {
      return turn.original;
    }
    final current = readPageState.readPageInfo.currentImageIndex;
    final page = state.pageController.hasClients ? state.pageController.page?.round() : null;
    if (page == null) {
      return current;
    }
    final originals = computeImagesInPageIndex(page);
    // A loading target can share a spread with a different decoded progress
    // anchor. Keep the original the reader opened or selected if they split.
    final requested = _requestedImage;
    if (requested != null && originals.contains(requested)) {
      return requested;
    }
    return originals.isEmpty || originals.contains(current) ? current : originals.first;
  }

  void _refreshPagination(int anchor) {
    state.pageCount = computePageCount();
    updateSafely([BaseLayoutLogic.pageId]);
    if (_reflowAnchor != null || !state.pageController.hasClients) {
      return;
    }
    // The controller can still be crossing an earlier spread when the image
    // decodes. Compare the destination of the active turn.
    final destination = _pageTurn?.page ?? state.pageController.page?.round();
    if (destination == computePageIndexOfImage(anchor)) {
      return;
    }
    _reflowAnchor = anchor;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final original = _reflowAnchor;
      _reflowAnchor = null;
      if (original == null || isClosed || !state.pageController.hasClients) {
        return;
      }
      final page = computePageIndexOfImage(original);
      if (_pageTurn != null || state.pageController.page?.round() != page) {
        state.pageController.jumpToPage(page);
      }
    });
  }

  int computePageCount() {
    return computePageIndexOfImage(state.isSpreadPage.length - 1) + 1;
  }

  /// provide a page index, compute which images we should display in this page
  List<int> computeImagesInPageIndex(int pageIndex) {
    if (pageIndex < 0 || pageIndex >= state.pageCount) {
      return [];
    }

    int currentImageIndex = 0;
    int currentPageIndex = 0;
    bool hasLeftColumn = false;

    /// Extends displayFirstPageAlone to apply after each spread, not just the cover.
    bool nextIsAlone = readPageState.displayFirstPageAlone;

    while (currentPageIndex < pageIndex) {
      bool isSpreadPage = state.isSpreadPage[currentImageIndex];

      if (isSpreadPage && !hasLeftColumn) {
        currentImageIndex++;
        currentPageIndex++;
        nextIsAlone = readPageState.displayFirstPageAlone;
        continue;
      }

      if (isSpreadPage && hasLeftColumn) {
        currentImageIndex++;
        currentPageIndex += 2;
        hasLeftColumn = false;
        nextIsAlone = readPageState.displayFirstPageAlone;
        continue;
      }

      if (nextIsAlone && !hasLeftColumn) {
        currentImageIndex++;
        currentPageIndex++;
        nextIsAlone = false;
        continue;
      }

      if (hasLeftColumn) {
        currentImageIndex++;
        currentPageIndex++;
        hasLeftColumn = false;
        continue;
      }

      currentImageIndex++;
      hasLeftColumn = true;
    }

    if (currentPageIndex > pageIndex) {
      return [currentImageIndex - 1];
    }

    if (state.isSpreadPage[currentImageIndex]) {
      return [currentImageIndex];
    }

    if (currentImageIndex == state.isSpreadPage.length - 1) {
      return [currentImageIndex];
    }

    if (state.isSpreadPage[currentImageIndex + 1]) {
      return [currentImageIndex];
    }

    if (nextIsAlone && !hasLeftColumn) {
      return [currentImageIndex];
    }

    return [currentImageIndex, currentImageIndex + 1];
  }

  /// provide a image index, compute we should display this image in which page
  int computePageIndexOfImage(int imageIndex) {
    int currentImageIndex = 0;
    int pageIndex = 0;
    bool hasLeftColumn = false;
    bool nextIsAlone = readPageState.displayFirstPageAlone;

    while (currentImageIndex < imageIndex) {
      bool isSpreadPage = state.isSpreadPage[currentImageIndex];

      if (isSpreadPage && !hasLeftColumn) {
        currentImageIndex++;
        pageIndex++;
        nextIsAlone = readPageState.displayFirstPageAlone;
        continue;
      }

      if (isSpreadPage && hasLeftColumn) {
        currentImageIndex++;
        pageIndex += 2;
        hasLeftColumn = false;
        nextIsAlone = readPageState.displayFirstPageAlone;
        continue;
      }

      if (nextIsAlone && !hasLeftColumn) {
        currentImageIndex++;
        pageIndex++;
        nextIsAlone = false;
        continue;
      }

      if (hasLeftColumn) {
        currentImageIndex++;
        pageIndex++;
        hasLeftColumn = false;
        continue;
      }

      currentImageIndex++;
      hasLeftColumn = true;
    }

    if (state.isSpreadPage[imageIndex] && hasLeftColumn) {
      return pageIndex + 1;
    }

    return pageIndex;
  }
}
