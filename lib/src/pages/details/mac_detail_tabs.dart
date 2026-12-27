import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../extension/widget_extension.dart';
import '../../routes/routes.dart';
import '../../service/mac_gallery_links.dart';
import '../../setting/user_setting.dart';
import '../../utils/route_util.dart';
import '../../widget/eh_mouse_button_listener.dart';
import '../../widget/eh_wheel_speed_controller.dart';
import '../../widget/mac_workspace_tab.dart';
import 'details_page.dart';
import 'details_page_logic.dart';
import 'details_page_state.dart';

/// Tabs share one real details route. A reader, comment, Read Later or linked
/// page can still be pushed above it and popped in the usual way.
class MacDetailTabs extends StatefulWidget {
  const MacDetailTabs({super.key});

  static final _hosts = Expando<_MacDetailTabsState>();

  // An ordinary tab can display another site's fallback, even though its
  // original address matches. Keep that tab and open the requested edition.
  static bool _sameEdition(DetailsPageState? state, String address) =>
      state?.galleryUrl.url == address && state?.contentUrl.url == address && state?.galleryDetails?.galleryUrl.url == address;

  static bool _matches(DetailsPage page, DetailsPageArgument next) =>
      page.state.galleryUrl.url == next.galleryUrl.url &&
      (next is! ExternalDetailsPageArgument || page.logic.argument is ExternalDetailsPageArgument ||
          (page.logic.canAccess && _sameEdition(page.state, next.galleryUrl.url)));

  /// Limit only tabs created by outside apps. Never displace an existing
  /// book to make room. The inbox retries when the reader closes a tab.
  static bool openExternal(MacGalleryRequest request) {
    final gallery = request.gallery;
    final argument = ExternalDetailsPageArgument(request);
    final route = currentRightRoute;
    if (route == null || !isRouteVisible(route)) {
      return false;
    }
    if (route.settings.name == Routes.details) {
      final host = _hosts[route];
      final args = route.settings.arguments;
      if (DetailsPageLogic.current?.busyForExternalNavigation == true) {
        return false;
      }
      if (host != null) {
        final pages = host._pages;
        if (pages.where((p) => p.logic.argument is ExternalDetailsPageArgument).length >= MacGalleryLinks.capacity &&
            !pages.any((p) => _matches(p, argument))) {
          return false;
        }
      } else if (args is LinkedDetailsPageArgument || args is ReadLaterDetailsPageArgument) {
        if (args is LinkedDetailsPageArgument && args.pendingRead != null) {
          return false;
        }
        final owner = DetailsPageLogic.forRoute(route);
        if (owner != null && owner.canAccess && _sameEdition(owner.state, gallery.url)) {
          return true;
        }
      } else if (args is! _TabGroup || args.books.isEmpty) {
        return false; // The ordinary details route has not mounted yet.
      }
    }
    open(argument, newTab: true);
    return true;
  }

  static void open(DetailsPageArgument argument, {required bool newTab}) {
    var route = currentRightRoute;
    if (route != null && argument is! ExternalDetailsPageArgument) {
      if (route is! PageRoute || !isRouteVisible(route) || route.willHandlePopInternally || route.navigator!.userGestureInProgress) {
        return;
      }
      if (route.settings.name == Routes.comment || route.settings.name == Routes.thumbnails) {
        final owner = DetailsPageLogic.current?.detailRoute;
        final host = owner == null ? null : _hosts[owner];
        final focus = FocusManager.instance.primaryFocus?.context;
        if (route.popDisposition != RoutePopDisposition.pop ||
            (focus != null && focus.mounted && ModalRoute.of(focus) == route && focus.findAncestorStateOfType<EditableTextState>() != null)) {
          return;
        }
        if (host != null && owner!.navigator == route.navigator && (newTab || host._showTabs)) {
          // Only dismiss the actual child of this book. Never unwind another
          // navigator or search through dialogs/editors for an older group.
          route.navigator!.pop();
          if (!isRouteVisible(owner)) {
            return;
          }
          route = owner;
        }
      }
    }
    if (route != null && isRouteVisible(route)) {
      final host = _hosts[route];
      if (host != null && (newTab || host._showTabs || !host._current.logic.canAccess)) {
        host._open(argument, newTab: newTab);
        return;
      }
      // Two middle clicks can arrive before the new route's first frame.
      final pending = route.settings.arguments;
      if (host == null && pending is _TabGroup && pending.books.isNotEmpty) {
        pending.open(argument, newTab: newTab);
        return;
      }
    }
    if (newTab) {
      toRoute(Routes.details, arguments: _TabGroup([_Book(argument)], 0), offAllBefore: false, preventDuplicates: false);
    } else {
      toRoute(Routes.details, arguments: argument);
    }
  }

  static Widget guardChild(Widget child) {
    final owner = DetailsPageLogic.current;
    if (owner == null) {
      return child;
    }
    return Obx(() => owner.accessRevoked.value ? _unavailable() : child);
  }

  static Widget _unavailable() => Scaffold(appBar: AppBar(), body: Center(child: Text('needLoginToOperate'.tr)));

