import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../../../config/ui_config.dart';
import '../../../../model/gallery_image.dart';
import '../../../../network/online_reader_image.dart';
import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../service/macos_reader_page_files.dart';
import '../../../../service/macos_reader_super_resolution.dart';
import '../../../../service/super_resolution_service.dart';
import '../../../../service/log.dart';
import '../../../../widget/eh_image.dart';
import '../../../../widget/icon_text_button.dart';
import '../../../../widget/loading_state_indicator.dart';
import '../../read_page_logic.dart';
import '../../read_page_state.dart';
import '../../reader_canvas.dart';
import 'base_layout_logic.dart';
import 'download_page_placeholder.dart';
import 'online_reader_body.dart';
import 'reader_page_frame.dart';
import 'reader_original_pages.dart';
import 'reader_page_margins.dart';
import 'reader_upscale_image.dart';
import 'reader_viewport.dart';
import 'reader_zoom_controls.dart';

class ScrollOffsetToScrollController extends ScrollController {
  ScrollOffsetToScrollController({required this.scrollOffsetController});

  final ScrollOffsetController scrollOffsetController;

  @override
  ScrollPosition get position => scrollOffsetController.position;

  @override
  Future<void> animateTo(double offset, {required Duration duration, required Curve curve}) async {
    await position.animateTo(offset, duration: duration, curve: curve);
  }

  @override
  void jumpTo(double value) {
    scrollOffsetController.jumpTo(value: value);
  }
}

abstract class BaseLayout extends StatelessWidget {
  BaseLayout({Key? key}) : super(key: key);

  final ReadPageLogic readPageLogic = Get.find<ReadPageLogic>();
  final ReadPageState readPageState = Get.find<ReadPageLogic>().state;

  BaseLayoutLogic get logic;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(future: logic.readPageLogic.delayInitCompleter.future, builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.done) {
        return GetBuilder<BaseLayoutLogic>(
          id: BaseLayoutLogic.pageId,
          global: false,
          init: logic,
          builder: (_) => ScrollConfiguration(
            behavior: readSetting.showScrollBar.isTrue ? UIConfig.scrollBehaviourWithScrollBarWithMouse : UIConfig.scrollBehaviourWithoutScrollBarWithMouse,
            child: KeyedSubtree(key: readPageLogic.readerViewport.key, child: buildBody(context)),
          ),
        );
      }

