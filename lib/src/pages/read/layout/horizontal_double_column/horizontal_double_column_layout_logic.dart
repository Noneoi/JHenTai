import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/service/local_config_service.dart';

import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../setting/read_setting.dart';
import '../base/base_layout_logic.dart';
import 'horizontal_double_column_layout_state.dart';

class HorizontalDoubleColumnLayoutLogic extends BaseLayoutLogic {
  HorizontalDoubleColumnLayoutState state = HorizontalDoubleColumnLayoutState();

  Completer<void> get initCompleter => state.isSpreadPageCompleter;

  // Reuse both directions of the index across reflows. The extra start marks the end of the final page.
  late final _pageStarts = Uint32List(readPageState.readPageInfo.pageCount + 1);
  late final _imagePages = Uint32List(readPageState.readPageInfo.pageCount);
  bool? _indexedFirstAlone;
  bool _canSaveFlags = true;

  int? _requestedImage;
  int? _reflowAnchor;
  ({int original, int page, Future<void> done})? _pageTurn;

  @override
  Future<void> onInit() async {
    super.onInit();

    final info = readPageState.readPageInfo;
    String? cacheString;
    try {
      cacheString = await localConfigService.read(
        configKey: ConfigEnum.isSpreadPage,
        subConfigKey: info.readProgressRecordStorageKey,
      );
    } catch (_) {
      // Keep discovering dimensions in memory without replacing a record we could not read.
      _canSaveFlags = false;
    }
    if (isClosed) {
      return;
    }

    state.isSpreadPage = _decodeFlags(cacheString, info.pageCount);
    _indexPages();

    state.pageController = PageController(
      initialPage: computePageIndexOfImage(info.initialIndex),
      onAttach: (_) {
        final original = _requestedImage ?? readPageState.readPageInfo.currentImageIndex;
        _setRequestedImage(original);
        state.pageController.jumpToPage(computePageIndexOfImage(original));
      },
      onDetach: (_) => _setRequestedImage(null),
    );

    initCompleter.complete();
  }

  // A shorter or longer copy can share this key. Missing or malformed flags are rediscovered on decode.
  List<bool> _decodeFlags(String? cacheString, int length) {
    final flags = List<bool>.filled(length, false);
    if (cacheString != null) {
      try {
        final cached = jsonDecode(cacheString);
        if (cached is List) {
          for (var i = 0; i < length && i < cached.length; i++) {
            flags[i] = cached[i] == 1;
          }
        }
      } on FormatException {
        // Ignore an incomplete JSON record.
      }
    }
    return flags;
  }

  @override
  void onClose() {
    if (initCompleter.isCompleted) {
      state.pageController.dispose();
    } else {
      initCompleter.complete();
    }
    super.onClose();
  }

  bool get _active => !isClosed && !readPageLogic.isClosed;
  bool get _attached => _active && initCompleter.isCompleted && state.pageController.hasClients;
  double? get _currentPage => _attached ? state.pageController.page : null;

  bool _canUseImage(int index) => _active && index >= 0 && index < readPageState.readPageInfo.pageCount;

  @override
  void toLeft() => _turnPage(readPageLogic.isInRight2LeftDirection);

  @override
  void toRight() => _turnPage(!readPageLogic.isInRight2LeftDirection);

  @override
  void toPrev() => _turnPage(false);

  @override
  void toNext() => _turnPage(true);

  void _turnPage(bool next) {
    final current = _currentPage?.toInt();
    if (current == null || state.pageCount == 0) {
      return;
    }
    final target = current + (next ? 1 : -1);
    if (target < 0 || target >= state.pageCount) {
      return readPageLogic.handleTurnPageBeyondBoundary(next);
    }
    toImageIndex(_pageStarts[target]);
  }

  void _setRequestedImage(int? imageIndex) {
    _requestedImage = imageIndex;
    _reflowAnchor = null;
    _pageTurn = null;
  }

  int? _pageForRequest(int imageIndex) {
    if (!_attached || _requestedImage != imageIndex) {
      return null;
    }
    // A previous reflow can resume while this request waits for initialization.
    _reflowAnchor = null;
    return computePageIndexOfImage(imageIndex);
  }

  @override
  Future<void> jump2ImageIndex(int imageIndex) async {
    if (!_canUseImage(imageIndex)) {
      return;
    }
    _setRequestedImage(imageIndex);
    await initCompleter.future;
    final page = _pageForRequest(imageIndex);
    if (page == null) {
      return;
    }
    state.pageController.jumpToPage(page);
    super.jump2ImageIndex(imageIndex);
  }

