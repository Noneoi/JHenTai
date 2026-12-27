import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../config/ui_config.dart';
import '../../database/database.dart';
import '../../mixin/update_global_gallery_status_logic_mixin.dart';
import '../../model/read_page_info.dart';
import '../../model/search_tag.dart';
import '../../routes/routes.dart';
import '../../service/archive_download_service.dart';
import '../../service/gallery_download/download_path_resolver.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../service/read_progress_service.dart';
import '../../setting/preference_setting.dart';
import '../../setting/read_setting.dart';
import '../../utils/process_util.dart';
import '../../utils/read_page_info_util.dart';
import '../../utils/route_util.dart';
import '../../widget/eh_alert_dialog.dart';
import '../../widget/eh_context_menu.dart';
import '../../widget/eh_download_dialog.dart';
import 'download_search_state.dart';

class DownloadSearchLogic extends GetxController with UpdateGlobalGalleryStatusLogicMixin {
  final DownloadSearchState state = DownloadSearchState();

  final String searchFieldId = 'searchFieldId';
  final String bodyId = 'bodyId';

  late final textEditingController = TextEditingController();
  late final searchFocusNode = FocusNode();
  late final scrollController = ScrollController();

  LoadingState loadingState = LoadingState.idle;
  Timer? _debounce;
  int _searchRequest = 0;
  int _readRequest = 0;
  AppDb? _resultsDatabase;
  Object? _archiveScope;
  Map<String, List<TagData>> _parsedTags = {};

  @override
  Future<void> onInit() async {
    super.onInit();
    try {
      final code = await localConfigService.read(configKey: ConfigEnum.downloadSearchPageType);
      if (!isClosed && code != null) {
        state.searchType = DownloadSearchConfigTypeEnum.fromCode(int.tryParse(code) ?? 1);
      }
    } catch (error, stack) {
      log.error('Could not load the download search mode', error, stack);
    } finally {
      state.searchTypeCompleter.complete();
    }
  }

  @override
  void onClose() {
    _cancelSearch();
    _readRequest++;
    _parsedTags = {};
    _resultsDatabase = null;
    state.galleries = [];
    state.archives = [];
    textEditingController.dispose();
    searchFocusNode.dispose();
    scrollController.dispose();
    super.onClose();
  }

  void _cancelSearch() {
    _searchRequest++;
    _debounce?.cancel();
  }

  void handleTapClearButton() {
    textEditingController.clear();
    handleSearchFieldChanged('');
  }

  void handleSearchFieldChanged(String value) {
    if (isClosed) {
      return;
    }
    // Invalidate immediately, including the quiet interval before the next search.
    _cancelSearch();
    if (value.trim().isEmpty) {
      _show(LoadingState.idle);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () => search(value));
  }

  void _show(LoadingState status, {List<GallerySearchVO>? galleries, List<ArchiveSearchVO>? archives}) {
    loadingState = status;
    state.galleries = galleries ?? [];
    state.archives = archives ?? [];
    _resultsDatabase = status == LoadingState.success ? appDb : null;
    _archiveScope = status == LoadingState.success ? archiveDownloadService.actionScope : null;
    if (status == LoadingState.idle) {
      _parsedTags = {};
    }
    updateSafely([bodyId]);
  }

