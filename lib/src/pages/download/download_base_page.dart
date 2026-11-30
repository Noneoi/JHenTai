import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/pages/download/grid/local/local_gallery_grid_page.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:simple_animations/animation_controller_extension/animation_controller_extension.dart';
import 'package:simple_animations/animation_mixin/animation_mixin.dart';
import '../../config/ui_config.dart';
import 'grid/archive/archive_grid_download_page.dart';
import 'grid/gallery/gallery_grid_download_page.dart';
import 'list/archive/archive_list_download_page.dart';
import 'list/gallery/gallery_list_download_page.dart';
import 'list/local/local_gallery_list_page.dart';
import 'mixin/gallery/gallery_download_page_logic_mixin.dart';
import 'mixin/gallery/gallery_download_page_mixin.dart';
import 'mixin/gallery/gallery_download_selection.dart';

class DownloadPage extends StatefulWidget {
  const DownloadPage({super.key, this.isActive = true});

  static final _ordinaryRequested = ValueNotifier(false);

  /// Select the regular library in the active download tab, including on first mount.
  static void requestOrdinaryDownloads() => _ordinaryRequested.value = true;

  final bool isActive;

  @override
  State<DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage> {
  DownloadPageGalleryType galleryType = preferenceSetting.defaultDownloadTab.value;
  DownloadPageBodyType bodyType = GetPlatform.isMobile ? DownloadPageBodyType.list : DownloadPageBodyType.grid;
  Completer<void> bodyTypeCompleter = Completer<void>();
  GalleryDownloadPageLogicMixin? _galleryLogic;

  @override
  void initState() {
    super.initState();
    DownloadPage._ordinaryRequested.addListener(_selectRequestedGalleryType);
    _selectRequestedGalleryType();

    localConfigService.read(configKey: ConfigEnum.downloadPageBodyType).then((bodyTypeString) {
      if (bodyTypeString != null) {
        bodyType = DownloadPageBodyType.values[int.tryParse(bodyTypeString) ?? 0];
      }
    }).whenComplete(() {
      bodyTypeCompleter.complete();
    });
  }

  @override
  void didUpdateWidget(DownloadPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive != widget.isActive) {
      if (widget.isActive) {
        _galleryLogic?.enterDownloadScope();
      } else {
        _galleryLogic?.leaveDownloadScope();
      }
    }
    _selectRequestedGalleryType();
  }

  @override
  void dispose() {
    DownloadPage._ordinaryRequested.removeListener(_selectRequestedGalleryType);
    _galleryLogic?.leaveDownloadScope();
    super.dispose();
  }

  void _selectRequestedGalleryType() {
    if (widget.isActive && DownloadPage._ordinaryRequested.value) {
      DownloadPage._ordinaryRequested.value = false;
      _changeView(DownloadPageGalleryType.download, bodyType);
    }
  }

  void _changeView(DownloadPageGalleryType nextGalleryType, DownloadPageBodyType nextBodyType) {
    if (nextGalleryType == galleryType && nextBodyType == bodyType) {
      return;
    }
    _galleryLogic?.leaveDownloadScope();
    _galleryLogic = null;
    setState(() {
      galleryType = nextGalleryType;
      bodyType = nextBodyType;
    });
  }

