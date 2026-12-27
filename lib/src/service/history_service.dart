import 'dart:convert';

import 'package:intl/intl.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'isolate_service.dart';
import 'jh_service.dart';
import 'log.dart';

HistoryService historyService = HistoryService();

class HistoryService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String historyUpdateId = 'historyUpdateId';

  static const int pageSize = 100;
  static const int backupLimit = 10000;
  static final _minute = DateFormat('yyyy-MM-dd HH:mm', 'en_US');
  static final _timestamp = RegExp(r'^(\d{4}-\d\d-\d\d[ T]\d\d:\d\d)(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d)?$');

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  Future<int> getPageCount() async {
    int totalCount = await GalleryHistoryDao.selectTotalCount();
    return totalCount == 0 ? 0 : (totalCount - 1) ~/ pageSize + 1;
  }

  Future<List<GalleryHistoryModel>> getByPageIndex(int pageIndex) async {
    final rows = await GalleryHistoryDao.selectByPageIndex(pageIndex, pageSize);
    return rows.map(_decode).nonNulls.toList();
  }

  static GalleryHistoryModel? _decode(GalleryHistoryV2Data row, {bool strict = false}) {
    try {
      final body = jsonDecode(row.jsonBody);
      if (body is! Map<String, dynamic>) {
        return null;
      }
      // Never overwrite a good row with damaged tags. Local reads can still show the gallery.
      final tags = body['tags'];
      if (tags is! List || tags.any(_invalidTag)) {
        if (strict) {
          return null;
        }
        body['tags'] = tags is List ? tags.where((tag) => !_invalidTag(tag)).toList() : [];
      }
      final model = GalleryHistoryModel.fromJson(body);
      if (model.galleryUrl.gid != row.gid || !model.rating.isFinite || model.pageCount < 0) {
        return null;
      }
      if (!_validTime(row.lastReadTime) || !_validTime(model.publishTime)) {
        return null;
      }
      // The card expects a space separator. Keep the stored JSON unchanged.
      model.publishTime = model.publishTime.replaceFirst('T', ' ');
      return model;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  // Old history contains minute, second and fractional-second timestamps.
  // Parsing the minute strictly in UTC avoids date rollover and local DST gaps.
  static bool _validTime(String value) {
    final match = _timestamp.firstMatch(value);
    return match != null && _minute.tryParseStrict(match[1]!.replaceFirst('T', ' '), true) != null;
  }

  static bool _invalidTag(Object? tag) {
    if (tag is! String) {
      return true;
    }
    final separator = tag.indexOf(':');
    return separator <= 0 || tag.substring(0, separator).trim().isEmpty || tag.substring(separator + 1).trim().isEmpty;
  }

  Future<List<GalleryHistoryV2Data>> getLatest10000RawHistory() async {
    return appDb.managers.galleryHistoryV2.orderBy((o) => o.lastReadTime.desc() & o.gid.desc()).limit(backupLimit).get();
  }

  Future<void> record(GalleryHistoryModel gallery) async {
    log.trace('Record history: ${gallery.galleryUrl.gid}');

    try {
      await GalleryHistoryDao.replaceHistory(
        GalleryHistoryV2Data(
          gid: gallery.galleryUrl.gid,
          jsonBody: jsonEncode(gallery),
          lastReadTime: DateTime.now().toString(),
        ),
      );
    } on Exception catch (e) {
      log.error('Record history failed!', e);
    }
  }

  Future<void> batchRecord(List<GalleryHistoryV2Data> galleries) async {
    final write = await prepareBatchRecord(galleries);
    await write();
  }

  Future<Future<void> Function()> prepareBatchRecord(List<GalleryHistoryV2Data> galleries) async {
    // Validate a stable snapshot off the UI isolate before taking the write lock.
    final rows = galleries.toList(growable: false);
    await validateBackup(rows);
    return () async {
      if (rows.isNotEmpty) {
        await GalleryHistoryDao.importHistory(rows);
      }
    };
  }

  Future<void> validateBackup(List<GalleryHistoryV2Data> rows) async {
    if (rows.isNotEmpty && !await isolateService.run(_validBackup, rows)) {
      throw const FormatException('Invalid gallery history entry');
    }
  }

  static bool _validBackup(List<GalleryHistoryV2Data> rows) => rows.every((row) => _decode(row, strict: true) != null);

  Future<bool> delete(int gid) async {
    log.info('Delete history: $gid');

    return await GalleryHistoryDao.deleteHistory(gid) > 0;
  }

  Future<bool> deleteAll() async {
    log.info('Delete all historys');
    return await GalleryHistoryDao.deleteAllHistory() > 0;
  }
}