  Future<void> search(String value, {bool retryOnChange = true}) async {
    if (isClosed) {
      return;
    }
    _cancelSearch();
    if (value.trim().isEmpty) {
      _show(LoadingState.idle);
      return;
    }
    final request = _searchRequest;
    final database = appDb;
    final library = tagTranslationService;
    final galleryQueue = galleryDownloadService;
    final archiveQueue = archiveDownloadService;
    bool current() => request == _searchRequest && !isClosed;
    bool sameLibrary() =>
        identical(database, appDb) &&
        identical(library, tagTranslationService) &&
        identical(galleryQueue, galleryDownloadService) &&
        identical(archiveQueue, archiveDownloadService);

    bool acceptResponse() {
      if (!current()) {
        return false;
      }
      if (!sameLibrary()) {
        _show(LoadingState.idle);
        return false;
      }
      return true;
    }

    _show(LoadingState.loading);

    try {
      if (!state.searchTypeCompleter.isCompleted) {
        await state.searchTypeCompleter.future;
        if (!acceptResponse()) {
          return;
        }
      }
      final bool Function(String) matches;
      final bool Function(TagData) matchesStoredTag;
      String? literal;
      if (state.searchType == DownloadSearchConfigTypeEnum.regex) {
        try {
          matches = RegExp(value).hasMatch;
          matchesStoredTag = (tag) => matches('${tag.namespace}:${tag.key}');
        } on FormatException {
          _show(LoadingState.success);
          return;
        }
      } else {
        matches = (text) => text.contains(value);
        // Raw tags can contain padding around the first colon. A substring
        // on either side must still be present even after normalization.
        final colon = value.indexOf(':');
        if (colon < 0) {
          literal = value;
          matchesStoredTag = (tag) => tag.key.contains(value) || tag.namespace.contains(value);
        } else {
          final prefix = value.substring(0, colon);
          final suffix = value.substring(colon + 1);
          literal = prefix.length > suffix.length ? prefix : suffix;
          // Only the key can contain further colons. A literal either spans
          // the separator or lies entirely inside the key.
          matchesStoredTag = (tag) => (tag.namespace.endsWith(prefix) && tag.key.startsWith(suffix)) || tag.key.contains(value);
        }
      }

      var parsed = <String, List<TagData>>{};
      var tagCount = 0;
      var translate = library.isReady || (library.pendingInstallation != null && preferenceSetting.enableTagZHTranslation.isTrue);
      Map<SearchTagIdentity, TagData> translations = const {};
      if (translate) {
        final sharedTags = <String, TagData>{};
        final sources = galleryQueue.galleries.map((g) => g.tags).followedBy(archiveQueue.archives.map((a) => a.tags));
        for (final raw in sources) {
          final tags = parsed[raw] ??= _parsedTags[raw] ?? tagDataString2TagDataList(raw, sharedTags: sharedTags);
          tagCount += tags.length;
        }
        _parsedTags = parsed;
        final identities = parsed.values.expand((tags) => tags).map((tag) => tag.libraryIdentity);
        if (identities.isNotEmpty) {
          // A discarded batch and a real miss can both be empty. Only publish
          // a lookup from one stable version, retrying a replacement once.
          Map<SearchTagIdentity, TagData>? stable;
          final attempts = retryOnChange ? 2 : 1;
          for (var attempt = 0; attempt < attempts && preferenceSetting.enableTagZHTranslation.isTrue; attempt++) {
            final installing = library.pendingInstallation;
            if (installing != null) {
              final committed = await installing;
              if (!acceptResponse()) {
                return;
              }
              if (!committed) {
                break;
              }
            }
            if (!library.isReady) {
              break;
            }
            final version = library.timeStamp.value;
            final result = await library.findTagTranslations(identities, isCurrent: () => current() && sameLibrary());
            if (!acceptResponse()) {
              return;
            }
            if (library.isReady && version == library.timeStamp.value) {
              stable = result;
              break;
            }
            retryOnChange = false;
          }
          if (stable != null) {
            translations = stable;
          } else if (preferenceSetting.enableTagZHTranslation.isFalse) {
            translate = false;
            parsed = {};
          } else {
            _show(LoadingState.error);
            return;
          }
        }
      }

      bool checkTag(TagData tag) {
        if (matchesStoredTag(tag)) {
          return true;
        }
        if (translations.isEmpty) {
          return false;
        }
        final translated = translations[tag.libraryIdentity];
        if (translated == null || translated.translatedNamespace == null || translated.tagName == null) {
          return false;
        }
        return matches('${translated.translatedNamespace}:${translated.tagName}');
      }

      // A distinct translation for every occurrence leaves nothing to reuse.
      final matchesTag = translations.isNotEmpty && translations.length < tagCount ? _memoizeTagMatches(checkTag) : checkTag;
      var tagsChanged = false;
      List<TagData>? matchingTags(String title, String? uploader, String raw) {
        final matchesHeader = matches(title) || (uploader != null && uploader.isNotEmpty && matches(uploader));
        var tags = translate ? parsed[raw] : null;
        if (tags == null && translate) {
          tagsChanged = true;
          return null;
        }
        if (translations.isEmpty && !matchesHeader && literal != null && !raw.contains(literal)) {
          return null;
        }
        tags ??= parsed[raw] ?? _parsedTags[raw] ?? tagDataString2TagDataList(raw);
        if (matchesHeader || tags.any(matchesTag)) {
          // Without translations only retain the rows needed for display.
          if (!translate) {
            parsed[raw] = tags;
          }
          return translations.isEmpty ? tags : [for (final tag in tags) translations[tag.libraryIdentity] ?? tag];
        }
        return null;
      }

      // The download queues can change during a lookup. Resolve the current
      // tasks in display order and only build result rows for matches.
      final galleries = [
        for (final gallery in galleryQueue.galleries)
          if (identical(galleryQueue.galleryDownloadInfos[gallery.gid], gallery))
            if (matchingTags(gallery.title, gallery.uploader, gallery.tags) case final tags?) GallerySearchVO(gallery, tags),
      ];
      final archives = [
        for (final archive in archiveQueue.archives)
          if (matchingTags(archive.title, archive.uploader, archive.tags) case final tags?)
            ArchiveSearchVO(archive, archiveQueue.archiveDownloadInfos[archive.gid], tags),
      ];
      if (tagsChanged) {
        // A queue refresh can introduce new keys during the lookup. Share the
        // retry limit with library replacements so constant changes can settle.
        if (retryOnChange) {
          _debounce = Timer(const Duration(milliseconds: 300), () {
            if (acceptResponse()) {
              unawaited(search(value, retryOnChange: false));
            }
          });
        } else {
          _show(LoadingState.error);
        }
        return;
      }
      _parsedTags = parsed;
      _show(LoadingState.success, galleries: galleries, archives: archives);
    } catch (error, stack) {
      if (current()) {
        _show(sameLibrary() ? LoadingState.error : LoadingState.idle);
        log.error('Download search failed', error, stack);
      }
    }
  }