  static RouteSettings? settingsForRelayout(Route<dynamic> route, {required bool hasChild}) {
    final host = _hosts[route];
    // An incoming link can turn an ordinary book into the first tab just
    // after the reader closes and a deferred layout change completes.
    final owner = DetailsPageLogic.forRoute(route);
    if (host == null) {
      return owner?.canAccess == false ? null : route.settings;
    }
    // A single page may have consumed a group or replaced its original
    // book in place. Only the original, unconsumed argument can be replayed.
    final current = host._current.logic;
    final original = route.settings.arguments;
    final unchanged = original is! _TabGroup && identical(original, current.argument);
    if (unchanged && !hasChild && !host._showTabs && !macGalleryLinks.hasBooks && !current.privateBook) {
      return route.settings;
    }
    final group = host._snapshot();
    return group == null ? null : RouteSettings(name: Routes.details, arguments: group);
  }

  @override
  State<MacDetailTabs> createState() => _MacDetailTabsState();
}

// Relayout moves RouteSettings between navigators. Transfer the loaded data
// and scroll buckets, never a controller bound to the old navigator.
class _TabGroup extends DetailsPageArgument {
  _TabGroup(this.books, this.selected, {this.showTabs = true}) : super(galleryUrl: books[selected].argument.galleryUrl);

  final List<_Book> books;
  int selected;
  final bool showTabs;

  void open(DetailsPageArgument argument, {required bool newTab}) {
    final index = books.indexWhere((book) =>
        book.argument.galleryUrl.url == argument.galleryUrl.url &&
        (argument is! ExternalDetailsPageArgument || book.argument is ExternalDetailsPageArgument ||
            (book.account.isCurrent && MacDetailTabs._sameEdition(book.saved, argument.galleryUrl.url))));
    if (index >= 0) {
      selected = index;
    } else if (newTab) {
      selected = books.length;
      books.add(_Book(argument));
    } else {
      books[selected] = _Book(argument);
    }
  }
}

class _Book {
  _Book(this.argument, {PageStorageBucket? storage, this.saved}) : storage = storage ?? PageStorageBucket();

  final DetailsPageArgument argument;
  final account = MacDetailAccount();
  final PageStorageBucket storage;
  final DetailsPageState? saved;
}

