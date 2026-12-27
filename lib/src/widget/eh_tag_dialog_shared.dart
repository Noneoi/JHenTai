import 'package:clipboard/clipboard.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html/flutter_widget_from_html.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_tag_edit_dialog.dart';
import 'package:jhentai/src/widget/eh_tag_set_dialog.dart';
import 'package:jhentai/src/widget/eh_warning_image.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../database/database.dart';
import '../enum/loading_state.dart';
import '../model/gallery_tag.dart';
import '../model/tag_set.dart';
import '../network/eh_request.dart';
import '../setting/user_setting.dart';
import '../service/log.dart';
import '../utils/color_util.dart';
import '../utils/snack_util.dart';
import 'eh_tag_dialog_actions.dart';

typedef OnTagVoted = void Function(bool isVotingUp, bool isCancel);

String _tagError(Object error) => switch (error) {
      DioException() => error.errorMsg ?? '',
      EHSiteException() => error.message,
      EHParseException() => error.message.tr,
      _ => error.toString(),
    };

/// Voting and tag-set writes are independent. Each owns its loading state
/// until its request (including any cache refresh) finishes.
mixin EHTagVoteLogicMixin<T extends StatefulWidget> on State<T> {
  TagData get tagData;
  int get gid;
  String get token;
  String get apikey;
  OnTagVoted? get onTagVoted;
  EHTagVoteStatus? get voteStatus;

  late LoadingState voteUpState;
  late LoadingState voteDownState;
  late LoadingState addWatchedTagState;
  late LoadingState addHiddenTagState;
  bool? currentVote;

  late (int, String, String, String) _target;
  int _revision = 0;

  (int, String, String, String) get _currentTarget => (gid, token, tagData.namespace, tagData.key);
  (EHRequest, MyTagsSetting, int?, int) get _session => (ehRequest, myTagsSetting, userSetting.ipbMemberId.value, ehRequest.favoriteSessionRevision.value);
  bool get _current => mounted && ModalRoute.of(context)?.isCurrent == true;

  void initTagVoteState() {
    _target = _currentTarget;
    _revision++;
    voteUpState = voteDownState = addWatchedTagState = addHiddenTagState = LoadingState.idle;
    currentVote = switch (voteStatus) {
      EHTagVoteStatus.up => true,
      EHTagVoteStatus.down => false,
      _ => null,
    };
  }

  @override
  void didUpdateWidget(T oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_target != _currentTarget) {
      initTagVoteState();
    }
  }

  bool _canAct() {
    if (!_current) {
      return false;
    }
    if (!userSetting.hasLoggedIn()) {
      toast('needLoginToOperate'.tr);
      return false;
    }
    return true;
  }

  bool get _writingTag => addWatchedTagState == LoadingState.loading || addHiddenTagState == LoadingState.loading;

  WatchedTag? _tagIn(int number) => myTagsSetting.onlineTags[number]?.tags.firstWhereOrNull(
        (tag) => tag.tagData.namespace == tagData.namespace && tag.tagData.key == tagData.key,
      );

  OnlineTagInfo? findOnlineTag() {
    if (!mounted) {
      return null;
    }
    for (final number in myTagsSetting.onlineTags.keys) {
      final tag = _tagIn(number);
      if (tag != null) {
        return (tagSetNo: number, watched: tag.watched, hidden: tag.hidden);
      }
    }
    return null;
  }

  Future<void> vote({required bool isVotingUp}) async {
    if (!_canAct() || voteUpState == LoadingState.loading || voteDownState == LoadingState.loading) {
      return;
    }
    final revision = _revision;
    final session = _session;
    final previous = currentVote;
    final next = previous == null ? isVotingUp : null;
    // EH cancels a prior vote by receiving the opposite vote, regardless of which button was pressed.
    final direction = previous == null ? isVotingUp : !previous;
    void showVote(bool? value, LoadingState state) {
      setState(() {
        currentVote = value;
        voteUpState = isVotingUp ? state : LoadingState.idle;
        voteDownState = isVotingUp ? LoadingState.idle : state;
      });
    }

    log.info('Vote for tag:${tagData.key}, requestIsVotingUp: $direction, clickedIsVotingUp: $isVotingUp');
    showVote(next, LoadingState.loading);
    String? error;
    try {
      final message = await ehRequest.voteTag(
        gid,
        token,
        userSetting.ipbMemberId.value!,
        apikey,
        '${tagData.namespace}:${tagData.key}',
        direction,
        parser: EHSpiderParser.voteTagResponse2ErrorMessage,
      );
      if (message != null && message.isNotEmpty) {
        error = message;
      }
    } catch (e, stack) {
      error = _tagError(e);
      log.error('voteTagFailed'.tr, error, stack);
    }
    if (!mounted || revision != _revision) {
      return;
    }
    if (session != _session || ModalRoute.of(context)?.isActive != true) {
      showVote(previous, LoadingState.idle);
      return;
    }
    if (error != null) {
      showVote(previous, LoadingState.idle);
      if (_current) {
        snack('voteTagFailed'.tr, error);
      }
      return;
    }
    showVote(next, LoadingState.success);
    if (_current) {
      toast('success'.tr);
    }
    onTagVoted?.call(isVotingUp, previous != null);
  }

  Future<void> handleAddTagToSet({required bool watch}) async {
    if (!_canAct() || _writingTag) {
      return;
    }
    final previous = findOnlineTag()?.tagSetNo;
    final previousId = previous == null ? null : _tagIn(previous)?.tagId;
    // Only a first-time add may skip the picker. Re-selecting the old set removes the tag.
    int? number = previous == null && preferenceSetting.enableDefaultTagSet.isTrue ? userSetting.defaultTagSetNo.value : null;
    if (number == null) {
      final owner = (_revision, _session);
      final result = await Get.dialog<({int tagSetNo, bool remember})>(EHTagSetDialog(currentTagSetNo: previous));
      if (result == null || !_current || owner != (_revision, _session) || _writingTag) {
        return;
      }
      if (previous == null ? findOnlineTag() != null : _tagIn(previous)?.tagId != previousId) {
        return;
      }
      number = result.tagSetNo;
      if (result.remember) {
        userSetting.saveDefaultTagSetNo(number);
      }
      if (number == previous && previousId != null) {
        await _deleteTag(number, previousId, watch);
        return;
      }
    }

    final destination = number;
    log.info('Add new watched tag: ${tagData.namespace}:${tagData.key},tagSetNumber:$destination, watch:$watch');
    await _writeTag(
      tagSetNo: destination,
      previousTagSetNo: previous,
      watch: watch,
      errorKey: 'addNewTagSetFailed',
      successKey: watch ? 'addNewWatchedTagSetSuccess' : 'addNewHiddenTagSetSuccess',
      completed: LoadingState.success,
      send: () => ehRequest.requestAddWatchedTag(
        tag: '${tagData.namespace}:${tagData.key}',
        tagWeight: 10,
        watch: watch,
        hidden: !watch,
        tagSetNo: destination,
        parser: EHSpiderParser.addTagSetResponse2Result,
      ),
    );
  }

  void showTagEditDialog({required int tagSetNo}) {
    if (!_canAct() || _writingTag) {
      return;
    }
    final tag = _tagIn(tagSetNo);
    if (tag == null) {
      return;
    }
    final id = tag.tagId;
    final owner = (_revision, _session);
    bool valid() => _current && owner == (_revision, _session) && _tagIn(tagSetNo)?.tagId == id;
    final useDialog = !styleSetting.isInMobileLayout;
    final editor = EHTagEditDialog(
      tag: tag,
      tagSetBackgroundColor: myTagsSetting.onlineTags[tagSetNo]!.tagSetBackGroundColor,
      isDialog: useDialog,
      onConfirm: (_, updated) {
        if (valid()) {
          log.info('Update watched tag: ${tagData.namespace}:${tagData.key}, tagSetNo:$tagSetNo');
          _writeTag(
            tagSetNo: tagSetNo,
            errorKey: 'updateTagFailed',
            send: () => ehRequest.requestUpdateWatchedTag(
              apiuid: userSetting.ipbMemberId.value!,
              apikey: apikey,
              tagId: id,
              tagColor: color2aRGBString(updated.backgroundColor),
              tagWeight: updated.weight,
              watch: updated.watched,
              hidden: updated.hidden,
            ),
          );
        }
      },
      onDelete: (_) {
        if (valid()) {
          _deleteTag(tagSetNo, id, tag.watched);
        }
      },
    );
    if (useDialog) {
      Get.dialog(Dialog(child: editor));
    } else {
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => SingleChildScrollView(child: editor),
      );
    }
  }

  Future<void> _deleteTag(int number, int id, bool watch) {
    log.info('Delete watched tag: ${tagData.namespace}:${tagData.key}, tagSetNo:$number');
    return _writeTag(
      tagSetNo: number,
      watch: watch,
      errorKey: 'deleteTagFailed',
      successKey: 'deleteTagSuccess',
      send: () => ehRequest.requestDeleteWatchedTag(watchedTagId: id, tagSetNo: number),
    );
  }

  Future<void> _writeTag({
    required int tagSetNo,
    required Future<void> Function() send,
    required String errorKey,
    int? previousTagSetNo,
    bool? watch,
    String successKey = 'success',
    LoadingState completed = LoadingState.idle,
  }) async {
    if (!_canAct() || _writingTag) {
      return;
    }
    final revision = _revision;
    final session = _session;
    void showState(LoadingState state) {
      setState(() {
        // Updating a tag can change both flags. Adding and removing only mark the chosen side.
        addWatchedTagState = watch == false ? LoadingState.idle : state;
        addHiddenTagState = watch == true ? LoadingState.idle : state;
      });
    }

    showState(LoadingState.loading);
    var result = LoadingState.idle;
    try {
      await send();
      if (session != _session) {
        return;
      }
      // A completed write still belongs in this account's cache after the dialog closes.
      await Future.wait([
        myTagsSetting.refreshOnlineTagSets(tagSetNo),
        if (previousTagSetNo != null && previousTagSetNo != tagSetNo) myTagsSetting.refreshOnlineTagSets(previousTagSetNo),
      ]);
      if (session == _session && revision == _revision) {
        result = completed;
        if (_current) {
          toast(successKey.tr);
        }
      }
    } catch (e, stack) {
      final message = _tagError(e);
      log.error(errorKey.tr, message, stack);
      if (session == _session && revision == _revision && _current) {
        toast(e is EHParseException ? message : '${errorKey.tr}: $message', isShort: false);
      }
    } finally {
      if (mounted && revision == _revision) {
        showState(result);
      }
    }
  }

  void gotoTagSets() {
    if (_canAct()) {
      backRoute();
      toRoute(Routes.tagSets);
    }
  }
}

