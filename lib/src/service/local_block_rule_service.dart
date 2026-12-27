import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:get/get_utils/get_utils.dart' show Trans;
import 'package:jhentai/src/database/dao/block_rule_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';

import '../model/gallery_comment.dart';
import 'jh_service.dart';
import 'log.dart';

LocalBlockRuleService localBlockRuleService = LocalBlockRuleService();

typedef GalleryBlockFilter = List<Gallery> Function(List<Gallery> galleries);

abstract interface class ExtraBlockRuleProvider {
  LocalBlockTargetEnum get target;

  Map<String, List<LocalBlockRule>> get extraGroupedRules;
}

typedef _Test = bool Function(Object item);
typedef BlockRuleValidation = ({bool success, String? msg});
const _valid = (success: true, msg: null);

class LocalBlockRuleService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const _standard = LocalBlockRuleHandler<Object>();
  final List<LocalBlockRuleHandler> handlers = [_standard];
  final List<ExtraBlockRuleProvider> extraBlockRuleProviders = [];

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  LocalBlockRuleHandler getHandlerByRule(LocalBlockRule rule) {
    if (handlers.length == 1 && identical(handlers.first, _standard)) {
      return _standard;
    }
    LocalBlockRuleHandler? best;
    for (final handler in handlers) {
      if (handler.matchRule(rule) && (best == null || handler.order < best.order)) {
        best = handler;
      }
    }
    return best ?? (throw const FormatException('Unsupported block rule'));
  }

  void registerExtraBlockRuleProvider(ExtraBlockRuleProvider provider) => extraBlockRuleProviders.add(provider);

  void unregisterExtraBlockRuleProvider(ExtraBlockRuleProvider provider) => extraBlockRuleProviders.remove(provider);

  Future<List<LocalBlockRule>> getBlockRules() async {
    final rows = await BlockRuleDao.selectBlockRules();
    return _groups(rows).expand((group) => group).toList();
  }

  Future<List<LocalBlockRule>> getBlockRulesForBackup() async {
    // The display path can omit unreadable groups. A backup must account for every row.
    final rows = await BlockRuleDao.selectBlockRules();
    return _validatedRules(rows.map(LocalBlockRule._fromRow)).toList();
  }

  BlockRuleValidation _validateGroup(String? groupId, List<LocalBlockRule> rules) {
    if (groupId == null || groupId.isEmpty || rules.isEmpty) {
      return (success: false, msg: 'incompleteInformation'.tr);
    }
    for (final rule in rules) {
      if (rule.target != rules.first.target) {
        return (success: false, msg: 'notSameBlockingRuleTargetHint'.tr);
      }
      final result = getHandlerByRule(rule).validateRule(rule);
      if (!result.success) {
        return result;
      }
    }
    return _valid;
  }

  Future<BlockRuleValidation> upsertBlockRule(LocalBlockRule rule) async {
    final result = _validateGroup(rule.groupId, [rule]);
    if (result.success) {
      await BlockRuleDao.upsertBlockRule(rule._row(rule.groupId!, keepId: true));
    }
    return result;
  }

  Future<BlockRuleValidation> replaceBlockRulesByGroup(String groupId, List<LocalBlockRule> rules) async {
    final result = _validateGroup(groupId, rules);
    if (result.success) {
      final rows = [for (final rule in rules) rule._row(groupId)];
      await appDb.transaction(() async {
        await BlockRuleDao.deleteBlockRuleByGroupId(groupId);
        await BlockRuleDao.insertBlockRules(rows);
      });
    }
    return result;
  }

  Iterable<LocalBlockRule> _validatedRules(Iterable<LocalBlockRule> rules) sync* {
    for (final group in rules.groupListsBy((rule) => rule.groupId).entries) {
      final result = _validateGroup(group.key, group.value);
      if (!result.success) {
        throw FormatException(result.msg ?? 'Invalid block rule group');
      }
      yield* group.value;
    }
  }

  Future<void> Function() prepareBlockRuleImport(List<LocalBlockRule> rules) {
    // Row IDs belong to the exporting database.
    final rows = [for (final rule in _validatedRules(rules)) rule._row(rule.groupId!)];
    return () async {
      if (rows.isNotEmpty) {
        await BlockRuleDao.insertMissingGroups(rows);
      }
    };
  }

  Future<void> importBlockRules(List<LocalBlockRule> rules) async => prepareBlockRuleImport(rules)();

  Future<BlockRuleValidation> removeLocalBlockRulesByGroupId(String groupId) async {
    if (await BlockRuleDao.deleteBlockRuleByGroupId(groupId) == 0) {
      return (success: false, msg: 'Update database failed');
    }
    return _valid;
  }

  Future<bool> existsGroup(String groupId) => BlockRuleDao.existsGroup(groupId);

  Future<({bool success, bool inserted, String? msg})> insertBlockRuleIfAbsent(LocalBlockRule rule) async {
    final result = _validateGroup(rule.groupId, [rule]);
    if (!result.success) {
      return (success: false, inserted: false, msg: result.msg);
    }
    final row = rule._row(rule.groupId!);
    return appDb.transaction(() async {
      if (await BlockRuleDao.existsStandaloneRule(row)) {
        return (success: true, inserted: false, msg: null);
      }
      if (await BlockRuleDao.existsGroup(row.groupId.value)) {
        // Quick-add must never append a condition to an existing group.
        return (success: false, inserted: false, msg: 'internalError'.tr);
      }
      await BlockRuleDao.insertBlockRule(row);
      return (success: true, inserted: true, msg: null);
    });
  }

  Future<List<T>> executeRules<T>(List<T> items) async {
    final results = List<T>.of(items);
    final target = LocalBlockTargetEnum.values.firstWhereOrNull((target) => target.model == T);
    if (target == null || results.isEmpty) {
      return results;
    }
    try {
      final rows = await BlockRuleDao.selectBlockRulesByTarget(target.code);
      _filter(results, target, _compile(target, _groups(rows)));
    } catch (e, stack) {
      log.error('Could not apply blocking rules', e, stack);
    }
    return results;
  }

  /// A snapshot owns its compiled local rules. Providers can change between calls.
  Stream<GalleryBlockFilter> watchGalleryRules() {
    const target = LocalBlockTargetEnum.gallery;
    return BlockRuleDao.watchBlockRulesByTarget(target.code).distinct(const ListEquality<BlockRuleData>().equals).map((rows) {
      final local = _compile(target, _groups(rows));
      return (galleries) {
        final results = List<Gallery>.of(galleries);
        try {
          _filter(results, target, local);
        } catch (e, stack) {
          log.error('Could not apply gallery blocking rules', e, stack);
        }
        return results;
      };
    });
  }

  // Never drop a single bad condition from an AND group: that would broaden it.
  Iterable<List<LocalBlockRule>> _groups(List<BlockRuleData> rows) {
    if (rows.isEmpty) {
      return const [];
    }
    final groups = <String, List<LocalBlockRule>>{};
    final invalid = <String>{};
    for (final row in rows) {
      try {
        final rule = LocalBlockRule._fromRow(row);
        final group = groups[row.groupId] ??= [];
        if (row.groupId.isEmpty || !_standard.matchRule(rule) || (group.isNotEmpty && group.first.target != rule.target)) {
          invalid.add(row.groupId);
        } else {
          group.add(rule);
        }
      } on FormatException {
        invalid.add(row.groupId);
      }
    }
    if (invalid.isNotEmpty) {
      for (final id in invalid) {
        groups.remove(id);
      }
      log.warning('Ignoring ${invalid.length} unreadable block rule groups');
    }
    return groups.values;
  }

  List<_Test> _compile(LocalBlockTargetEnum target, Iterable<List<LocalBlockRule>> groups) {
    if (groups.isEmpty) {
      return const [];
    }
    final exact = <LocalBlockAttributeEnum, Set<String>>{};
    final tests = <_Test>[];
    for (final group in groups) {
      if (group.isEmpty || group.any((rule) => rule.target != target)) {
        continue;
      }
      try {
        final first = group.first;
        if (group.length == 1 && first.pattern == LocalBlockPatternEnum.equal && identical(getHandlerByRule(first), _standard)) {
          if (_standard.matchRule(first) && first.expression.isNotEmpty) {
            (exact[first.attribute] ??= {}).add(first.expression);
          }
          continue;
        }
        if (group.length == 1) {
          tests.add(_compileCondition(first));
          continue;
        }
        final conditions = group.map(_compileCondition).toList();
        tests.add((item) {
          for (final condition in conditions) {
            if (!condition(item)) {
              return false;
            }
          }
          return true;
        });
      } on FormatException {
        log.warning('Ignoring an invalid block rule group');
      }
    }
    return [
      for (final entry in exact.entries) _textTest(entry.key, entry.value.contains),
      ...tests,
    ];
  }

  _Test _compileCondition(LocalBlockRule rule) {
    final handler = getHandlerByRule(rule);
    if (identical(handler, _standard)) {
      return _condition(rule);
    }
    if (!handler.validateRule(rule).success) {
      throw const FormatException('Invalid block rule');
    }
    return (item) => handler.executeRule(item, rule);
  }

  void _filter<T>(List<T> results, LocalBlockTargetEnum target, List<_Test> local) {
    if (results.isEmpty) {
      return;
    }
    var tests = local;
    for (final provider in extraBlockRuleProviders) {
      try {
        if (provider.target == target) {
          final extra = _compile(target, provider.extraGroupedRules.values);
          if (extra.isNotEmpty) {
            tests = [...tests, ...extra];
          }
        }
      } catch (e, stack) {
        log.error('Could not load extra blocking rules', e, stack);
      }
    }
    if (tests.isEmpty) {
      return;
    }
    results.removeWhere((item) {
      for (final test in tests) {
        if (test(item as Object)) {
          return true;
        }
      }
      return false;
    });
  }
}

