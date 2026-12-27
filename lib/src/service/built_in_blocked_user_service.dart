import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:retry/retry.dart';

import '../network/eh_request.dart';
import 'jh_service.dart';
import 'local_block_rule_service.dart';
import 'log.dart';

BuiltInBlockedUserService builtInBlockedUserService = BuiltInBlockedUserService();

typedef EHUser = ({int userId, String name});

class BuiltInBlockedUserService with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean, ExtraBlockRuleProvider {
  final RxList<EHUser> _blockedUsers = RxList();
  Map<String, List<LocalBlockRule>> _rules = const {};

  List<EHUser> get blockedUsers => _blockedUsers.toList();

  @override
  ConfigEnum get configEnum => ConfigEnum.builtInBlockedUser;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([localBlockRuleService]);

  @override
  void applyBeanConfig(String configString) => _replaceUsers(jsonDecode(configString));

  void _replaceUsers(List rows) {
    final users = rows.map((row) => (userId: row['userId'] as int, name: row['name'] as String)).toList();
    final rules = <String, List<LocalBlockRule>>{};

    // Each ID or exact name is an alternative, including when a comment has no ID.
    void add(LocalBlockAttributeEnum attribute, String expression) {
      rules['${attribute.name}:$expression'] = [
        LocalBlockRule(target: target, attribute: attribute, pattern: LocalBlockPatternEnum.equal, expression: expression),
      ];
    }

    for (final user in users) {
      add(LocalBlockAttributeEnum.userId, user.userId.toString());
      if (user.name.isNotEmpty) {
        add(LocalBlockAttributeEnum.userName, user.name);
      }
    }
    _rules = rules;
    _blockedUsers.value = users;
  }

  @override
  String toConfigString() {
    return jsonEncode(_blockedUsers.map((user) => {'userId': user.userId, 'name': user.name}).toList());
  }

  @override
  Future<void> doInitBean() async {
    localBlockRuleService.registerExtraBlockRuleProvider(this);
  }

  @override
  Future<void> doAfterBeanReady() async {
    String json;
    try {
      json = await retry(
        () => ehRequest.get(
          url: 'https://raw.githubusercontent.com/jiangtian616/JHenTai/refs/heads/master/built_in_blocked_user.json',
          parser: simpleParser,
        ),
        maxAttempts: 5,
        onRetry: (error) => log.warning('Get built-in blocked user data failed, retrying', error),
      );
    } on DioException catch (e) {
      log.error('Get built-in blocked user data failed after 5 times', e);
      return;
    }

    Map map = jsonDecode(json);
    if (map.isEmpty) {
      log.warning('Built-in blocked user data is empty');
      return;
    }

    int version = map['version'] as int;
    int formatVersion = map['formatVersion'] as int;
    String updateTime = map['updateTime'] as String;
    _replaceUsers(map['blockedUsers'] as List);

    log.info('Built-in blocked user data loaded, version: $version, formatVersion: $formatVersion, updateTime: $updateTime, user count: ${_blockedUsers.length}');
    await saveBeanConfig();
  }

  @override
  LocalBlockTargetEnum get target => LocalBlockTargetEnum.comment;

  @override
  Map<String, List<LocalBlockRule>> get extraGroupedRules => preferenceSetting.useBuiltInBlockedUsers.isTrue ? _rules : const {};
}