      return const SizedBox.expand();
    });
  }

  Widget buildBody(BuildContext context);

  PhotoViewGalleryPageOptions zoomPage({PhotoViewController? controller, required Widget? child}) {
    return PhotoViewGalleryPageOptions.customChild(
      controller: controller,
      initialScale: 1.0,
      minScale: 1.0,
      maxScale: 2.5,
      child: ReaderZoomControls(
        doubleTapFactor: readSetting.enableDoubleTapToScaleUp.value ? readSetting.doubleTapZoomFactor.value : null,
        tapDrag: readSetting.enableTapDragToScaleUp.value,
        handlesWheelZoom: readPageLogic.handlesWheelZoom,
        child: child ?? const SizedBox.shrink(),
      ),
    );
  }

  Widget buildItem(BuildContext context, int index, {int? spreadIndex}) {
    return ReaderPageRegion(
      key: ValueKey(index),
      viewport: readPageLogic.readerViewport,
      index: index,
      spreadIndex: spreadIndex,
      rightToLeft: getAxisDirectionFromAxisReverseAndDirectionality(context, Axis.horizontal, readPageLogic.isInRight2LeftDirection) == AxisDirection.left,
      child: readPageState.readPageInfo.mode == ReadMode.online ? buildItemInOnlineMode(context, index) : buildItemInLocalMode(context, index),
    );
  }

  Widget Function(Widget, bool, ReaderDecodedFile?)? _decodedImageBuilder(int index, {GalleryImage? source, OnlineReaderImageLoad? load}) {
    // The first decoded frame still uses the placeholder's dimensions. Measure
    // it only after the new fitted dimensions have reached the image widget.
    if (readPageState.imageContainerSizes[index] == null) {
      return null;
    }
    return (child, singleFrame, file) {
      if (!MacosReaderSuperResolution.isSupported || child is! ExtendedRawImage || child.image == null) {
        return wrapDecodedPage(index, DecodedReaderImage(child: child), original: child is ExtendedRawImage ? child : null);
      }
      Widget display(RawImage? enhanced) => ReaderPageFrame.display(child, singleFrame: singleFrame, enhanced: enhanced);
      final frame = source == null || file == null || !singleFrame
          ? display(null)
          : ReaderUpscaleImage(index: index, source: source, decoded: file, load: load, original: child, display: display);
      return wrapDecodedPage(index, frame, original: child);
    };
  }

  Widget wrapDecodedPage(int index, Widget frame, {ExtendedRawImage? original}) => frame;

  Widget _imageMenu(BuildContext context, int index, Widget child) {
    final mode = readPageState.readPageInfo.mode;
    void open(Offset? point) {
      if (mode == ReadMode.online) {
        logic.showOnlineImageContextMenu(index, context, position: point);
      } else {
        logic.showLocalImageContextMenu(index, context, position: point);
      }
    }

    // A semantics long press has no user-supplied pointer position. Keep the
    // tablet action sheet for sources that offer it.
    final sheetForSemantics = logic.usesMacTabletMenu && mode != ReadMode.local;
    final image = GestureDetector(
      excludeFromSemantics: sheetForSemantics,
      onLongPressStart: (details) => open(details.globalPosition),
      onSecondaryTapDown: (details) => open(details.globalPosition),
      child: child,
    );
    return sheetForSemantics ? Semantics(onLongPress: () => open(null), child: image) : image;
  }

  /// online mode: parsing and loading automatically while scrolling
  Widget buildItemInOnlineMode(BuildContext context, int index) {
    return GetBuilder<ReadPageLogic>(
      id: '${readPageLogic.onlineImageId}::$index',
      builder: (_) {
        /// step 1: parse image href if needed. check if thumbnail's info exists, if not, [parse] one page of thumbnails to get image hrefs.
        if (readPageState.thumbnails[index] == null) {
          if (readPageState.parseImageHrefsStates[index] == LoadingState.idle && readPageLogic.allowOnlinePreload(index)) {
            readPageLogic.beginToParseImageHref(index);
          }
          return _buildParsingHrefsIndicator(context, index);
        }

        /// step 2: parse image url.
        if (readPageState.images[index] == null) {
          if (readPageState.parseImageUrlStates[index] == LoadingState.idle && readPageLogic.allowOnlinePreload(index)) {
            readPageLogic.beginToParseImageUrl(index, false);
          }
          return _buildParsingUrlIndicator(context, index);
        }

        /// step 3: use url to load image
        return _buildOnlineImage(context, index);
      },
    );
  }

  Widget _parseIndicator(BuildContext context, int index, LoadingState state) {
    // A mounted placeholder can outlive its request or never start one.
    // Keep the cell and label, but only animate a painted original.
    if (UIConfig.isMacOS && state != LoadingState.error && !readPageLogic.isOnlinePageVisible(index)) {
      return SizedBox.square(dimension: state == LoadingState.idle ? 36 : 32);
    }
    final background = ReaderCanvas.backgroundOf(context);
    return LoadingStateIndicator(
      loadingState: state,
      idleWidgetBuilder: () => CircularProgressIndicator(color: background.indicator),
      loadingWidgetBuilder: () => UIConfig.loadingAnimation(context, color: background.indicator),
      errorWidgetBuilder: () => Icon(Icons.warning, color: background.warning),
    );
  }

  /// wait for [readPageLogic] to parse image href in online mode
  Widget _buildParsingHrefsIndicator(BuildContext context, int index) {
    Size placeHolderSize = logic.getPlaceHolderSize(index);

    return GestureDetector(
      onTap: () => readPageLogic.beginToParseImageHref(index),
      child: SizedBox(
        height: placeHolderSize.height,
        width: placeHolderSize.width,
        child: GetBuilder<ReadPageLogic>(
          id: '${readPageLogic.parseImageHrefsStateId}::$index',
          builder: (_) => Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _parseIndicator(context, index, readPageState.parseImageHrefsStates[index]),
              Text(
                readPageState.parseImageHrefsStates[index] == LoadingState.error ? readPageState.parseImageHrefErrorMsg! : 'parsingPage'.tr,
              ).marginOnly(top: 8),
              Text((index + 1).toString()).marginOnly(top: 4),
            ],
          ),
        ),
      ),
    );
  }

  /// wait for [readPageLogic] to parse image url in online mode
  Widget _buildParsingUrlIndicator(BuildContext context, int index) {
    Size placeHolderSize = logic.getPlaceHolderSize(index);

    return GestureDetector(
      onTap: () => readPageLogic.beginToParseImageUrl(index, true),
      child: SizedBox(
        height: placeHolderSize.height,
        width: placeHolderSize.width,
        child: GetBuilder<ReadPageLogic>(
          id: '${readPageLogic.parseImageUrlStateId}::$index',
          builder: (_) => Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _parseIndicator(context, index, readPageState.parseImageUrlStates[index]),
              Text(
                readPageState.parseImageUrlStates[index] == LoadingState.error ? readPageState.parseImageUrlErrorMsg[index]! : 'parsingURL'.tr,
              ).marginOnly(top: 8),
              Text((index + 1).toString()).marginOnly(top: 4),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOnlineImage(BuildContext context, int index) {
    final image = readPageState.images[index]!;
    return _imageMenu(
      context,
      index,
      OnlineReaderBody(
        key: ValueKey((index, image)),
        image: image,
        reader: readPageLogic,
        index: index,
        builder: (load) => _buildPageImage(context, index, image, load: load),
      ),
    );
  }

  /// loading for online mode
  Widget _loadingProgressWidgetBuilder(BuildContext context, int index, double progress) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        CircularProgressIndicator(value: progress, color: ReaderCanvas.backgroundOf(context).indicator),
        Text('loading'.tr).marginOnly(top: 8),
        Text((index + 1).toString()).marginOnly(top: 4),
      ],
    );
  }

  /// failed for online mode
  Widget _failedWidgetBuilder(BuildContext context, int index, ExtendedImageState state) {
    log.warning('online image widget build failed', state.lastException);

    final foreground = ReaderCanvas.backgroundOf(context).foreground;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconTextButton(
          icon: Icon(Icons.error, color: foreground),
          text: Text(readPageLogic.limitsForPage(index).until == null ? 'networkError'.tr : readPageLogic.limitsForPage(index).message, style: TextStyle(color: foreground)),
          onPressed: () => logic.readPageLogic.reloadImage(index),
        ),
        Text((index + 1).toString()),
      ],
    );
  }

  Widget? _onImageDecoded(int index, ExtendedImageState imageState, {OnlineReaderImageLoad? load}) {
    final sizes = readPageState.imageContainerSizes;
    final frame = imageState.extendedImageInfo;
    if (frame == null || sizes[index] != null) {
      return null;
    }

    final streamKey = imageState.imageStreamKey;
    final source = readPageState.readPageInfo.mode == ReadMode.online ? readPageState.images[index] : null;
    final imageSize = Size(frame.image.width.toDouble(), frame.image.height.toDouble());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (logic.isClosed || readPageLogic.isClosed || load?.isCancelled == true || !identical(sizes, readPageState.imageContainerSizes) || sizes[index] != null) {
        return;
      }
      if (imageState case State(mounted: false)) {
        return;
      }
      if (source != null && !identical(source, readPageState.images[index])) {
        return;
      }
      if (imageState.extendedImageLoadState != LoadState.completed || streamKey != imageState.imageStreamKey) {
        return;
      }
      sizes[index] = logic.getImageFittedSize(imageSize).destination;
      onImageSized(index, imageSize);
    });
    return null;
  }

  void onImageSized(int index, Size imageSize) {
    if (readPageState.readPageInfo.mode == ReadMode.online) {
      readPageLogic.updateSafely(['${readPageLogic.onlineImageId}::$index']);
    } else {
      galleryDownloadService.updateSafely(['${galleryDownloadService.downloadImageId}::${readPageState.readPageInfo.gid}::$index']);
    }
  }

  /// local mode: wait for download service to parse and download
  Widget buildItemInLocalMode(BuildContext context, int index) {
    final page = readPageState.readPageInfo;
    if (index < 0 || index >= page.pageCount || index >= readPageState.imageContainerSizes.length) {
      return const SizedBox.shrink();
    }

    Widget buildImage([SuperResolutionService? service]) {
      final downloaded = page.mode == ReadMode.downloaded;
      final images = downloaded ? readPageState.currentDownload?.images : readPageState.images;
      final source = images?.elementAtOrNull(index);
      final path = source?.path;
      if (source == null || path == null || path.trim().isEmpty || (downloaded && source.downloadStatus != DownloadStatus.downloaded)) {
        return SizedBox.fromSize(
          size: logic.getPlaceHolderSize(index),
          child: DownloadPagePlaceholder(reader: readPageState, index: index),
        );
      }

      final enhanced = service != null && readPageLogic.superResolutionStatuses(service)?.elementAtOrNull(index) == SuperResolutionStatus.success
          ? source.copyWith(path: service.computeImageOutputRelativePath(path))
          : null;
      return _imageMenu(context, index, _buildPageImage(context, index, source, enhanced: enhanced));
    }

    final gid = page.gid;
    return GetBuilder<GalleryDownloadService>(
      id: '${galleryDownloadService.downloadImageId}::$gid::$index',
      builder: (_) => readPageState.useSuperResolution && gid != null && gid > 0
          ? GetBuilder<SuperResolutionService>(id: '${SuperResolutionService.superResolutionImageId}::$gid::$index', builder: buildImage)
          : buildImage(),
    );
  }

  Widget _buildPageImage(BuildContext context, int index, GalleryImage source, {OnlineReaderImageLoad? load, GalleryImage? enhanced}) {
    final fitted = readPageState.imageContainerSizes[index];
    Widget build(ReaderMarginCrop? crop, void Function(Object?, Size)? decoded, {bool fallback = false}) {
      final Size container;
      if (crop == null || fitted == null) {
        container = fitted ?? logic.getPlaceHolderSize(index);
      } else {
        final content = Size(crop.bounds.width * crop.original.width, crop.bounds.height * crop.original.height);
        container = logic.getImageFittedSize(content, originalSize: crop.original).destination;
      }
      return EHImage(
        onlineReaderLoad: load,
        galleryImage: fallback ? source : enhanced ?? source,
        readerCrop: crop == null ? null : (bounds: crop.bounds, streamKey: crop.streamKey),
        containerWidth: container.width,
        containerHeight: container.height,
        clearMemoryCacheWhenDispose: load == null,
        loadingProgressWidgetBuilder: load == null ? null : (progress) => _loadingProgressWidgetBuilder(context, index, progress),
        pausedWidgetBuilder: load == null ? () => _localFileStatus(context, index, paused: true) : null,
        downloadingWidgetBuilder: load == null ? () => _localFileStatus(context, index, paused: false) : null,
        loadingWidgetBuilder: load == null ? () => _loadingWidgetBuilder(context, index) : null,
        failedWidgetBuilder: (state) {
          if (enhanced != null && !fallback) {
            return build(crop, decoded, fallback: true);
          }
          return load == null ? _failedWidgetBuilderForLocalMode(context, index, state) : _failedWidgetBuilder(context, index, state);
        },
        completedWidgetBuilder: (state) {
          final pixels = state.extendedImageInfo?.image;
          if (decoded != null && pixels != null) {
            decoded(state.imageStreamKey, Size(pixels.width.toDouble(), pixels.height.toDouble()));
          }
          return _onImageDecoded(index, state, load: load);
        },
        decodedImageBuilder: _decodedImageBuilder(index, source: load != null || !readPageState.useSuperResolution ? source : null, load: load),
        animateOnlyWhenVisible: true,
        maxBytes: readSetting.enableMaxImageKilobyte.isTrue ? readSetting.maxImageKilobyte.toInt() * 1024 : null,
      );
    }

    if (!ReaderOriginalPages.isSupported) {
      return build(null, null);
    }
    return Obx(() => ReaderPageMargins(
          reader: readPageLogic, index: index, source: source, sourcePath: source.path, load: load,
          enabled: readSetting.trimReaderMargins.value && !readPageLogic.keepPageMargins.contains(index),
          builder: build,
        ));
  }

  Widget _localFileStatus(BuildContext context, int index, {required bool paused}) {
    final background = ReaderCanvas.backgroundOf(context);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (paused) Icon(Icons.pause_circle_outline, color: background.foreground) else CircularProgressIndicator(color: background.indicator),
        Text((paused ? 'paused' : 'downloading').tr).marginOnly(top: 8),
        Text((index + 1).toString()),
      ],
    );
  }

  /// loading for local mode
  Widget _loadingWidgetBuilder(BuildContext context, int index) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        UIConfig.loadingAnimation(context, color: ReaderCanvas.backgroundOf(context).indicator),
        Text((index + 1).toString()),
      ],
    );
  }

  /// failed for local mode
  Widget _failedWidgetBuilderForLocalMode(BuildContext context, int index, ExtendedImageState state) {
    log.warning('local image widget build failed', state.lastException);

    final background = ReaderCanvas.backgroundOf(context);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconTextButton(
          icon: Icon(Icons.sentiment_very_dissatisfied, color: background.indicator),
          text: Text('error'.tr, style: TextStyle(color: background.foreground)),
          onPressed: state.reLoadImage,
        ),
        Text((index + 1).toString()),
      ],
    );
  }
}
