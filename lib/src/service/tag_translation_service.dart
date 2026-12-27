import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/tag_count_dao.dart';
import 'package:jhentai/src/database/dao/tag_dao.dart';
import 'package:jhentai/src/enum/eh_namespace.dart';
import 'package:jhentai/src/enum/loading_state.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:path/path.dart';
import 'package:retry/retry.dart';

import '../database/database.dart';
import '../enum/config_enum.dart';
import '../model/gallery_tag.dart';
import '../model/search_tag.dart';
import 'jh_service.dart';
import 'log.dart';

export '../database/dao/tag_dao.dart' show TagLibraryPage;

typedef TagAutoCompletionMatch = ({
  String searchText,
  int matchStart,
  int matchEnd,
  TagData tagData,
  String? operator,
  ({int start, int end})? namespaceMatch,
  ({int start, int end})? translatedNamespaceMatch,
  ({int start, int end})? keyMatch,
  ({int start, int end})? tagNameMatch,
  double score,
});

TagTranslationService tagTranslationService = TagTranslationService();

class TagTranslationService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  final String downloadUrl = 'https://fastly.jsdelivr.net/gh/EhTagTranslation/DatabaseReleases/db.html.json';
  late final String savePath;

  Rx<LoadingState> loadingState = LoadingState.idle.obs;
  RxnString timeStamp = RxnString(null);
  RxString downloadProgress = RxString('0 MB');

  bool get isReady => preferenceSetting.enableTagZHTranslation.isTrue && (loadingState.value == LoadingState.success || timeStamp.value != null);

  Completer<bool>? _installation;

  /// Only wait for the local transaction. A rollback completes with false.
  Future<bool>? get pendingInstallation => _installation?.future;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..add(localConfigService);

  @override
  Future<void> doInitBean() async {
    savePath = join(pathService.getVisibleDir().path, 'tag_translation.json');

    localConfigService
        .read(configKey: ConfigEnum.tagTranslationServiceLoadingState)
        .then((value) => loadingState.value = LoadingState.values[value != null ? int.parse(value) : 0]);

    localConfigService.read(configKey: ConfigEnum.tagTranslationServiceTimestamp).then((value) => timeStamp.value = value);
  }

  @override
  Future<void> doAfterBeanReady() async {
    if (isReady) {
      await fetchDataFromGithub();
    }
  }

  Future<void> fetchDataFromGithub() async {
    if (preferenceSetting.enableTagZHTranslation.isFalse) {
      return;
    }
    if (loadingState.value == LoadingState.loading) {
      return;
    }

    log.info('Fetch tag translation data from github');

    loadingState.value = LoadingState.loading;
    downloadProgress.value = '0 MB';

    /// download translation metadata
    try {
      await retry(
        () => ehRequest.download(
          url: downloadUrl,
          path: savePath,
          receiveTimeout: 10 * 60 * 1000,
          onReceiveProgress: (count, total) => downloadProgress.value = (count / 1024 / 1024).toStringAsFixed(2) + ' MB',
        ),
        maxAttempts: 5,
        onRetry: (error) => log.warning('Download tag translation data failed, retry.'),
      );
      await _installDownloadedTags();
      try {
        await io.File(savePath).delete();
      } on io.FileSystemException catch (error, stack) {
        log.error('Could not remove the downloaded tag file', error, stack);
      }
      loadingState.value = LoadingState.success;
    } catch (error, stack) {
      loadingState.value = LoadingState.error;
      log.error('Update tag translation data failed', error is DioException ? error.errorMsg : error, stack);
      try {
        await localConfigService.write(configKey: ConfigEnum.tagTranslationServiceLoadingState, value: LoadingState.error.index.toString());
      } catch (error, stack) {
        log.error('Could not save the tag library error state', error, stack);
      }
    }
  }

  Future<void> _installDownloadedTags() async {
    log.info('Tag translation data downloaded');

    /// format
    String json = io.File(savePath).readAsStringSync();
    Map dataMap = jsonDecode(json);
    Map head = dataMap['head'] as Map;
    Map committer = head['committer'] as Map;
    String newTimeStamp = committer['when'] as String;
    List dataList = dataMap['data'] as List;

    if (newTimeStamp == timeStamp.value) {
      log.info('Tag translation data is up to date, timestamp: $timeStamp');
      return;
    }

    List<TagData> tagList = [];
    for (final data in dataList) {
      String namespace = data['namespace'];
      Map tags = data['data'] as Map;
      tags.forEach((key, value) {
        String _key = key as String;
        String tagName = RegExp(r'.*>(.+)<.*').firstMatch((value['name']))!.group(1)!;
        String fullTagName = value['name'];
        String intro = value['intro'];
        String links = value['links'];
        tagList.add(TagData(
          namespace: namespace,
          key: _key,
          translatedNamespace: EHNamespace.findNameSpaceFromDescOrAbbr(namespace)?.chineseDesc,
          tagName: tagName,
          fullTagName: fullTagName,
          intro: intro,
          links: links,
        ));
      });
    }

    // Commit the version with its rows. A failed replacement leaves the
    // previous library available to searches and can be retried in settings.
    final previousVersion = timeStamp.value;
    final installation = _installation = Completer<bool>();
    var committed = false;
    try {
      timeStamp.value = null;
      await appDb.transaction(() async {
        await TagDao.deleteAllTags();
        for (final tag in tagList) {
          await TagDao.insertTag(tag);
        }
        await localConfigService.write(configKey: ConfigEnum.tagTranslationServiceTimestamp, value: newTimeStamp);
        await localConfigService.write(configKey: ConfigEnum.tagTranslationServiceLoadingState, value: LoadingState.success.index.toString());
      });
      committed = true;
    } finally {
      _installation = null;
      timeStamp.value = committed ? newTimeStamp : previousVersion;
      installation.complete(committed);
    }

    log.info('Update tag translation database success, timestamp: $timeStamp');
  }

  Future<void> translateTagsIfNeeded(Map<String, List<GalleryTag>> tags) => translateTagsInBatchIfNeeded([tags]);

  /// The outer namespace is authoritative, including when the site uses an
  /// alias on the tag itself. Keep each occurrence and its vote/color metadata.
  Future<void> translateTagsInBatchIfNeeded(Iterable<Map<String, List<GalleryTag>>> galleries) async {
    if (!isReady) {
      return;
    }
    final targets = <SearchTagIdentity, List<GalleryTag>>{};
    for (final groups in galleries) {
      for (final group in groups.entries) {
        for (final tag in group.value) {
          final identity = (namespace: group.key, key: tag.tagData.key);
          (targets[identity] ??= []).add(tag);
        }
      }
    }
    final translations = await findTagTranslations(targets.keys);
    for (final entry in targets.entries) {
      final translation = translations[entry.key];
      if (translation != null) {
        for (final tag in entry.value) {
          tag.tagData = translation;
        }
      }
    }
  }

  Future<List<TagData>> translateTagDatasIfNeeded(List<TagData> tags) async {
    if (!isReady) {
      return [];
    }

    final translations = await findTagTranslations(tags.map((tag) => tag.libraryIdentity));
    return [for (final tag in tags) translations[tag.libraryIdentity] ?? tag];
  }

  Future<TagData?> getTagTranslation(String namespace, String key) async {
    List<TagData> list = await TagDao.selectTagByNamespaceAndKey(namespace, key);
    return list.isNotEmpty ? list.first : null;
  }

  /// Use the exact library keys, independently of search aliases and display names.
  Future<Map<SearchTagIdentity, TagData>> findTagTranslations(Iterable<SearchTagIdentity> identities, {bool Function()? isCurrent}) async {
    if (!isReady) {
      return const {};
    }
    final database = appDb;
    final version = timeStamp.value;
    final keysByNamespace = <String, Set<String>>{};
    for (final identity in identities) {
      (keysByNamespace[identity.namespace] ??= {}).add(identity.key);
    }
    final translations = <SearchTagIdentity, TagData>{};
    for (final entry in keysByNamespace.entries) {
      for (final keys in entry.value.slices(500)) {
        final tags = await TagDao.selectTagsByNamespaceAndKeys(entry.key, keys);
        if (!isReady || !identical(database, appDb) || version != timeStamp.value || isCurrent?.call() == false) {
          return const {};
        }
        for (final tag in tags) {
          translations[tag.libraryIdentity] = tag;
        }
      }
    }
    return translations;
  }

  Future<List<String>> browseTagNamespaces() => TagDao.browseNamespaces();

  /// Reads the installed library even when displaying translated tags is disabled.
  /// Restart at the first page when the namespace, text or library changes.
  Future<TagLibraryPage> browseTagPage({
    required String namespace,
    String text = '',
    int pageSize = 50,
    String? afterKey,
  }) =>
      TagDao.browsePage(namespace: namespace, text: text, pageSize: pageSize, afterKey: afterKey);

  Future<List<TagAutoCompletionMatch>> searchTags(String searchText, {int? limit}) async {
    // - ~ before a term are search operators, the effective key is what follows them;
    // quoted content is treated literally so operator-like chars inside quotes are kept.
    // xy:"ab cd ef"    xy:"ab cd ef...       [-~]?(\S+?):"([^"]+)"?
    // "ab cd ef"       "ab cd ef...          [-~]?"([^"]+)"?
    // xy:ab                                  [-~]?(\S+?):(\S+)
    // abcd                                   [-~]?(\S+)
    List<RegExpMatch> matches =
        RegExp(r'[-~]?(\S+?):"([^"]+)"?|[-~]?"([^"]+)"?|[-~]?(\S+?):(\S+)|[-~]?(\S+)').allMatches(searchText).toList();
    if (matches.isEmpty) {
      return [];
    }

    List<TagAutoCompletionMatch> results = [];

    // A new operator starts a separate condition. Longer local matches must
    // not consume this boundary before suggestions are deduplicated.
    final lastOperator = matches.lastIndexWhere((match) => searchText.startsWith('-', match.start) || searchText.startsWith('~', match.start));
    final searchList = matches.skip(lastOperator < 0 ? 0 : lastOperator).map((match) {
      int matchStart = match.start;
      String? sNamespace = (match.group(1) ?? match.group(4))?.toLowerCase();
      // group 2/3 are quoted content; group 5/6 are the bare keys of the 3rd/4th alternatives
      String sKey = match.group(2) ?? match.group(3) ?? match.group(5) ?? match.group(6) ?? match.group(0)!;
      return (sNamespace: sNamespace, sKey: sKey.toLowerCase(), matchStart: matchStart);
    }).toList();
    final seen = searchList.length > 1 ? <SearchTagIdentity>{} : null;

    for (int i = 0; i < searchList.length; i++) {
      String searchTextMerged = searchList.sublist(i).map((e) => e.sNamespace != null ? '${e.sNamespace}:${e.sKey}' : e.sKey).join(' ');
      int colonIndex = searchTextMerged.indexOf(':');
      String? sNameSpaceMerged = colonIndex != -1 ? searchTextMerged.substring(0, colonIndex) : null;
      sNameSpaceMerged = EHNamespace.findNameSpaceFromDescOrAbbr(sNameSpaceMerged)?.desc ?? sNameSpaceMerged;
      String sKeyMerged = searchTextMerged.substring(colonIndex + 1);

      if (sKeyMerged.length <= 1 && GetUtils.hasMatch(sKeyMerged, r'^\w+$')) {
        continue;
      }

      final List<TagAutoCompletionMatch> matches;
      if (tagSearchOrderOptimizationService.isReady) {
        List<TagData> tagDatas =
            sNameSpaceMerged != null ? await TagDao.searchFullTags(sNameSpaceMerged, '%$sKeyMerged%') : await TagDao.searchTags('%$sKeyMerged%');
        matches = await _markTagDatasByFrequency(searchText, searchList[i].matchStart, sNameSpaceMerged, sKeyMerged, tagDatas);
      } else {
        List<TagData> tagDatas = sNameSpaceMerged != null
            ? await TagDao.searchFullTagsIncludeIntro(sNameSpaceMerged, '%$sKeyMerged%')
            : await TagDao.searchTagsIncludeIntro('%$sKeyMerged%');
        matches = await _markTagDatasByScore(searchText, searchList[i].matchStart, sNameSpaceMerged, sKeyMerged, tagDatas);
      }

      if (seen != null) {
        matches.removeWhere((match) => !seen.add(match.tagData.libraryIdentity));
      }
      // Swapping indices keeps nested record type checks out of the sort.
      // Keep the same input order and List.sort comparator, including ties.
      final order = List<int>.generate(matches.length, (i) => i)
        ..sort((a, b) => matches[b].score.compareTo(matches[a].score));
      final ranked = order.map((index) => matches[index]).toList();
      if (results.isEmpty) {
        results = ranked;
      } else {
        results.addAll(ranked);
      }
    }

    return limit == null ? results : results.take(limit).toList();
  }

  Future<List<TagAutoCompletionMatch>> _markTagDatasByFrequency(
      String searchText, int matchStart, String? sNamespace, String sKey, List<TagData> tagDatas) async {
    List<String> namespaceWithKeys = tagDatas.map((tag) => '${tag.namespace}:${tag.key}').toList();
    List<TagCountData> tagCountDatas = await TagCountDao.batchSelectTagCount(namespaceWithKeys);

    final tagCountsByKey = <String, int>{};
    // Walk backward so the first row wins if a key appears more than once.
    for (int i = tagCountDatas.length - 1; i >= 0; i--) {
      final tagCount = tagCountDatas[i];
      tagCountsByKey[tagCount.namespaceWithKey] = tagCount.count;
    }

    String firstChar = searchText[matchStart];
    String? operator = firstChar == '-' || firstChar == '~' ? firstChar : null;
    final lowerKey = sKey.toLowerCase();

    return tagDatas.asMap().entries.map((entry) {
      final index = entry.key;
      final tagData = entry.value;
      int keyIndex = tagData.key.indexOf(lowerKey);
      int tagNameIndex = tagData.tagName?.indexOf(lowerKey) ?? -1;
      return (
        searchText: searchText,
        matchStart: matchStart,
        matchEnd: searchText.length,
        tagData: tagData,
        operator: operator,
        score: (tagCountsByKey[namespaceWithKeys[index]] ?? 0).toDouble(),
        namespaceMatch: sNamespace != null ? (start: 0, end: tagData.namespace.length) : null,
        translatedNamespaceMatch: sNamespace != null && tagData.translatedNamespace != null ? (start: 0, end: tagData.translatedNamespace!.length) : null,
        keyMatch: keyIndex != -1 ? (start: keyIndex, end: keyIndex + sKey.length) : null,
        tagNameMatch: tagNameIndex != -1 ? (start: tagNameIndex, end: tagNameIndex + sKey.length) : null
      );
    }).toList();
  }

  /// https://github.com/EhTagTranslation/EhSyringe/blob/15a8ec2a8e52d8730099ec2193cf66bb0a2721ca/src/plugin/suggest.ts#L57
  Future<List<TagAutoCompletionMatch>> _markTagDatasByScore(
      String searchText, int matchStart, String? sNamespace, String sKey, List<TagData> tagDatas) async {
    const namespaceScoreMap = <EHNamespace, double>{
      EHNamespace.other: 10,
      EHNamespace.female: 9,
      EHNamespace.male: 8.5,
      EHNamespace.mixed: 8,
      EHNamespace.parody: 3.3,
      EHNamespace.character: 2.8,
      EHNamespace.artist: 2.5,
      EHNamespace.cosplayer: 2.4,
      EHNamespace.group: 2.2,
      EHNamespace.language: 2,
      EHNamespace.reclass: 1,
      EHNamespace.temp: 0.1,
      EHNamespace.rows: 0,
    };

    String firstChar = searchText[matchStart];
    String? operator = firstChar == '-' || firstChar == '~' ? firstChar : null;
    final lowerKey = sKey.toLowerCase();

    return tagDatas.map((tagData) {
      double score = 0;
      final namespaceScore = namespaceScoreMap[EHNamespace.findNameSpaceFromDescOrAbbr(tagData.namespace)] ?? 0;

      int keyIndex = tagData.key.indexOf(lowerKey);
      if (keyIndex != -1) {
        score += namespaceScore * (sKey.length + 1) / tagData.key.length * (keyIndex == 0 ? 2 : 1);
      }

      int tagNameIndex = tagData.tagName?.indexOf(sKey) ?? -1;
      if (tagNameIndex != -1) {
        score += namespaceScore * (sKey.length + 1) / tagData.tagName!.length * (tagNameIndex == 0 ? 2 : 1);
      }

      bool introContains = tagData.intro?.contains(lowerKey) ?? false;
      if (introContains) {
        score += namespaceScore * (sKey.length + 1) / tagData.intro!.length * 0.5;
      }

      return (
        searchText: searchText,
        matchStart: matchStart,
        matchEnd: searchText.length,
        tagData: tagData,
        operator: operator,
        score: score,
        namespaceMatch: sNamespace != null ? (start: 0, end: tagData.namespace.length) : null,
        translatedNamespaceMatch: sNamespace != null && tagData.translatedNamespace != null ? (start: 0, end: tagData.translatedNamespace!.length) : null,
        keyMatch: keyIndex != -1 ? (start: keyIndex, end: keyIndex + sKey.length) : null,
        tagNameMatch: tagNameIndex != -1 ? (start: tagNameIndex, end: tagNameIndex + sKey.length) : null,
      );
    }).toList();
  }
}
