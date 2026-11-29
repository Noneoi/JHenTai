import 'dart:async';

import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/gallery_read_progress.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';

ReadProgressService readProgressService = ReadProgressService();

class ReadProgressService extends GetxController with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String readProgressUpdateId = 'readProgress';

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([localConfigService]);

  /// Cache for read progress: gid -> readIndex
  final Map<String, int> _progressCache = {};
  StreamSubscription<Map<String, String?>>? _configChanges;
  int _cacheRevision = 0;

  Stream<Map<String, String?>> get changes => localConfigService.readIndexChanges;

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);
    _configChanges = changes.listen(_applyChanges);
  }

  @override
  Future<void> doAfterBeanReady() async {}

  @override
  void onClose() {
    unawaited(_configChanges?.cancel());
    _configChanges = null;
    super.onClose();
  }

  void _applyChanges(Map<String, String?> changes) {
    _cacheRevision++;
    for (final MapEntry(key: key, value: value) in changes.entries) {
      if (value == null) {
        _progressCache.remove(key);
      } else if (_progressCache.containsKey(key)) {
        _progressCache[key] = int.tryParse(value) ?? 0;
      }
    }
    updateSafely([for (final key in changes.keys) '$readProgressUpdateId::$key']);
  }

  /// Get read progress for a gallery with cache
  Future<int> getReadProgress(int gid) async {
    final key = gid.toString();
    final cached = _progressCache[key];
    if (cached != null) {
      return cached;
    }

    final revision = _cacheRevision;
    final data = await localConfigService.read(
      configKey: ConfigEnum.readIndexRecord,
      subConfigKey: key,
    );

    final progress = int.tryParse(data ?? '') ?? 0;
    if (revision == _cacheRevision) {
      _progressCache[key] = progress;
    }
    return progress;
  }

  /// Read stored rows afresh, independently of the resume cache used by other callers.
  Future<Map<int, GalleryReadProgress>> getGalleryReadProgress(Map<int, int> pageCounts, {AppDb? db}) async {
    final keys = {for (final gid in pageCounts.keys) gid: gid.toString()};
    final values = await localConfigService.readValues(db ?? appDb, ConfigEnum.readIndexRecord, keys.values);
    return {
      for (final MapEntry(key: gid, value: pageCount) in pageCounts.entries) gid: classifyGalleryReadProgress(values[keys[gid]], pageCount),
    };
  }

  /// Delete read progress for a gallery and notify listeners
  Future<void> deleteReadProgress(String recordKey) async {
    await localConfigService.delete(
      configKey: ConfigEnum.readIndexRecord,
      subConfigKey: recordKey,
    );
    if (_configChanges == null) {
      _applyChanges({recordKey: null});
    }
  }

  /// Update read progress and notify listeners
  Future<void> updateReadProgress(String recordKey, int index) async {
    final value = index.toString();
    await localConfigService.write(
      configKey: ConfigEnum.readIndexRecord,
      subConfigKey: recordKey,
      value: value,
    );
    if (_configChanges == null) {
      _applyChanges({recordKey: value});
    }
  }
}
