import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../exception/eh_site_exception.dart';
import '../network/favorite_popup.dart';
import '../setting/favorite_setting.dart';
import '../service/log.dart';
import '../utils/route_util.dart';
import '../utils/snack_util.dart';

typedef FavoriteDialogResult = ({FavoritePopupValue original, FavoritePopupValue target, bool remember});

class EHFavoriteDialog extends StatefulWidget {
  const EHFavoriteDialog({super.key, this.loadFavorite});

  final Future<FavoritePopupValue> Function()? loadFavorite;

  @override
  State<EHFavoriteDialog> createState() => _EHFavoriteDialogState();
}

class _EHFavoriteDialogState extends State<EHFavoriteDialog> {
  FavoritePopupValue _original = const FavoritePopupValue(null, '');

  final TextEditingController _controller = TextEditingController();

  bool remember = false;

  bool inNoteMode = false;

  LoadingState _loadingState = LoadingState.idle;

  @override
  void initState() {
    super.initState();
    if (widget.loadFavorite != null) {
      _loadFavorite();
    } else {
      _loadingState = LoadingState.success;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SimpleDialog(
      title: Center(child: Text('chooseFavorite'.tr)),
      children: [
        LoadingStateIndicator(
          loadingState: _loadingState,
          errorTapCallback: _loadFavorite,
          successWidgetBuilder: () => Obx(
            () => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ...favoriteSetting.favoriteTagNames
                    .mapIndexed(
                      (index, tagName) => ListTile(
                        dense: true,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                        selected: _original.category == index,
                        selectedTileColor: UIConfig.favoriteDialogTileColor(context),
                        title: Text(
                          tagName,
                          style: const TextStyle(fontSize: UIConfig.favoriteDialogLeadingTextSize),
                        ),
                        trailing: favoriteSetting.favoriteCounts[index] < 0
                            ? null
                            : Text(
                                favoriteSetting.favoriteCounts[index].toString(),
                                style: TextStyle(fontSize: UIConfig.favoriteDialogTrailingTextSize, color: UIConfig.favoriteDialogCountTextColor(context)),
                              ),
                        onTap: () => _finish(index == _original.category ? const FavoritePopupValue(null, '') : FavoritePopupValue(index, _controller.text)),
                      ),
                    )
                    .toList(),
                const Divider(height: 12),
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 12, right: 12),
                  title: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (preferenceSetting.enableDefaultFavorite.isTrue) Flexible(child: Text('asYourDefault'.tr)),
                      if (preferenceSetting.enableDefaultFavorite.isTrue) Checkbox(value: remember, onChanged: (value) => setState(() => remember = value!)),
                    ],
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.edit_note),
                    onPressed: () {
                      setState(() {
                        inNoteMode = !inNoteMode;
                      });
                    },
                  ),
                ).marginOnly(top: 4),
                if (inNoteMode)
                  Row(
                    children: [
                      Expanded(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: TextField(
                            controller: _controller,
                            inputFormatters: [LengthLimitingTextInputFormatter(200)],
                            style: const TextStyle(fontSize: 12),
                            minLines: 1,
                            maxLines: 4,
                            decoration: const InputDecoration(isDense: true),
                          ),
                        ).paddingOnly(left: 8),
                      ),
                      TextButton(
                        child: Text('OK'.tr),
                        onPressed: () {
                          if (_original.category == null) {
                            toast('addNoteHint'.tr);
                            return;
                          }

                          _finish(FavoritePopupValue(_original.category, _controller.text));
                        },
                      ),
                    ],
                  ).marginOnly(top: 4, bottom: 4),
              ],
            ),
          ),
        ),
      ],
      contentPadding: const EdgeInsets.only(top: 18, left: 12, right: 12, bottom: 12),
    );
  }

  void _finish(FavoritePopupValue target) {
    backRoute(result: (original: _original, target: target, remember: remember));
  }

  Future<void> _loadFavorite() async {
    if (_loadingState == LoadingState.loading) {
      return;
    }
    setState(() => _loadingState = LoadingState.loading);

    log.info('Get gallery favorite info');
    try {
      final favorite = await widget.loadFavorite!();
      if (!mounted) {
        return;
      }
      _controller.text = favorite.note;
      setState(() {
        _original = favorite;
        if (_controller.text.isNotEmpty) {
          inNoteMode = true;
        }
        _loadingState = LoadingState.success;
      });
    } on FavoriteRequestFailure catch (failure) {
      if (!mounted) {
        return;
      }
      final reason = failure.issue == FavoriteWriteIssue.authenticationRequired ? 'needLoginToOperate' : 'ehServerError';
      snack('getGalleryFavoriteInfoFailed'.tr, reason.tr, isShort: true);
      setState(() => _loadingState = LoadingState.error);
    } on DioException catch (e) {
      if (!mounted) {
        return;
      }
      log.error('getGalleryFavoriteInfoFailed'.tr, e.errorMsg);
      snack('getGalleryFavoriteInfoFailed'.tr, e.errorMsg ?? '', isShort: true);
      setState(() => _loadingState = LoadingState.error);
      return;
    } on EHSiteException catch (e) {
      if (!mounted) {
        return;
      }
      log.error('getGalleryFavoriteInfoFailed'.tr, e.message);
      snack('getGalleryFavoriteInfoFailed'.tr, e.message, isShort: true);
      setState(() => _loadingState = LoadingState.error);
      return;
    } catch (e, s) {
      if (!mounted) {
        return;
      }
      log.error('getGalleryFavoriteInfoFailed'.tr, e, s);
      snack('getGalleryFavoriteInfoFailed'.tr, e.toString(), isShort: true);
      setState(() => _loadingState = LoadingState.error);
      return;
    }
  }
}