class LocalBlockRuleHandler<ITEM> {
  const LocalBlockRuleHandler();

  int get order => 10;

  bool matchRule(LocalBlockRule rule) => rule.attribute.target == rule.target && rule.pattern.attributes.contains(rule.attribute);

  BlockRuleValidation validateRule(LocalBlockRule rule) {
    try {
      _condition(rule);
      return _valid;
    } on FormatException catch (e) {
      return (success: false, msg: e.message.tr);
    }
  }

  bool executeRule(ITEM item, LocalBlockRule rule) => _condition(rule)(item as Object);
}

_Test _condition(LocalBlockRule rule) {
  final attribute = rule.attribute;
  final expression = rule.expression;
  if (!LocalBlockRuleService._standard.matchRule(rule) || expression.isEmpty) {
    throw const FormatException('incompleteInformation');
  }
  switch (rule.pattern) {
    case LocalBlockPatternEnum.equal:
      return _textTest(attribute, (value) => value == expression);
    case LocalBlockPatternEnum.like:
      return _textTest(attribute, (value) => value.contains(expression));
    case LocalBlockPatternEnum.notContain:
      final includes = _textTest(attribute, (value) => value.contains(expression));
      return (item) => !includes(item);
    case LocalBlockPatternEnum.regex:
      try {
        return _textTest(attribute, RegExp(expression).hasMatch);
      } on FormatException {
        throw const FormatException('inputRegexHint');
      }
    case LocalBlockPatternEnum.gt:
    case LocalBlockPatternEnum.gte:
    case LocalBlockPatternEnum.st:
    case LocalBlockPatternEnum.ste:
      final threshold = double.tryParse(expression);
      if (threshold == null || !threshold.isFinite) {
        throw const FormatException('inputNumberHint');
      }
      final pattern = rule.pattern;
      return (item) {
        final score = double.tryParse((item as GalleryComment).score);
        if (score == null || !score.isFinite) {
          return false;
        }
        return switch (pattern) {
          LocalBlockPatternEnum.gt => score > threshold,
          LocalBlockPatternEnum.gte => score >= threshold,
          LocalBlockPatternEnum.st => score < threshold,
          LocalBlockPatternEnum.ste => score <= threshold,
          _ => false,
        };
      };
  }
}

