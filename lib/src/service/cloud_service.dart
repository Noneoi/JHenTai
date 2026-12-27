import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/config.dart';
import 'package:jhentai/src/network/jh_request.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/utils/jh_spider_parser.dart';

import '../database/database.dart';
import 'history_service.dart';
import 'jh_service.dart';
import 'local_block_rule_service.dart';

CloudConfigService cloudConfigService = CloudConfigService();

class InvalidBackupData extends FormatException {
  final CloudConfigTypeEnum type;

  InvalidBackupData(this.type) : super('Invalid ${type.name} data');
}

class PartialConfigImport implements Exception {
  final List<CloudConfigTypeEnum> completed;
  final CloudConfigTypeEnum failed;
  final Object cause;

  PartialConfigImport(this.completed, this.failed, this.cause);
}

typedef _ApplyConfig = Future<void> Function();

class CloudConfigService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static Map<CloudConfigTypeEnum, String> configTypeVersionMap = {
    CloudConfigTypeEnum.readIndexRecord: '1.0.0',
    CloudConfigTypeEnum.quickSearch: '1.0.0',
    CloudConfigTypeEnum.searchHistory: '1.0.0',
    CloudConfigTypeEnum.blockRules: '1.0.0',
    CloudConfigTypeEnum.history: '1.0.0',
  };

  static const int localConfigId = -1;
  static const String localConfigCode = 'local';
  static const String configFileName = 'JHenTaiConfig';

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> importFile(String contents) async {
    final configs = await _decodeList(contents, CloudConfig.fromJson);
    if (configs.isEmpty) {
      throw const FormatException('Empty backup');
    }

    // Complete all format checks before the first write. Each service still
    // owns its transaction and publishes changes after that transaction commits.
    final writes = <_ApplyConfig>[];
    for (final config in configs) {
      if (config.version != configTypeVersionMap[config.type]) {
        throw InvalidBackupData(config.type);
      }
      if (configs.length > 1 || config.type == CloudConfigTypeEnum.searchHistory) {
        _validateSearchSnapshot(config);
      }
      writes.add(await _prepareImport(config, fromFile: true));
    }
    for (final (index, write) in writes.indexed) {
      try {
        await write();
      } catch (error) {
        if (index == 0) {
          rethrow;
        }
        throw PartialConfigImport([for (final config in configs.take(index)) config.type], configs[index].type, error);
      }
    }
  }

  Future<void> importConfig(CloudConfig config) async {
    final write = await _prepareImport(config, fromFile: false);
    await write();
  }

  Future<_ApplyConfig> _prepareImport(CloudConfig config, {required bool fromFile}) async {
    try {
      switch (config.type) {
        case CloudConfigTypeEnum.readIndexRecord:
          final records = await _decodeList(config.config, LocalConfig.fromJson);
          // Older cloud responses can include unrelated local keys. Never restore them.
          final progress = records.where((row) => row.configKey == ConfigEnum.readIndexRecord).toList();
          if (fromFile && records.length != progress.length) {
            throw const FormatException('Unexpected key in read progress');
          }
          _validateProgress(progress);
          return () => localConfigService.batchWrite([
                for (final row in progress)
                  LocalConfigCompanion(
                    configKey: Value(row.configKey.key),
                    subConfigKey: Value(row.subConfigKey),
                    value: Value(row.value),
                    utime: Value(row.utime),
                  ),
              ]);
        case CloudConfigTypeEnum.quickSearch:
          return () => quickSearchService.applyQuickSearchSnapshot(config.config);
        case CloudConfigTypeEnum.searchHistory:
          return () => searchHistoryService.importHistories(config.config);
        case CloudConfigTypeEnum.blockRules:
          return localBlockRuleService.prepareBlockRuleImport(await _decodeList(config.config, LocalBlockRule.fromJson));
        case CloudConfigTypeEnum.history:
          return await historyService.prepareBatchRecord(await _decodeList(config.config, GalleryHistoryV2Data.fromJson));
      }
    } on FormatException {
      throw InvalidBackupData(config.type);
    }
  }

  static Future<List<T>> _decodeList<T>(String contents, T Function(Map<String, dynamic>) decode) async {
    final data = await isolateService.jsonDecodeAsync(contents);
    if (data is! List) {
      throw const FormatException('Expected a list in backup');
    }
    try {
      return [for (final item in data) decode(item)];
    } catch (_) {
      throw const FormatException('Invalid backup entry');
    }
  }

  static void _validateProgress(List<LocalConfig> records) {
    for (final row in records) {
      if (row.subConfigKey.isEmpty || (int.tryParse(row.value, radix: 10) ?? -1) < 0) {
        throw const FormatException('Invalid read progress');
      }
    }
  }

  // A standalone quick search import validates its snapshot in the storage edit.
  // For a mixed file or export, check it without publishing to the live service.
  static void _validateSearchSnapshot(CloudConfig config) {
    try {
      if (config.type == CloudConfigTypeEnum.quickSearch) {
        QuickSearchService().applyBeanConfig(config.config);
      } else if (config.type == CloudConfigTypeEnum.searchHistory) {
        final items = jsonDecode(config.config);
        if (items is! List || items.any((item) => item is! String)) {
          throw const FormatException('Invalid search history');
        }
      }
    } on FormatException {
      throw InvalidBackupData(config.type);
    }
  }

  Future<List<CloudConfig>> _collect(Iterable<CloudConfigTypeEnum> types) async {
    final configs = <CloudConfig>[];
    for (final type in types) {
      try {
        final config = await getLocalConfig(type);
        if (config != null) {
          _validateSearchSnapshot(config);
          configs.add(config);
        }
      } on FormatException {
        throw InvalidBackupData(type);
      }
    }
    return configs;
  }

  Future<String?> exportFile(Iterable<CloudConfigTypeEnum> types) async {
    final configs = await _collect(types);
    // An empty history or rule list restores nothing. An explicit empty search
    // snapshot, on the other hand, can clear a previous selection.
    if (configs.every((config) => (config.type == CloudConfigTypeEnum.history || config.type == CloudConfigTypeEnum.blockRules) && config.config == '[]')) {
      return null;
    }
    return isolateService.jsonEncodeAsync(configs);
  }

  /// Null means none of the selected types have local data to upload.
  Future<bool?> uploadLocalConfigs(Iterable<CloudConfigTypeEnum> types) async {
    final configs = await _collect(types);
    if (configs.isEmpty) {
      return null;
    }
    return jhRequest.requestBatchUploadConfig(
      configs: [for (final local in configs) (type: local.type.code, version: local.version, config: local.config)],
      parser: JHResponseParser.api2Success,
    );
  }

  Future<CloudConfig?> getLocalConfig(CloudConfigTypeEnum type) async {
    String configValue;
    switch (type) {
      case CloudConfigTypeEnum.readIndexRecord:
        List<LocalConfig> readIndexRecords = await localConfigService.readWithAllSubKeys(configKey: ConfigEnum.readIndexRecord);
        if (readIndexRecords.isEmpty) {
          return null;
        }
        _validateProgress(readIndexRecords);
        configValue = await isolateService.jsonEncodeAsync(readIndexRecords);
        break;
      case CloudConfigTypeEnum.quickSearch:
        String? quickSearches = await localConfigService.read(configKey: ConfigEnum.quickSearch);
        if (quickSearches == null) {
          return null;
        }
        configValue = quickSearches;
        break;
      case CloudConfigTypeEnum.searchHistory:
        String? searchHistories = await localConfigService.read(configKey: ConfigEnum.searchHistory);
        if (searchHistories == null) {
          return null;
        }
        configValue = searchHistories;
        break;
      case CloudConfigTypeEnum.blockRules:
        List<LocalBlockRule> blockRules = await localBlockRuleService.getBlockRulesForBackup();
        configValue = await isolateService.jsonEncodeAsync(blockRules);
        break;
      case CloudConfigTypeEnum.history:
        List<GalleryHistoryV2Data> histories = await historyService.getLatest10000RawHistory();
        await historyService.validateBackup(histories);
        configValue = await isolateService.jsonEncodeAsync(histories);
        break;
    }

    return CloudConfig(
      id: localConfigId,
      shareCode: localConfigCode,
      identificationCode: localConfigCode,
      type: type,
      version: CloudConfigService.configTypeVersionMap[type]!,
      config: configValue,
      ctime: DateTime.now(),
    );
  }
}