class _MacDetailTabsState extends State<MacDetailTabs> {
  late final ModalRoute<dynamic> _route;
  final _pages = <DetailsPage>[];
  final _storage = <DetailsPage, PageStorageBucket>{};
  late DetailsPage _current;
  late bool _showTabs;
  final _focus = FocusNode(skipTraversal: true, debugLabel: 'Gallery detail tabs');
  final _strip = ScrollController();
  final _selectedKey = GlobalKey();
  Widget? _standalone;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_standalone != null || _pages.isNotEmpty) {
      return;
    }
    _route = ModalRoute.of(context)!;
    final argument = _route.settings.arguments as DetailsPageArgument;
    // These special routes have one-shot reader or replacement semantics.
    if (argument is LinkedDetailsPageArgument || argument is ReadLaterDetailsPageArgument) {
      _standalone = DetailsPage().withEscOrFifthButton2BackRightRoute();
      return;
    }

    MacDetailTabs._hosts[_route] = this;
    _showTabs = argument is _TabGroup && (argument.showTabs || argument.books.length > 1);
    if (argument is _TabGroup) {
      _pages.addAll(argument.books.map(_create));
      _current = _pages[argument.selected];
      // RouteSettings outlives individual tabs, so release the handoff data.
      argument.books.clear();
    } else {
      _current = _create(_Book(argument));
      _pages.add(_current);
    }
    _current.logic.selectTab(true);
    _reveal();
  }

  DetailsPage _create(_Book book, {bool fresh = false}) {
    final page = DetailsPage.tab(key: UniqueKey());
    page.logic.bindRoute(_route, tab: book.argument, saved: book.saved, account: book.account, fresh: fresh);
    _storage[page] = book.storage;
    return page;
  }

  _TabGroup? _snapshot() {
    // The outgoing full-width route can clamp its scroll position to zero
    // during the exit animation. It must not overwrite the new pane's offset.
    final scroll = _current.state.scrollController;
    final storage = scroll.hasClients ? (PageStorageBucket()..writeState(scroll.position.context.storageContext, scroll.offset)) : _storage[_current];
    final valid = _pages.where((page) => page.logic.canAccess).toList();
    if (valid.isEmpty) {
      return null;
    }
    return _TabGroup([
      for (final page in valid) _Book(page.logic.argument, storage: page == _current ? storage : _storage[page], saved: page.logic.restorableState),
    ], valid.indexOf(_current).clamp(0, valid.length - 1), showTabs: _showTabs);
  }

  void _open(DetailsPageArgument argument, {required bool newTab}) {
    final existing = _pages.firstWhereOrNull((page) => MacDetailTabs._matches(page, argument));
    if (existing != null) {
      if (!existing.logic.canAccess) {
        // A fresh request after signing in again must not select the other
        // account's loaded EX form or reuse a denied, deferred tab.
        if (!argument.galleryUrl.isEH && !userSetting.hasLoggedIn()) {
          return;
        }
        final next = _create(_Book(argument), fresh: true);
        _pages[_pages.indexOf(existing)] = next;
        _remove(existing);
        _select(next);
      } else {
        _select(existing);
      }
      return;
    }

    final next = _create(_Book(argument));
    if (newTab) {
      _showTabs = true;
      _pages.add(next);
    } else {
      _pages[_pages.indexOf(_current)] = next;
      _remove(_current);
    }
    _select(next);
  }

  void _select(DetailsPage page) {
    if (!identical(page, _current)) {
      final scroll = _current.state.scrollController;
      if (scroll.hasClients) {
        _storage[_current]?.writeState(scroll.position.context.storageContext, scroll.offset);
      }
      _current.logic.selectTab(false);
      _current = page;
      _current.logic.selectTab(true);
      setState(() {});
    }
    _focus.requestFocus();
    _reveal();
  }

  void _close(DetailsPage page) {
    if (!isRouteVisible(_route) || !_pages.contains(page)) {
      return;
    }
    if (_pages.length == 1) {
      _route.navigator!.pop();
      return;
    }
    final index = _pages.indexOf(page);
    _pages.removeAt(index);
    if (page == _current) {
      _select(_pages[index.clamp(0, _pages.length - 1)]);
    } else {
      setState(() {});
      _reveal();
    }
    _remove(page);
  }

  void _remove(DetailsPage page) {
    page.logic.cancelExternalLoads();
    _storage.remove(page);
    // GetBuilder detaches its listeners at the end of the frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => page.logic.onDelete());
  }

  void _reveal() {
    if (!_showTabs) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _selectedKey.currentContext;
      if (mounted && target != null && _strip.hasClients) {
        Scrollable.ensureVisible(target, alignment: 0.5);
      }
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        !isRouteVisible(_route) ||
        FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.escape || (_showTabs && const SingleActivator(LogicalKeyboardKey.keyW, meta: true).accepts(event, keyboard))) {
      _close(_current);
      return KeyEventResult.handled;
    }
    if (_pages.length > 1) {
      final backwards = keyboard.isShiftPressed;
      if (SingleActivator(LogicalKeyboardKey.tab, control: true, shift: backwards).accepts(event, keyboard)) {
        _select(_pages[(_pages.indexOf(_current) + (backwards ? -1 : 1)) % _pages.length]);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    if (_standalone == null) {
      MacDetailTabs._hosts[_route] = null;
      // An open actions menu is a separate route and can detach after its host.
      for (final page in _pages) {
        _remove(page);
      }
    }
    _strip.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_standalone != null) {
      return _standalone!;
    }
    return PopScope(
      canPop: _pages.length == 1,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _pages.length > 1) {
          _close(_current);
        }
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: EHMouseButtonListener(
          mouseHandlers: {kBackMouseButton: () => _close(_current)},
          child: Column(
            children: [
              if (_showTabs) _buildStrip(context),
              // Keep the data of every book, but only build, focus, lay out
              // and load preview tiles for the book the reader can see.
              Expanded(
                child: PageStorage(bucket: _storage[_current]!, child: _current),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStrip(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      child: SizedBox(
        width: double.infinity,
        height: MacWorkspaceTab.stripHeight(context),
        child: LayoutBuilder(builder: (context, constraints) {
          if (_strip.hasClients && _strip.position.hasViewportDimension && _strip.position.viewportDimension != constraints.maxWidth) {
            _reveal();
          }
          final width = ((constraints.maxWidth - 8) / _pages.length).clamp(136.0, 232.0);
          return EHWheelSpeedController(
            controller: _strip,
            child: SingleChildScrollView(
              controller: _strip,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(4),
              child: Row(children: [
                for (final page in _pages)
                  SizedBox(
                    key: page == _current ? _selectedKey : ObjectKey(page),
                    width: width,
                    child: GestureDetector(onTertiaryTapUp: (_) => _close(page), child: _buildTab(context, page)),
                  ),
              ]),
            ).enableMouseDrag(withScrollBar: false),
          );
        }),
      ),
    );
  }

  Widget _buildTab(BuildContext context, DetailsPage page) {
    final selected = page == _current;
    final logic = page.logic;
    Widget tab(DetailsPageLogic logic) {
      final fallback = logic.argument is ExternalDetailsPageArgument ? '#${page.state.galleryUrl.gid}' : page.state.galleryUrl.url;
      final title = logic.mainTitleText.isEmpty ? fallback : logic.mainTitleText;
      return MacWorkspaceTab(
        title: title,
        selected: selected,
        onSelect: () => _select(page),
        onClose: () => _close(page),
        closeTooltip: "${'closeDetailTab'.tr} · ⌘W\n$title",
      );
    }

    return Obx(() {
      if (logic.accessRevoked.value || !selected || page.state.gallery != null) {
        return tab(logic);
      }
      return GetBuilder<DetailsPageLogic>(
        key: ObjectKey(logic),
        global: false,
        init: logic,
        id: DetailsPageLogic.galleryId,
        builder: tab,
      );
    });
  }
}
