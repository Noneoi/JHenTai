import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

TagQueries useTestTagLibrary() {
  final previousDb = appDb;
  final previousConfig = localConfigService;
  final previousPreferences = preferenceSetting;
  final previousTranslation = tagTranslationService;
  final previousLog = log;
  final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  log = _SilentLog();
  final queries = TagQueries();
  final db = appDb = AppDb.forTesting(NativeDatabase.memory().interceptWith(queries));
  localConfigService = LocalConfigService(db);
  preferenceSetting = PreferenceSetting()..enableTagZHTranslation.value = true;
  tagTranslationService = TagTranslationService()..loadingState.value = LoadingState.success;
  addTearDown(() async {
    await db.close();
    appDb = previousDb;
    localConfigService = previousConfig;
    preferenceSetting = previousPreferences;
    tagTranslationService = previousTranslation;
    log = previousLog;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
  });
  return queries;
}

class TagQueries extends QueryInterceptor {
  final arguments = <List<Object?>>[];
  Future<void> Function()? onTagRead;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    final result = await executor.runSelect(statement, args);
    if (statement.contains('FROM "tag"')) {
      arguments.add(args);
      await onTagRead?.call();
    }
    return result;
  }
}

class _SilentLog extends LogService {
  @override
  void info(Object message, [bool withStack = false]) {}

  @override
  void error(Object message, [Object? error, StackTrace? stackTrace]) {}
}
