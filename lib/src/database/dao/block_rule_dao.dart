import 'package:drift/drift.dart';

import '../database.dart';

class BlockRuleDao {
  static Future<List<BlockRuleData>> selectBlockRules() {
    return (appDb.select(appDb.blockRule)..orderBy([(row) => OrderingTerm.asc(row.id)])).get();
  }

  static Future<List<BlockRuleData>> selectBlockRulesByTarget(int target) {
    return _blockRulesByTarget(target).get();
  }

  static Stream<List<BlockRuleData>> watchBlockRulesByTarget(int target) => _blockRulesByTarget(target).watch();

  static Selectable<BlockRuleData> _blockRulesByTarget(int target) {
    // A mixed-target group must not turn into two weaker groups when read separately.
    final table = appDb.blockRule;
    final otherGroups = appDb.selectOnly(table)
      ..addColumns([table.groupId])
      ..where(table.target.equals(target).not());
    return appDb.select(table)..where((r) => r.target.equals(target) & r.groupId.isNotInQuery(otherGroups));
  }

  static Future<int> insertBlockRule(BlockRuleCompanion rule) {
    return appDb.into(appDb.blockRule).insert(rule);
  }

  static Future<void> insertBlockRules(Iterable<BlockRuleCompanion> rules) {
    return appDb.batch((batch) => batch.insertAll(appDb.blockRule, rules));
  }

  static Future<void> insertMissingGroups(List<BlockRuleCompanion> rows) {
    return appDb.transaction(() async {
      final before = await selectBlockRules();
      final existing = before.map((row) => row.groupId).toSet();
      final missing = rows.where((row) => !existing.contains(row.groupId.value)).toList();
      if (missing.isEmpty) {
        return;
      }
      await insertBlockRules(missing);

      // SQLite assigns increasing local IDs. An incomplete AND group would
      // block too much, so check old and new conditions before committing.
      final saved = await selectBlockRules();
      if (saved.length != before.length + missing.length) {
        throw StateError('Incomplete block rule import');
      }
      for (final (i, row) in saved.indexed) {
        final expected = i < before.length ? before[i] : row.copyWithCompanion(missing[i - before.length]);
        if (row != expected) {
          throw StateError('Unexpected block rule after import');
        }
      }
    });
  }

  static Future<int> upsertBlockRule(BlockRuleCompanion rule) {
    return appDb.into(appDb.blockRule).insertOnConflictUpdate(rule);
  }

  static Future<int> deleteBlockRuleByGroupId(String groupId) {
    return (appDb.delete(appDb.blockRule)..where((r) => r.groupId.equals(groupId))).go();
  }

  static Future<bool> existsGroup(String groupId) => _exists(appDb.blockRule.groupId.equals(groupId));

  static Future<bool> existsStandaloneRule(BlockRuleCompanion rule) {
    final table = appDb.blockRule;
    // The candidate is already validated. Any sibling, even one for another
    // target or with a bad code, prevents this row from standing on its own.
    final sibling = appDb.alias(table, 'sibling');
    final siblings = appDb.selectOnly(sibling)
      ..addColumns([sibling.id])
      ..where(sibling.groupId.equalsExp(table.groupId) & sibling.id.equalsExp(table.id).not());
    return _exists(table.target.equals(rule.target.value) &
        table.attribute.equals(rule.attribute.value) &
        table.pattern.equals(rule.pattern.value) &
        table.expression.equals(rule.expression.value) &
        table.groupId.equals('').not() &
        notExistsQuery(siblings));
  }

  static Future<bool> _exists(Expression<bool> condition) async {
    final query = appDb.selectOnly(appDb.blockRule)
      ..addColumns([appDb.blockRule.id])
      ..where(condition)
      ..limit(1);
    return await query.getSingleOrNull() != null;
  }
}