  // Only this query and its stable lookup can share a result. A later edit
  // must see new translations and misses even if the timestamp is unchanged.
  static bool Function(TagData) _memoizeTagMatches(bool Function(TagData) checkTag) {
    final matches = Map<TagData, bool>.identity();
    return (tag) {
      final previous = matches[tag];
      if (previous != null) {
        return previous;
      }
      final result = checkTag(tag);
      if (matches.length < sharedDownloadTagLimit) {
        matches[tag] = result;
      }
      return result;
    };
  }

  Future<void> toggleSearchType() async {
    _cancelSearch();
    if (!state.searchTypeCompleter.isCompleted) {
      await state.searchTypeCompleter.future;
    }
    if (isClosed) {
      return;
    }
    state.searchType = state.searchType == DownloadSearchConfigTypeEnum.simple ? DownloadSearchConfigTypeEnum.regex : DownloadSearchConfigTypeEnum.simple;
    updateSafely([searchFieldId]);
    unawaited(search(textEditingController.text));
    try {
      await localConfigService.write(configKey: ConfigEnum.downloadSearchPageType, value: state.searchType.code.toString());
    } catch (error, stack) {
      log.error('Could not save the download search mode', error, stack);
    }
  }

  bool _currentGallery(GallerySearchVO row) =>
      !isClosed &&
      identical(_resultsDatabase, appDb) &&
      identical(galleryDownloadService.galleryDownloadInfos[row.gid], row.download) &&
      state.galleries.contains(row);