/// Shared header + HTML intro widgets for [EHTagDialog] and [EHTagBottomSheet].
class EHTagDialogHeader extends StatelessWidget {
  final TagData tagData;
  final bool showCloseButton;

  const EHTagDialogHeader({Key? key, required this.tagData, this.showCloseButton = false}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () async {
                    await FlutterClipboard.copy('${tagData.namespace}:"${tagData.key}"');
                    if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
                      toast('hasCopiedToClipboard'.tr);
                    }
                  },
                  child: Text(
                    '${tagData.namespace}:${tagData.key}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                if (tagData.tagName != null)
                  Text(
                    '${tagData.translatedNamespace ?? tagData.namespace}:${tagData.tagName}',
                    style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
                  ),
              ],
            ),
          ),
          if (showCloseButton)
            IconButton(
              icon: const Icon(Icons.close, size: 20),
              onPressed: () {
                if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
                  backRoute();
                }
              },
            ),
        ],
      ),
    );
  }
}

class EHTagDialogInfo extends StatelessWidget {
  final TagData tagData;
  final double maxHeight;
  final ScrollController scrollController;

  const EHTagDialogInfo({Key? key, required this.tagData, required this.maxHeight, required this.scrollController}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final content = '${tagData.fullTagName ?? ''}${tagData.intro ?? ''}${tagData.links ?? ''}';
    if (content.isEmpty) {
      return const SizedBox.shrink();
    }

    // ListViewMode.padding keeps the scrollbar flush with the viewport's right edge
    // (the scrollbar is drawn outside the viewport padding) while the text keeps
    // its horizontal inset.
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: EHWheelSpeedController(
          controller: scrollController,
          child: HtmlWidget(
            content,
            renderMode: ListViewMode(
              shrinkWrap: true,
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            ),
            textStyle: const TextStyle(fontSize: 13),
            onErrorBuilder: (context, element, error) => Text('$element error: $error'),
            onLoadingBuilder: (context, element, loadingProgress) => const CircularProgressIndicator(),
            onTapUrl: launchUrlString,
            customWidgetBuilder: (element) {
              if (element.localName != 'img') {
                return null;
              }
              return Center(
                child: EHWarningImage(
                  warning: preferenceSetting.showR18GImageDirectly.isFalse && element.attributes['nsfw'] == 'R18G',
                  src: element.attributes['src']!,
                ).marginSymmetric(vertical: 20),
              );
            },
          ),
        ),
      ),
    ).enableMouseDrag();
  }
}
