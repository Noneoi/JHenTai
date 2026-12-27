import 'package:flutter/material.dart';

import '../enum/loading_state.dart';
import 'eh_tag_dialog_actions.dart';

class EHTagDialogDesktopActions extends EHTagDialogActions {
  const EHTagDialogDesktopActions({
    super.key,
    required super.currentVote,
    required super.voteUpState,
    required super.voteDownState,
    required super.addWatchedTagState,
    required super.addHiddenTagState,
    required super.tagInfo,
    required super.onVoteUp,
    required super.onVoteDown,
    required super.onFollow,
    required super.onHide,
    required super.onGotoTagSets,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Wrap(
        alignment: WrapAlignment.spaceEvenly,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [for (final action in actions) _button(context, action)],
      ),
    );
  }

  Widget _button(BuildContext context, TagDialogAction action) {
    return Tooltip(
      message: action.tooltip,
      child: TextButton(
        onPressed: action.onTap,
        style: TextButton.styleFrom(
          foregroundColor: action.color(context),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (action.state == LoadingState.loading)
              const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
            else
              _PulseIcon(trigger: action.state == LoadingState.success, child: Icon(action.icon, size: 20)),
            const SizedBox(height: 4),
            Text(action.label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

class _PulseIcon extends StatefulWidget {
  final bool trigger;
  final Widget child;

  const _PulseIcon({required this.trigger, required this.child});

  @override
  State<_PulseIcon> createState() => _PulseIconState();
}

class _PulseIconState extends State<_PulseIcon> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 400));

  late final _scale = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.3), weight: 50),
    TweenSequenceItem(tween: Tween(begin: 1.3, end: 1.0), weight: 50),
  ]).animate(_controller.drive(CurveTween(curve: Curves.easeInOut)));

  @override
  void didUpdateWidget(_PulseIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trigger && !oldWidget.trigger) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScaleTransition(scale: _scale, child: widget.child);
}
