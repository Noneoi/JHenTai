import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../config/ui_config.dart';
import '../enum/loading_state.dart';

typedef OnlineTagInfo = ({int tagSetNo, bool watched, bool hidden});

/// A null selection denotes the management command, which isn't a toggle.
class TagDialogAction {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final String hintKey;
  final String? subtitle;
  final LoadingState state;
  final bool? selected;

  const TagDialogAction(this.label, this.icon, this.onTap, {required this.hintKey, this.subtitle, this.state = LoadingState.idle, this.selected});

  String get tooltip => subtitle ?? hintKey.tr;

  Color color(BuildContext context) => selected == true ? UIConfig.tagDialogLikedButtonColor(context) : UIConfig.tagDialogButtonColor(context);
}

/// Both surfaces use the same site actions. Desktop shows hints on hover,
/// while the mobile sheet only labels an existing tag set.
abstract class EHTagDialogActions extends StatelessWidget {
  final bool? currentVote;
  final LoadingState voteUpState;
  final LoadingState voteDownState;
  final LoadingState addWatchedTagState;
  final LoadingState addHiddenTagState;
  final OnlineTagInfo? tagInfo;
  final VoidCallback onVoteUp;
  final VoidCallback onVoteDown;
  final VoidCallback onFollow;
  final VoidCallback onHide;
  final VoidCallback onGotoTagSets;

  const EHTagDialogActions({
    super.key,
    required this.currentVote,
    required this.voteUpState,
    required this.voteDownState,
    required this.addWatchedTagState,
    required this.addHiddenTagState,
    required this.tagInfo,
    required this.onVoteUp,
    required this.onVoteDown,
    required this.onFollow,
    required this.onHide,
    required this.onGotoTagSets,
  });

  List<TagDialogAction> get actions {
    final watched = tagInfo?.watched == true;
    final hidden = tagInfo?.hidden == true;
    return [
      TagDialogAction(
        'tagActionAccurate'.tr,
        currentVote == true ? Icons.thumb_up : Icons.thumb_up_outlined,
        onVoteUp,
        selected: currentVote == true,
        state: voteUpState,
        hintKey: 'tagActionVoteUpTooltip',
      ),
      TagDialogAction(
        'tagActionInaccurate'.tr,
        currentVote == false ? Icons.thumb_down : Icons.thumb_down_outlined,
        onVoteDown,
        selected: currentVote == false,
        state: voteDownState,
        hintKey: 'tagActionVoteDownTooltip',
      ),
      if (!hidden)
        TagDialogAction(
          'tagActionFollow'.tr,
          watched ? Icons.favorite : Icons.favorite_border,
          onFollow,
          selected: watched,
          state: addWatchedTagState,
          subtitle: watched ? '${'watched'.tr} · #${tagInfo!.tagSetNo}' : null,
          hintKey: 'tagActionFollowHint',
        ),
      if (!watched)
        TagDialogAction(
          'tagActionHide'.tr,
          hidden ? Icons.visibility_off : Icons.visibility_off_outlined,
          onHide,
          selected: hidden,
          state: addHiddenTagState,
          subtitle: hidden ? '${'hidden'.tr} · #${tagInfo!.tagSetNo}' : null,
          hintKey: 'tagActionHideHint',
        ),
      TagDialogAction('tagActionTagSets'.tr, Icons.settings_outlined, onGotoTagSets, hintKey: 'tagActionTagSetsHint'),
    ];
  }
}