_Test _textTest(LocalBlockAttributeEnum attribute, bool Function(String) matches) {
  bool present(String? value) => value != null && matches(value);
  return switch (attribute) {
    LocalBlockAttributeEnum.title => (item) => matches((item as Gallery).title),
    LocalBlockAttributeEnum.uploader => (item) => present((item as Gallery).uploader),
    LocalBlockAttributeEnum.gid => (item) => matches((item as Gallery).gid.toString()),
    LocalBlockAttributeEnum.tag => (item) {
        for (final tags in (item as Gallery).tags.values) {
          for (final tag in tags) {
            final data = tag.tagData;
            if (matches('${data.namespace}:${data.key}') ||
                (data.translatedNamespace != null && data.tagName != null && matches('${data.translatedNamespace}:${data.tagName}'))) {
              return true;
            }
          }
        }
        return false;
      },
    LocalBlockAttributeEnum.userName => (item) => present((item as GalleryComment).username),
    LocalBlockAttributeEnum.userId => (item) => present((item as GalleryComment).userId?.toString()),
    LocalBlockAttributeEnum.content => (item) => matches((item as GalleryComment).content.text),
    LocalBlockAttributeEnum.score => throw const FormatException('inputNumberHint'),
  };
}

enum LocalBlockTargetEnum {
  gallery(0, 'gallery', Gallery),
  comment(1, 'comment', GalleryComment),
  ;

  final int code;
  final String desc;
  final Type model;

  const LocalBlockTargetEnum(this.code, this.desc, this.model);

  static final _byCode = {for (final value in values) value.code: value};

  static LocalBlockTargetEnum fromCode(int code) => _byCode[code] ?? (throw const FormatException('Invalid block rule code'));
}

