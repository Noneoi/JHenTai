import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../model/gallery_image_page_url.dart';
import '../routes/eh_page.dart';
import '../routes/routes.dart';
import '../service/gallery_download/mac_download_notification_service.dart';
import '../service/mac_gallery_links.dart';
import '../service/windows_service.dart';
import '../setting/style_setting.dart';
import '../utils/route_util.dart';
import 'details/mac_detail_tabs.dart';
import 'gallery_image/gallery_image_page_logic.dart';
import 'home_page.dart';

/// Only claim requests from a mounted, unobstructed home. In particular, never
/// pop a reader, dialog or editor to reach the destination.
class MacGalleryNavigation {
  MacGalleryNavigation(this.context, this.loginRequired) {
    macGalleryLinks.addListener(wake);
    FocusManager.instance.addListener(_ensureFrame);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
    wake();
  }

  final BuildContext context;
  final VoidCallback loginRequired;
  final _pointers = <int>{};
  GalleryImagePageUrl? _image;
  MacDetailAccount? _imageAccount;
  bool _scheduled = false;
  bool _measuring = false;
  bool _disposed = false;
  int _revision = 0;
  Size? _viewport;

  void dispose() {
    _disposed = true;
    macGalleryLinks.removeListener(wake);
    FocusManager.instance.removeListener(_ensureFrame);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
  }

  void launchImage(GalleryImagePageUrl image) {
    _image = image;
    _imageAccount = MacDetailAccount();
    wake();
  }

  bool get _pending => !_disposed && (_image != null || macGalleryLinks.hasPending);

  void _pointer(PointerEvent event) {
    if (event is PointerDownEvent || event is PointerPanZoomStartEvent) {
      _pointers.add(event.pointer);
    } else if (event is PointerUpEvent || event is PointerCancelEvent || event is PointerPanZoomEndEvent) {
      _pointers.remove(event.pointer);
      wake();
    }
  }

  void _ensureFrame() {
    if (_pending) {
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  void wake() async {
    if (!_pending) {
      return;
    }
    final revision = ++_revision;
    _measuring = true;
    final size = await windowService.restoredContentSize();
    // Let any queued layout restoration or user-initiated push run first.
    await WidgetsBinding.instance.endOfFrame;
    if (!_pending || revision != _revision) {
      return;
    }
    _measuring = false;
    _viewport = size;
    if (!_scheduled) {
      _scheduled = true;
      WidgetsBinding.instance.addPostFrameCallback(_attempt);
    }
    _ensureFrame();
  }

  void _attempt(Duration _) {
    _scheduled = false;
    if (!_pending || _measuring || !context.mounted) {
      return;
    }
    if (_ready()) {
      final image = _image;
      if (image != null) {
        _image = null;
        if (image.isEH || _imageAccount!.matchesLogin) {
          openGalleryImageLink(image);
        } else {
          loginRequired();
        }
      } else {
        macGalleryLinks.deliver(open: MacDetailTabs.openExternal, loginRequired: loginRequired);
      }
    }
    if (_pending) {
      // Observe the next *natural* frame (pop, unlock, resize, tab close,
      // etc.). Never keep an idle renderer or a hidden window ticking.
      _scheduled = true;
      WidgetsBinding.instance.addPostFrameCallback(_attempt);
    }
  }

  // An accepted link may still be waiting for local images or a socket
  // when the window becomes inactive or another lock screen is pushed.
  static bool get canLoad =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      Get.currentRoute != Routes.lock &&
      !FullScreenPageObserver.hasFullScreenPage &&
      FullScreenPageObserver.readerClosed == null;

  bool _ready() {
    if (!canLoad || _pointers.isNotEmpty || macDownloadNotificationService.hasBufferedOpenRequest) {
      return false;
    }
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus != null && focus.mounted && focus.findAncestorStateOfType<EditableTextState>() != null) {
      return false;
    }
    final viewport = _viewport;
    if (viewport != null && styleSetting.layoutForViewport(viewport) != styleSetting.actualLayout) {
      return false;
    }
    final home = ModalRoute.of(context);
    final root = Get.routing.route;
    if (home == null || !home.isActive || !_settled(root)) {
      return false;
    }

    if (styleSetting.isInMobileLayout) {
      final name = root!.settings.name;
      return identical(root, home) ||
          name == Routes.details ||
          name == Routes.readLater ||
          name == Routes.localTagSubscriptions ||
          Routes.pages.any((page) => page.name == name && page.side == Side.left);
    }
    final leftPage = leftRouting.route;
    final rightPage = rightRouting.route;
    return identical(root, home) &&
        _settled(leftPage) &&
        _settled(rightPage) &&
        leftPage!.navigator == Get.keys[styleSetting.isInTabletLayout ? leftV2 : left]?.currentState &&
        rightPage!.navigator == Get.keys[styleSetting.isInTabletLayout ? rightV2 : right]?.currentState &&
        (rightPage.settings.name == Routes.blank || rightPage.settings.name == Routes.details);
  }

  bool _settled(Route<dynamic>? route) =>
      route is PageRoute &&
      route.isCurrent &&
      !route.willHandlePopInternally &&
      !route.navigator!.userGestureInProgress &&
      route.animation?.isAnimating != true &&
      route.secondaryAnimation?.isAnimating != true;
}
