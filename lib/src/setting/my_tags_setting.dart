import 'dart:async';
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:retry/retry.dart';

import '../config/ui_config.dart';
import '../exception/eh_site_exception.dart';
import '../model/tag_set.dart';
import '../network/eh_request.dart';
import '../service/jh_service.dart';
import '../utils/eh_spider_parser.dart';
import '../service/log.dart';

typedef MyTagsPage = ({
  List<({int number, String name})> tagSets,
  bool tagSetEnable,
  Color? tagSetBackgroundColor,
  List<WatchedTag> tags,
  String apikey,
});

MyTagsSetting myTagsSetting = MyTagsSetting();

class MyTagsSetting with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  Map<int, ({bool enable, Color? tagSetBackGroundColor, List<WatchedTag> tags})> onlineTags = {};

  final _revision = ValueNotifier(0);
  ValueListenable<int> get revision => _revision;
  final _requests = <int, Object>{};
  Set<Object>? _setListReaders;
  (int, int)? _loadedFor;

  (int, int)? get _account {
    final member = userSetting.ipbMemberId.value;
    if (member == null || (UIConfig.isMacOS && !ehRequest.matchesCurrentAccount)) {
      return null;
    }
    return (member, ehRequest.ranklistAccountRevision.value);
  }

  Iterable<TagData> get enabledHiddenTags sync* {
    if (_loadedFor == null || _loadedFor != _account) {
      return;
    }
    for (final set in onlineTags.values) {
      if (set.enable) {
        for (final tag in set.tags) {
          if (tag.hidden) {
            yield tag.tagData;
          }
        }
      }
    }
  }

  static const int defaultTagSetNo = 1;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..add(userSetting);

  @override
  Future<void> doInitBean() async {
    if (UIConfig.isMacOS) {
      // Cookies can change before the login form updates UserSetting.
      ever(ehRequest.ranklistAccountRevision, (_) => _clearOnlineTagSets());
    }
    ever(userSetting.ipbMemberId, (_) {
      if (userSetting.hasLoggedIn()) {
        unawaited(refreshAllOnlineTagSets());
      } else {
        _clearOnlineTagSets();
      }
    });
  }

  @override
  Future<void> doAfterBeanReady() => refreshAllOnlineTagSets();

  Future<void> refreshAllOnlineTagSets() async {
    if (!userSetting.hasLoggedIn()) {
      return;
    }

    _clearOnlineTagSets();
    if (_account != null) {
      _setListReaders = {};
      await refreshOnlineTagSets(defaultTagSetNo);
    }
  }

  Future<void> refreshOnlineTagSets(int tagSetNo) async {
    if (!userSetting.hasLoggedIn()) {
      return;
    }
    try {
      await readOnlineTagSet(tagSetNo, retryRequests: true);
    } catch (e) {
      log.error(
          'getTagSetFailed'.tr,
          switch (e) {
            DioException() => e.errorMsg,
            EHSiteException() => e.message,
            _ => e.toString(),
          });
    }
  }

  /// Share the settings page's existing read. Never let a previous login, a
  /// superseded refresh or a late retry publish tags for the current session.
  Future<MyTagsPage?> readOnlineTagSet(int number, {bool retryRequests = false}) async {
    final account = _account;
    if (account == null) {
      return null;
    }
    final request = _requests[number] = Object();
    if (number == defaultTagSetNo) {
      _setListReaders?.add(request);
    }
    bool current() => _account == account && identical(_requests[number], request);
    MyTagsPage page;
    try {
      page = await retry(
        () {
          if (!current()) {
            throw StateError('Tag set request superseded');
          }
          return ehRequest.requestMyTagsPage(tagSetNo: number, parser: EHSpiderParser.myTagsPage2TagSetNamesAndTagSetsAndApikey);
        },
        retryIf: (e) => e is DioException && current(),
        maxAttempts: retryRequests ? 3 : 1,
      );
    } catch (_) {
      _finishSetListRead(request, null);
      if (!current()) {
        return null;
      }
      if (UIConfig.isMacOS && onlineTags.remove(number) != null) {
        _revision.value++;
      }
      rethrow;
    }

    _finishSetListRead(request, account == _account ? page : null);
    if (!current()) {
      return null;
    }
    _loadedFor = account;
    onlineTags[number] = (
      enable: page.tagSetEnable,
      tagSetBackGroundColor: page.tagSetBackgroundColor,
      // The settings editor translates and mutates its own copy.
      tags: retryRequests ? page.tags : page.tags.map((tag) => tag.copyWith()).toList(),
    );
    _revision.value++;
    return page;
  }

  // Only the latest request can publish set 1's contents, but any overlapping
  // read in this batch can supply the list. A failure retires only that reader.
  void _finishSetListRead(Object request, MyTagsPage? page) {
    final readers = _setListReaders;
    if (readers == null || !readers.remove(request)) {
      return;
    }
    if (page == null || page.tagSets.isEmpty) {
      if (readers.isEmpty) {
        _setListReaders = null;
      }
      return;
    }
    _setListReaders = null;
    for (final set in page.tagSets) {
      if (!_requests.containsKey(set.number)) {
        unawaited(refreshOnlineTagSets(set.number));
      }
    }
  }

  ({Color? tagSetBackGroundColor, WatchedTag tag})? getOnlineTagSetByTagData(TagData tagData) {
    for (({bool enable, Color? tagSetBackGroundColor, List<WatchedTag> tags}) tagSetInfo in onlineTags.values) {
      WatchedTag? tagSet = tagSetInfo.tags.firstWhereOrNull((tagSet) => tagSet.tagData.namespace == tagData.namespace && tagSet.tagData.key == tagData.key);
      if (tagSet != null) {
        return (tagSetBackGroundColor: tagSetInfo.tagSetBackGroundColor, tag: tagSet);
      }
    }

    return null;
  }

  void _clearOnlineTagSets() {
    _setListReaders = null;
    _requests.clear();
    _loadedFor = null;
    onlineTags.clear();
    _revision.value++;
  }
}