enum LocalBlockAttributeEnum {
  title(0, LocalBlockTargetEnum.gallery, 'title'),
  tag(10, LocalBlockTargetEnum.gallery, 'tag'),
  uploader(20, LocalBlockTargetEnum.gallery, 'uploader'),
  gid(30, LocalBlockTargetEnum.gallery, 'gid'),
  userName(100, LocalBlockTargetEnum.comment, 'userName'),
  userId(110, LocalBlockTargetEnum.comment, 'userId'),
  score(120, LocalBlockTargetEnum.comment, 'score'),
  content(130, LocalBlockTargetEnum.comment, 'content'),
  ;

  final int code;
  final LocalBlockTargetEnum target;
  final String desc;

  const LocalBlockAttributeEnum(this.code, this.target, this.desc);

  static List<LocalBlockAttributeEnum> withTarget(LocalBlockTargetEnum? target) => LocalBlockAttributeEnum.values.where((e) => e.target == target).toList();

  static final _byCode = {for (final value in values) value.code: value};

  static LocalBlockAttributeEnum fromCode(int code) => _byCode[code] ?? (throw const FormatException('Invalid block rule code'));
}

const _textAttributes = [
  LocalBlockAttributeEnum.title,
  LocalBlockAttributeEnum.tag,
  LocalBlockAttributeEnum.uploader,
  LocalBlockAttributeEnum.userName,
];

enum LocalBlockPatternEnum {
  equal(
    0,
    [
      LocalBlockAttributeEnum.tag,
      LocalBlockAttributeEnum.uploader,
      LocalBlockAttributeEnum.userName,
      LocalBlockAttributeEnum.userId,
      LocalBlockAttributeEnum.gid
    ],
    '=',
  ),
  gt(10, [LocalBlockAttributeEnum.score], '>'),
  gte(20, [LocalBlockAttributeEnum.score], '>='),
  st(30, [LocalBlockAttributeEnum.score], '<'),
  ste(40, [LocalBlockAttributeEnum.score], '<='),
  like(50, [..._textAttributes, LocalBlockAttributeEnum.content], 'contain'),
  notContain(60, _textAttributes, 'notContain'),
  regex(70, [..._textAttributes, LocalBlockAttributeEnum.content], 'regex'),
  ;

  final int code;
  final List<LocalBlockAttributeEnum> attributes;
  final String desc;

  const LocalBlockPatternEnum(this.code, this.attributes, this.desc);

  static List<LocalBlockPatternEnum> withAttribute(LocalBlockAttributeEnum? attribute) =>
      LocalBlockPatternEnum.values.where((e) => e.attributes.contains(attribute)).toList();

  static final _byCode = {for (final value in values) value.code: value};

  static LocalBlockPatternEnum fromCode(int code) => _byCode[code] ?? (throw const FormatException('Invalid block rule code'));
}

class LocalBlockRule {
  int? id;

  String? groupId;

  LocalBlockTargetEnum target;

  LocalBlockAttributeEnum attribute;

  LocalBlockPatternEnum pattern;

  String expression;

  LocalBlockRule({
    this.id,
    this.groupId,
    required this.target,
    required this.attribute,
    required this.pattern,
    required this.expression,
  });

  LocalBlockRule._fromRow(BlockRuleData row)
      : id = row.id,
        groupId = row.groupId,
        target = LocalBlockTargetEnum.fromCode(row.target),
        attribute = LocalBlockAttributeEnum.fromCode(row.attribute),
        pattern = LocalBlockPatternEnum.fromCode(row.pattern),
        expression = row.expression;

  BlockRuleCompanion _row(String group, {bool keepId = false}) => BlockRuleCompanion.insert(
        id: keepId && id != null ? Value(id!) : const Value.absent(),
        groupId: group,
        target: target.code,
        attribute: attribute.code,
        pattern: pattern.code,
        expression: expression,
      );

  @override
  String toString() {
    return 'LocalBlockRule{id: $id, groupId: $groupId, target: $target, attribute: $attribute, pattern: $pattern, expression: $expression}';
  }

  bool match(Object item) => target.model == item.runtimeType;

  Map<String, dynamic> toJson() {
    return {
      "id": id,
      "groupId": groupId,
      "target": target.code,
      "attribute": attribute.code,
      "pattern": pattern.code,
      "expression": expression,
    };
  }

  factory LocalBlockRule.fromJson(Map<String, dynamic> json) {
    return LocalBlockRule(
      id: json["id"],
      groupId: json["groupId"],
      target: LocalBlockTargetEnum.fromCode(json["target"]),
      attribute: LocalBlockAttributeEnum.fromCode(json["attribute"]),
      pattern: LocalBlockPatternEnum.fromCode(json["pattern"]),
      expression: json["expression"],
    );
  }
}