  Widget _buildOrdinaryDownloads() {
    final Widget page = bodyType == DownloadPageBodyType.list
        ? GalleryListDownloadPage(key: const PageStorageKey('GalleryListDownloadBody'))
        : GalleryGridDownloadPage(key: const PageStorageKey('GalleryGridDownloadBody'));
    if (usesMacosDownloadSelection) {
      final logic = (page as GalleryDownloadPageMixin).galleryDownloadPageLogic;
      if (identical(_galleryLogic, logic)) {
        return page;
      }
      _galleryLogic = logic;
      if (widget.isActive) {
        logic.enterDownloadScope();
      } else {
        logic.leaveDownloadScope();
      }
    }
    return page;
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      child: NotificationListener<DownloadPageBodyTypeChangeNotification>(
        onNotification: (DownloadPageBodyTypeChangeNotification notification) {
          _changeView(notification.galleryType ?? galleryType, notification.bodyType ?? bodyType);
          localConfigService.write(configKey: ConfigEnum.downloadPageBodyType, value: bodyType.index.toString());
          return true;
        },
        child: FutureBuilder(
          future: bodyTypeCompleter.future,
          builder: (_, __) => !bodyTypeCompleter.isCompleted
              ? const Center()
              : galleryType == DownloadPageGalleryType.download
                  ? _buildOrdinaryDownloads()
                  : galleryType == DownloadPageGalleryType.archive
                      ? bodyType == DownloadPageBodyType.list
                          ? ArchiveListDownloadPage(key: const PageStorageKey('ArchiveListDownloadBody'))
                          : ArchiveGridDownloadPage(key: const PageStorageKey('ArchiveGridDownloadBody'))
                      : bodyType == DownloadPageBodyType.list
                          ? LocalGalleryListPage(key: const PageStorageKey('LocalGalleryListBody'))
                          : LocalGalleryGridPage(key: const PageStorageKey('LocalGalleryGridBody')),
        ),
      ),
    ).enableMouseDrag();
  }
}

enum DownloadPageGalleryType { download, archive, local }

enum DownloadPageBodyType { list, grid }

class DownloadPageBodyTypeChangeNotification extends Notification {
  DownloadPageGalleryType? galleryType;
  DownloadPageBodyType? bodyType;

  DownloadPageBodyTypeChangeNotification({this.galleryType, this.bodyType});
}

class DownloadPageSegmentControl extends StatelessWidget {
  final DownloadPageGalleryType galleryType;

  const DownloadPageSegmentControl({Key? key, required this.galleryType}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return CupertinoSlidingSegmentedControl<DownloadPageGalleryType>(
      groupValue: galleryType,
      padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 3),
      children: {
        DownloadPageGalleryType.download: SizedBox(
          width: UIConfig.downloadPageSegmentedControlWidth,
          child: Center(
            child: Text(
              'download'.tr,
              style: const TextStyle(fontSize: UIConfig.downloadPageSegmentedTextSize, fontWeight: FontWeight.bold),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        DownloadPageGalleryType.archive: Text(
          'archive'.tr,
          style: const TextStyle(fontSize: UIConfig.downloadPageSegmentedTextSize, fontWeight: FontWeight.bold),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        DownloadPageGalleryType.local: Text(
          'local'.tr,
          style: const TextStyle(fontSize: UIConfig.downloadPageSegmentedTextSize, fontWeight: FontWeight.bold),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      },
      onValueChanged: (value) => DownloadPageBodyTypeChangeNotification(galleryType: value!).dispatch(context),
    );
  }
}

class GroupOpenIndicator extends StatefulWidget {
  final bool isOpen;

  const GroupOpenIndicator({Key? key, required this.isOpen}) : super(key: key);

  @override
  State<GroupOpenIndicator> createState() => _GroupOpenIndicatorState();
}

class _GroupOpenIndicatorState extends State<GroupOpenIndicator> with AnimationMixin {
  bool isOpen = false;
  late Animation<double> animation = Tween<double>(begin: 0.0, end: -0.25).animate(controller);

  @override
  void initState() {
    super.initState();

    isOpen = widget.isOpen;
    if (isOpen) {
      controller.forward(from: 1);
    }
  }

  @override
  void didUpdateWidget(covariant GroupOpenIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.isOpen == widget.isOpen) {
      return;
    }

    isOpen = widget.isOpen;
    if (isOpen) {
      controller.play(duration: const Duration(milliseconds: 150));
    } else {
      controller.playReverse(duration: const Duration(milliseconds: 150));
    }
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(
      turns: animation,
      child: const Icon(Icons.keyboard_arrow_left),
    );
  }
}
