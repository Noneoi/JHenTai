import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../config/ui_config.dart';
import '../../routes/routes.dart';
import '../../utils/route_util.dart';
import 'home_tab_scope.dart';

/// Gives a visible Mac results pane a keyboard target when its route has focus
/// but no control is focused. Scrollable children keep Flutter's own shortcuts.
class MacosPageScroll extends StatefulWidget {
  const MacosPageScroll({super.key, required this.controller, required this.route, this.enabled, this.onPageScroll, required this.child});

  final ScrollController controller;
  final String route;
  final bool Function()? enabled;
  final ValueChanged<bool>? onPageScroll;
  final Widget child;

  @override
  State<MacosPageScroll> createState() => _MacosPageScrollState();
}

class _MacosPageScrollState extends State<MacosPageScroll> {
  final _focus = FocusNode(skipTraversal: true, debugLabel: 'Result page');
  FocusScopeNode? _scope;
  ValueListenable<String?>? _tab;
  ModalRoute<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    if (UIConfig.isMacOS) {
      FocusManager.instance.addListener(_adoptNeutralFocus);
    }
  }

  bool get _active => (_tab == null || _tab!.value == widget.route) && (_route == null || isRouteVisible(_route!)) && (widget.enabled?.call() ?? true);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!UIConfig.isMacOS) {
      return;
    }
    _route = ModalRoute.of(context);
    final scope = FocusScope.of(context);
    final tab = HomeTabScope.of(context);
    if (_scope != scope || _tab != tab) {
      _tab?.removeListener(_scheduleFocus);
      _scope = scope;
      _tab = tab?..addListener(_scheduleFocus);
    }
    _scheduleFocus();
  }

  void _scheduleFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _adoptNeutralFocus());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _adoptNeutralFocus() {
    if (!mounted) {
      return;
    }
    final primary = FocusManager.instance.primaryFocus;
    if (primary == _focus) {
      if (!_active) {
        _focus.unfocus();
      }
      return;
    }
    if (primary == null || primary.context?.mounted != true || !_active) {
      return;
    }
    if (primary == _scope) {
      _focus.requestFocus();
    } else if (primary is FocusScopeNode) {
      // At startup the empty second column can own the window focus.
      final other = ModalRoute.of(primary.context!);
      final navigator = _route?.navigator;
      if (other?.settings.name == Routes.blank && navigator != null && ModalRoute.of(other!.navigator!.context) == ModalRoute.of(navigator.context)) {
        _focus.requestFocus();
      }
    } else if (_focus.ancestors.contains(primary) && primary.context!.findAncestorWidgetOfExactType<KeyboardListener>()?.focusNode == primary) {
      // The narrow window's F11 listener is an ancestor of this pane.
      _focus.requestFocus();
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    const down = SingleActivator(LogicalKeyboardKey.pageDown);
    const up = SingleActivator(LogicalKeyboardKey.pageUp);
    final keyboard = HardwareKeyboard.instance;
    final forward = down.accepts(event, keyboard);
    if (!forward && !up.accepts(event, keyboard)) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus?.context;
    if (!_active || focus == null || focus.findAncestorStateOfType<EditableTextState>() != null) {
      return KeyEventResult.ignored;
    }
    final controller = widget.controller;
    if (controller.positions.length != 1 || !controller.position.hasContentDimensions) {
      return KeyEventResult.ignored;
    }
    final position = controller.position;
    final inner = Scrollable.maybeOf(focus);
    if (inner != null) {
      if (inner.position == position) {
        widget.onPageScroll?.call(forward);
      }
      return KeyEventResult.ignored;
    }
    widget.onPageScroll?.call(forward);
    final delta = forward ? position.viewportDimension : -position.viewportDimension;
    final offset = (position.pixels + delta).clamp(position.minScrollExtent, position.maxScrollExtent);
    if (offset != position.pixels) {
      position.jumpTo(offset);
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_adoptNeutralFocus);
    _tab?.removeListener(_scheduleFocus);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => UIConfig.isMacOS ? Focus(focusNode: _focus, onKeyEvent: _onKey, child: widget.child) : widget.child;
}