  @override
  Future<void> scroll2ImageIndex(int imageIndex, [Duration? duration]) async {
    if (!_canUseImage(imageIndex)) {
      return;
    }
    _setRequestedImage(imageIndex);
    await initCompleter.future;
    final page = _pageForRequest(imageIndex);
    if (page == null) {
      return;
    }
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
    await initCompleter.future;
    if (_active && _indexedFirstAlone != readPageState.displayFirstPageAlone) {
      _refreshPagination(_originalInCurrentSpread());
    }
  }

  @override
  void enterAutoMode() {
    readPageLogic.toggleMenu();

    autoModeTimer = Timer.periodic(
      Duration(milliseconds: (readSetting.autoModeInterval.value * 1000).toInt()),
      (_) {
        if (!readPageLogic.isInDoubleColumnReadDirection || state.pageCount == 0 || _currentPage?.toInt() == state.pageCount - 1) {
          Get.engine.addPostFrameCallback((_) {
            if (_active) {
              readPageLogic.closeAutoMode();
            }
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
    return Size((readPageState.displayRegionSize.width - readSetting.imageSpace.value) / 2, double.infinity);
  }

  @override
  Size getImageLayoutLimit(Size originalSize) {
    // Cropping the content must never move the original into a different spread.
    return Size(
      originalSize.width > originalSize.height
          ? readPageState.displayRegionSize.width
          : (readPageState.displayRegionSize.width - readSetting.imageSpace.value) / 2,
      readPageState.displayRegionSize.height,
    );
  }

  Future<void> updateSpreadPage(int imageIndex, {bool isSpread = true}) async {
    await initCompleter.future;
    if (!_canUseImage(imageIndex)) {
      return;
    }

    if (state.isSpreadPage[imageIndex] == isSpread) {
      galleryDownloadService.updateSafely(['${galleryDownloadService.downloadImageId}::${readPageState.readPageInfo.gid}::$imageIndex']);
      return;
    }

    final anchor = _originalInCurrentSpread();
    state.isSpreadPage[imageIndex] = isSpread;
    _refreshPagination(anchor, changedImage: imageIndex);

    if (_canSaveFlags) {
      try {
        await localConfigService.write(
          configKey: ConfigEnum.isSpreadPage,
          subConfigKey: readPageState.readPageInfo.readProgressRecordStorageKey,
          value: jsonEncode([for (final wide in state.isSpreadPage) wide ? 1 : 0]),
        );
      } catch (_) {
        // A failed cache write must not interrupt the image-size callback.
        _canSaveFlags = false;
      }
    }
  }

  int _originalInCurrentSpread() {
    final turn = _pageTurn;
    if (turn != null) {
      return turn.original;
    }
    final current = readPageState.readPageInfo.currentImageIndex;
    final page = _currentPage?.round();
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

  void _refreshPagination(int anchor, {int? changedImage}) {
    _indexPages(changedImage: changedImage);
    updateSafely([BaseLayoutLogic.pageId]);
    if (_reflowAnchor != null || !_attached || state.pageCount == 0) {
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
      if (original == null || !_attached) {
        return;
      }
      final page = computePageIndexOfImage(original);
      if (_pageTurn != null || state.pageController.page?.round() != page) {
        state.pageController.jumpToPage(page);
      }
    });
  }

  void _indexPages({int? changedImage}) {
    final wide = state.isSpreadPage;
    final firstAlone = readPageState.displayFirstPageAlone;
    var page = 0;
    if (changedImage != null && firstAlone == _indexedFirstAlone) {
      // A formerly wide image can now pair with the preceding page's last original.
      page = _imagePages[changedImage];
      if (page > 0) {
        page--;
      }
    }

    var image = _pageStarts[page];
    while (image < wide.length) {
      // The first-page rule restarts after every landscape original.
      final alone = firstAlone && (image == 0 || wide[image - 1]);
      final pair = !alone && !wide[image] && image + 1 < wide.length && !wide[image + 1];
      _pageStarts[page] = image;
      _imagePages[image++] = page;
      if (pair) {
        _imagePages[image++] = page;
      }
      page++;
    }
    _pageStarts[page] = image;
    state.pageCount = page;
    _indexedFirstAlone = firstAlone;
  }

  int computePageCount() {
    // This controller survives a switch to another layout, which may receive the setting change.
    if (_indexedFirstAlone != readPageState.displayFirstPageAlone) {
      _indexPages();
    }
    return state.pageCount;
  }

  List<int> computeImagesInPageIndex(int pageIndex) {
    if (pageIndex < 0 || pageIndex >= state.pageCount) {
      return [];
    }
    final first = _pageStarts[pageIndex];
    // The RTL view reverses its copy in place.
    return _pageStarts[pageIndex + 1] == first + 1 ? [first] : [first, first + 1];
  }

  // Resume positions can outlive the last image of a shorter copy.
  int computePageIndexOfImage(int imageIndex) {
    if (state.pageCount == 0) {
      return 0;
    }
    return _imagePages[imageIndex.clamp(0, _imagePages.length - 1)];
  }
}
