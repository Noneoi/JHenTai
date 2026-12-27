import 'package:flutter/material.dart';

import '../enum/loading_state.dart';
import 'eh_tag_dialog_actions.dart';

class EHTagDialogMobileActions extends EHTagDialogActions {
  const EHTagDialogMobileActions({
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
    // Show just under four dense tiles. The fade hints at the management action below.
    return ShaderMask(
      shaderCallback: const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.white, Colors.white, Colors.transparent],
        stops: [0.0, 0.8, 1.0],
      ).createShader,
      blendMode: BlendMode.dstIn,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 4 * 48.0 - 12),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 8),
          children: [for (final action in actions) _tile(context, action)],
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, TagDialogAction action) {
    final color = action.selected == null ? null : action.color(context);
    final subtitle = action.subtitle;
    return ListTile(
      dense: true,
      leading: Icon(action.icon, color: color),
      title: Text(action.label),
      subtitle: subtitle == null ? null : Text(subtitle, style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor)),
      trailing: action.state == LoadingState.loading
          ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : action.selected == true
              ? Icon(Icons.check, size: 18, color: color)
              : null,
      onTap: action.onTap,
    );
  }
}