  ArchiveDownloadedData? _currentArchive(ArchiveSearchVO row) {
    if (isClosed || _archiveScope != archiveDownloadService.actionScope || !state.archives.contains(row)) {
      return null;
    }
    return archiveDownloadService.currentArchive(row.download, row.task);
  }

  Future<void> goToGalleryReadPage(GallerySearchVO row, ModalRoute<dynamic>? source) {
    final search = _searchRequest;
    return _readDownload(
      source,
      row.gid,
      isCurrent: () => search == _searchRequest && _currentGallery(row),
      externalPath: () => DownloadPathResolver.computeGalleryDownloadAbsolutePath(row.download.toGalleryDownloadedData()),
      // Defer the fresh Mac progress lookup until the prepared pages have an owner.
      build: (index) => buildDownloadedGalleryReadPageInfo(row.download, initialIndex: index ?? 0),
      download: row.download,
    );
  }

  Future<void> goToArchiveReadPage(ArchiveSearchVO row, ModalRoute<dynamic>? source) => _readDownload(
        source,
        row.gid,
        isCurrent: () => _currentArchive(row) != null && row.task?.archiveStatus == ArchiveStatus.completed,
        externalPath: () => archiveDownloadService.computeArchiveUnpackingPath(_currentArchive(row)!),
        build: (index) => buildArchiveReadPageInfo(_currentArchive(row)!, initialIndex: index),
      );

  Future<void> _readDownload(
    ModalRoute<dynamic>? source,
    int gid, {
    required bool Function() isCurrent,
    required String Function() externalPath,
    required Future<ReadPageInfo> Function(int?) build,
    GalleryDownloadInfo? download,
  }) async {
    final request = ++_readRequest;
    if (source == null || !isRouteVisible(source) || !isCurrent()) {
      return;
    }

    if (readSetting.useThirdPartyViewer.isTrue && readSetting.thirdPartyViewerPath.value != null) {
      openThirdPartyViewer(externalPath());
      return;
    }

    bool active() => request == _readRequest && isRouteVisible(source) && isCurrent();
    final stopWatching = RouteDepartureObserver.watch(source, () => _readRequest++);
    const owner = 'DownloadSearchLogic';
    // A prior explicit read may be handing off a resident list. Cancelling
    // this open must only evict the snapshot that it prepared.
    final existing = download != null && !download.imagesRetained ? download.images : null;
    GalleryDownloadInfo? retained;
    var pushed = false;
    try {
      int? initialIndex;
      if (download == null || !GetPlatform.isMacOS || download.downloadProgress.downloadStatus != DownloadStatus.downloaded) {
        final raw = await localConfigService.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: gid.toString());
        if (!active()) {
          return;
        }
        initialIndex = int.tryParse(raw ?? '') ?? 0;
      }
      final info = await build(initialIndex);
      if (download != null) {
        // prepareForReader already refreshed the pages. Retaining before that
        // refresh would load the whole gallery twice on a cold open.
        if (download.images != null) {
          retained = download;
          await download.retainImages(owner: owner);
        }
        if (!active()) {
          return;
        }
        if (initialIndex == null) {
          final int index;
          if (UIConfig.isMacOS && download.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
            final progress = await readProgressService.getGalleryReadProgress({gid: download.pageCount});
            index = progress[gid]?.pageIndex ?? 0;
          } else {
            index = await readProgressService.getReadProgress(gid);
          }
          if (!active()) {
            return;
          }
          info.initialIndex = info.currentImageIndex = index;
        }
      }
      final closing = FullScreenPageObserver.readerClosed;
      if (closing != null) {
        await closing;
      }
      if (active()) {
        pushed = toRoute(Routes.read, arguments: info) != null;
      }
    } finally {
      stopWatching();
      if (retained case final gallery?) {
        // The reader takes its own retain in onInit on the first route frame.
        if (pushed) {
          WidgetsBinding.instance.addPostFrameCallback((_) => gallery.releaseImages(owner: owner));
        } else {
          gallery.releaseImages(owner: owner, evictIfComplete: existing == null || !identical(existing, gallery.images));
        }
      }
    }
  }

  void onLongPressGallery(BuildContext context, GallerySearchVO gallery, {Offset? position}) {
    showEHContextMenu(
      context,
      position: position,
      actions: [
        EHContextMenuAction(
          text: 'changeGroup'.tr,
          onTap: () => handleChangeGalleryGroup(gallery),
        ),
        EHContextMenuAction(
          text: 'deleteTaskAndImages'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => handleRemoveGallery(gallery, context),
        ),
      ],
    );
  }

  void onLongPressArchive(BuildContext context, ArchiveSearchVO archive, {Offset? position}) {
    showEHContextMenu(
      context,
      position: position,
      actions: [
        EHContextMenuAction(
          text: 'changeGroup'.tr,
          onTap: () => handleChangeArchiveGroup(archive),
        ),
        EHContextMenuAction(
          text: 'delete'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => handleRemoveArchive(archive),
        ),
      ],
    );
  }

  Future<String?> _chooseGroup(String group, List<String> candidates) async {
    final result = await Get.dialog<({String group, bool downloadOriginalImage})>(
      EHDownloadDialog(title: 'changeGroup'.tr, currentGroup: group, candidates: candidates),
    );
    return result?.group == group ? null : result?.group;
  }

  Future<void> handleChangeGalleryGroup(GallerySearchVO gallery) async {
    if (!_currentGallery(gallery)) {
      return;
    }
    final group = await _chooseGroup(gallery.download.group, galleryDownloadService.allGroups);
    if (group != null && _currentGallery(gallery)) {
      await galleryDownloadService.updateGroup(gallery.download, group);
      updateSafely([bodyId]);
    }
  }

  Future<void> handleRemoveGallery(GallerySearchVO gallery, BuildContext context) async {
    if (!_currentGallery(gallery)) {
      return;
    }
    if (galleryDownloadService.isUpdatingDependent(gallery.gid)) {
      final result = await showDialog<bool>(
        context: context,
        builder: (_) => EHDialog(title: '${'delete'.tr}?', content: 'deleteUpdatingDependentHint'.tr),
      );
      if (result != true) {
        return;
      }
    } else if (!await _confirmRemoval()) {
      return;
    }

    if (!_currentGallery(gallery)) {
      return;
    }
    await galleryDownloadService.deleteGallery(gallery.download);
    if (!identical(galleryDownloadService.galleryDownloadInfos[gallery.gid], gallery.download)) {
      state.galleries = state.galleries.where((row) => !identical(row.download, gallery.download)).toList();
      updateSafely([bodyId]);
      updateGalleryDownloadBadges();
    }
  }

  Future<void> handleChangeArchiveGroup(ArchiveSearchVO archive) async {
    if (_currentArchive(archive) == null) {
      return;
    }
    final group = await _chooseGroup(archive.task!.group, archiveDownloadService.allGroups);
    if (group != null && _currentArchive(archive) != null) {
      await archiveDownloadService.updateArchiveGroup(archive.gid, group);
      updateSafely([bodyId]);
    }
  }

  Future<bool> _confirmRemoval() async =>
      preferenceSetting.confirmDestructiveActions.isFalse || await Get.dialog<bool>(EHDialog(title: '${'delete'.tr}?')) == true;

  Future<void> handleRemoveArchive(ArchiveSearchVO archive) async {
    final displayed = _currentArchive(archive);
    if (displayed == null) {
      return;
    }
    final remove = archiveDownloadService.prepareArchiveDeletion(archive.gid, displayed: displayed);
    if (!await _confirmRemoval() || _currentArchive(archive) == null) {
      return;
    }
    await remove();
    if (!identical(archiveDownloadService.archiveDownloadInfos[archive.gid], archive.task)) {
      state.archives = state.archives.where((row) => !identical(row.task, archive.task)).toList();
      updateSafely([bodyId]);
      updateGalleryDownloadBadges();
    }
  }
}
