part of 'gallery_download_service.dart';

/// The gallery as it appeared in the loaded list when the user selected it.
class GalleryDownloadCandidate {
  final GalleryUrl galleryUrl;
  final _GalleryDownloadFields _fields;
  final bool _blockedByLocalRules;

  GalleryDownloadCandidate.snapshot(Gallery gallery)
      : galleryUrl = gallery.galleryUrl,
        _fields = _GalleryDownloadFields(
          title: gallery.title,
          category: gallery.category,
          pageCount: gallery.pageCount,
          publishTime: gallery.publishTime,
          uploader: gallery.uploader,
          language: gallery.language,
          rating: gallery.rating,
          tags: List.unmodifiable(gallery.tags.values.flattened.map((tag) => tag.tagData)),
        ),
        _blockedByLocalRules = gallery.blockedByLocalRules;

  int get gid => galleryUrl.gid;
  String get title => _fields.title;
}

enum GallerySelectionEnqueueStatus { queued, alreadyExists, duplicate, failed, notSubmitted }

enum GallerySelectionEnqueueFailure { invalidSelection, metadataUnavailable, queueWriteFailed }

class GallerySelectionEnqueueItem {
  final GalleryDownloadCandidate gallery;
  final GallerySelectionEnqueueStatus status;
  final GallerySelectionEnqueueFailure? failure;
  final GalleryDownloadTaskIdentity? task;

  const GallerySelectionEnqueueItem._(this.gallery, this.status, {this.failure, this.task});

  bool get canRetry =>
      status == GallerySelectionEnqueueStatus.notSubmitted ||
      (status == GallerySelectionEnqueueStatus.failed && failure != GallerySelectionEnqueueFailure.invalidSelection);
}

class GallerySelectionEnqueueResult {
  /// One result for each submitted snapshot, in the order supplied by the caller.
  final List<GallerySelectionEnqueueItem> items;
  final bool cancelled;

  /// The shared gdata endpoint paused metadata lookups until this deadline.
  final DateTime? retryAfter;

  GallerySelectionEnqueueResult._(List<GallerySelectionEnqueueItem> items, {required this.cancelled, this.retryAfter}) : items = List.unmodifiable(items);
}

extension GallerySelectionDownloads on GalleryDownloadService {
  /// Enqueues exactly the supplied snapshots. [onCreated] sees each committed
  /// task before it can run. Cancel the token to stop the uncommitted remainder.
  Future<GallerySelectionEnqueueResult> enqueueGallerySelection(
    Iterable<GalleryDownloadCandidate> selection, {
    required GalleryDownloadGroupChoice group,
    required bool downloadOriginalImage,
    CancelToken? cancelToken,
    void Function(GalleryDownloadTaskIdentity)? onCreated,
  }) async {
    if (group.name.trim().isEmpty) {
      throw ArgumentError('A gallery download group requires a name');
    }
    final snapshots = List<GalleryDownloadCandidate>.of(selection);
    final token = cancelToken ?? CancelToken();
    final finished = Completer<void>();
    final entries = <int, _GallerySelectionEntry>{};
    for (final gallery in snapshots) {
      entries.putIfAbsent(gallery.gid, () {
        final pending = _selectionEnqueues.putIfAbsent(gallery.gid, () => {});
        final entry = _GallerySelectionEntry(gallery, pending.lastWhereOrNull((entry) => entry.result == null)?.done.future);
        pending.add(entry);
        return entry;
      });
    }
    _selectionOperations[finished] = token;
    final batchId = _newNotificationBatch(entries.length);
    final operation = _GallerySelectionOperation(this, token, group, downloadOriginalImage, onCreated, batchId);
    try {
      await operation.run(entries.values.toList());
    } catch (error, stack) {
      if (!operation.stopped) {
        log.error('Could not prepare the gallery selection', error, stack);
        for (final entry in entries.values.where((entry) => entry.result == null && !entry.retired)) {
          entry.fail(GallerySelectionEnqueueFailure.queueWriteFailed);
        }
      }
    } finally {
      for (final entry in entries.values) {
        if (entry.result == null) {
          entry.finish(GallerySelectionEnqueueStatus.notSubmitted);
        }
        final pending = _selectionEnqueues[entry.gallery.gid]!;
        pending.remove(entry);
        if (pending.isEmpty) {
          _selectionEnqueues.remove(entry.gallery.gid);
        }
      }
      try {
        await operation.sealNotificationBatch();
      } finally {
        _selectionOperations.remove(finished);
        finished.complete();
      }
    }

    final reported = <int>{};
    return GallerySelectionEnqueueResult._(
      [
        for (final gallery in snapshots)
          reported.add(gallery.gid) ? entries[gallery.gid]!.result! : GallerySelectionEnqueueItem._(gallery, GallerySelectionEnqueueStatus.duplicate),
      ],
      cancelled: operation.stopped,
      retryAfter: operation.retryAfter,
    );
  }

  void _retirePendingEnqueues(int gid) {
    _defaultEnqueues.remove(gid)?.complete(GalleryEnqueueResult.cancelled);
    for (final entry in _selectionEnqueues[gid] ?? const <_GallerySelectionEntry>{}) {
      if (entry.result == null) {
        entry.retire();
      }
    }
  }
}

class _GallerySelectionEntry {
  final GalleryDownloadCandidate gallery;
  final Future<GallerySelectionEnqueueStatus>? previous;
  final done = Completer<GallerySelectionEnqueueStatus>();
  final retiredSignal = Completer<void>();
  _GalleryDownloadFields fields;
  GallerySelectionEnqueueItem? result;

  _GallerySelectionEntry(this.gallery, this.previous) : fields = gallery._fields;

  bool get retired => retiredSignal.isCompleted;
  bool get needsLookup => result == null && !retired && !fields.isComplete;

  void retire() {
    if (!retired) {
      retiredSignal.complete();
      finish(GallerySelectionEnqueueStatus.notSubmitted);
    }
  }

  void fail(GallerySelectionEnqueueFailure failure) => finish(GallerySelectionEnqueueStatus.failed, failure: failure);

  void finish(GallerySelectionEnqueueStatus status, {GallerySelectionEnqueueFailure? failure, GalleryDownloadTaskIdentity? task}) {
    result = GallerySelectionEnqueueItem._(gallery, status, failure: failure, task: task);
    if (!done.isCompleted) {
      done.complete(status);
    }
  }
}

class _GallerySelectionOperation {
  _GallerySelectionOperation(this.service, this.token, this.group, this.downloadOriginalImage, this.onCreated, this._pendingNotificationBatchId);

  final GalleryDownloadService service;
  final CancelToken token;
  final GalleryDownloadGroupChoice group;
  final bool downloadOriginalImage;
  final void Function(GalleryDownloadTaskIdentity)? onCreated;
  String? _pendingNotificationBatchId;
  _GalleryNotificationRegistration? _notificationRegistration;
  DateTime? retryAfter;
  String? _rememberedGroup;

  bool get stopped => token.isCancelled || service._downloadClosed;

  Future<T> _wait<T>(Future<T> future) => Future.any([future, token.whenCancel.then<T>((error) => throw error)]);

  Future<void> sealNotificationBatch() async {
    if (_notificationRegistration case final registration?) {
      await registration.seal();
      await service._publishReadyNotificationBatches({registration.id}, database: registration.db);
    }
  }

  Future<void> run(List<_GallerySelectionEntry> entries) async {
    if (stopped || entries.isEmpty) {
      return;
    }
    if (!service._completer.isCompleted) {
      throw StateError('Gallery download service is not ready');
    }
    final existing = await GalleryDao.selectExistingGids(entries.map((entry) => entry.gallery.gid).where((gid) => !service.containGallery(gid)));
    if (stopped) {
      return;
    }
    final archives = await ArchiveDao.selectArchivesByGid([
      for (final entry in entries)
        if (entry.needsLookup && !existing.contains(entry.gallery.gid) && !service.containGallery(entry.gallery.gid)) entry.gallery.gid,
    ]);

    var next = 0;
    while (!stopped && next < entries.length) {
      final waiting = <_GallerySelectionEntry>[];
      final lookups = <_GallerySelectionEntry>[];
      while (!stopped && next < entries.length && lookups.length < EHRequest.galleryMetadataRequestLimit) {
        final entry = entries[next++];
        final gid = entry.gallery.gid;
        await _prepare(entry, existsInDatabase: existing.contains(gid), archive: archives[gid]);
        if (lookups.isEmpty && (!entry.needsLookup || retryAfter != null)) {
          await _enqueue(entry);
        } else {
          waiting.add(entry);
          if (entry.needsLookup) {
            lookups.add(entry);
          }
        }
      }
      if (!stopped && lookups.isNotEmpty) {
        await _fetch(lookups);
      }
      for (final entry in waiting) {
        if (stopped) {
          break;
        }
        await _enqueue(entry);
      }
    }
  }

  Future<void> _prepare(_GallerySelectionEntry entry, {required bool existsInDatabase, ArchiveDownloadedData? archive}) async {
    if (entry.result != null || stopped) {
      return;
    }
    final selected = entry.gallery;
    if (existsInDatabase || service.containGallery(selected.gid)) {
      entry.finish(GallerySelectionEnqueueStatus.alreadyExists);
      return;
    }
    if (selected._blockedByLocalRules || selected.gid <= 0 || !GalleryUrl.isValidToken(selected.galleryUrl.token)) {
      entry.fail(GallerySelectionEnqueueFailure.invalidSelection);
      return;
    }
    if (!entry.needsLookup) {
      return;
    }

    if (archive != null && archive.token == selected.galleryUrl.token) {
      final url = GalleryUrl.tryParse(archive.galleryUrl);
      if (url != null && _matchesGalleryIdentity(url, selected.galleryUrl)) {
        entry.fields = entry.fields.supplement(
          title: archive.title,
          category: archive.category,
          pageCount: archive.pageCount,
          publishTime: archive.publishTime,
          uploader: archive.uploader,
          tags: _storedGalleryTags(archive.tags),
        );
      }
    }
    if (!entry.needsLookup) {
      return;
    }

    final cached = await _wait(ehRequest.readCachedDetailPage(
      galleryUrl: selected.galleryUrl.url,
      parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
    ));
    if (cached != null && _matchesGalleryIdentity(cached.galleryDetails.galleryUrl, selected.galleryUrl)) {
      final detail = cached.galleryDetails;
      entry.fields = entry.fields.supplement(
        title: detail.rawTitle,
        japaneseTitle: detail.japaneseTitle,
        category: detail.category,
        pageCount: detail.pageCount,
        publishTime: detail.publishTime,
        uploader: detail.uploader,
        language: detail.language,
        rating: detail.realRating,
        tags: detail.tags.values.flattened.map((tag) => tag.tagData).toList(),
      );
    }
    if (!entry.needsLookup || stopped || retryAfter != null) {
      return;
    }

    if (entry.previous case final previous?) {
      final result = await _wait(Future.any<GallerySelectionEnqueueStatus?>([previous, entry.retiredSignal.future.then((_) => null)]));
      if (!entry.retired && (result == GallerySelectionEnqueueStatus.queued || result == GallerySelectionEnqueueStatus.alreadyExists)) {
        entry.finish(GallerySelectionEnqueueStatus.alreadyExists);
      }
    }
    final card = service._defaultEnqueues[selected.gid];
    if (entry.needsLookup && card != null) {
      final result = await _wait(Future.any<GalleryEnqueueResult?>([card.future, entry.retiredSignal.future.then((_) => null)]));
      if (!entry.retired && (result == GalleryEnqueueResult.queued || result == GalleryEnqueueResult.alreadyExists)) {
        entry.finish(GallerySelectionEnqueueStatus.alreadyExists);
      }
    }
  }

  Future<void> _fetch(List<_GallerySelectionEntry> lookups) async {
    // A direct download might have committed while other selected items were
    // being prepared. Recheck only the GIDs in this request.
    final existing = await GalleryDao.selectExistingGids(lookups.map((entry) => entry.gallery.gid));
    final request = <_GallerySelectionEntry>[];
    for (final entry in lookups.where((entry) => entry.needsLookup)) {
      if (existing.contains(entry.gallery.gid) || service.containGallery(entry.gallery.gid)) {
        entry.finish(GallerySelectionEnqueueStatus.alreadyExists);
      } else {
        request.add(entry);
      }
    }
    if (request.isEmpty || stopped) {
      return;
    }

    Map<int, GalleryMetadata?> metadata;
    try {
      metadata = await _wait(ehRequest.requestGalleryMetadatas(
        list: [for (final entry in request) (gid: entry.gallery.gid, token: entry.gallery.galleryUrl.token)],
        parser: EHSpiderParser.galleryMetadataJson2GalleryMetadatasByGid,
        cancelToken: token,
      ));
    } on SiteRequestCooldown catch (error) {
      retryAfter = error.until;
      return;
    } catch (error, stack) {
      if (!stopped) {
        log.error('Could not look up metadata for the gallery selection', error, stack);
      }
      return;
    }

    if (stopped) {
      return;
    }
    for (final entry in request.where((entry) => entry.needsLookup)) {
      final response = metadata[entry.gallery.gid];
      if (response == null || !_matchesGalleryIdentity(response.galleryUrl, entry.gallery.galleryUrl)) {
        continue;
      }
      entry.fields = entry.fields.supplement(
        title: response.title,
        japaneseTitle: response.japaneseTitle,
        category: response.category,
        pageCount: response.pageCount,
        publishTime: response.publishTime,
        uploader: response.uploader,
        language: response.language,
        rating: response.rating,
        tags: response.tags.values.flattened.map((tag) => tag.tagData).toList(),
      );
    }
  }

  Future<void> _enqueue(_GallerySelectionEntry entry) async {
    if (stopped || entry.result != null) {
      return;
    }
    final galleryUrl = entry.gallery.galleryUrl;
    final fields = entry.fields;
    try {
      if (!fields.isComplete) {
        if (service.containGallery(galleryUrl.gid) || await GalleryDao.containsGallery(galleryUrl.gid)) {
          if (entry.result == null && !stopped) {
            entry.finish(GallerySelectionEnqueueStatus.alreadyExists);
          }
        } else if (entry.result == null && !stopped) {
          if (retryAfter != null) {
            entry.finish(GallerySelectionEnqueueStatus.notSubmitted);
          } else {
            entry.fail(GallerySelectionEnqueueFailure.metadataUnavailable);
          }
        }
        return;
      }

      if (_pendingNotificationBatchId case final id?) {
        _pendingNotificationBatchId = null;
        try {
          _notificationRegistration = await _GalleryNotificationRegistration.open(appDb, id);
        } catch (error, stack) {
          // Download submissions can still proceed with individual summaries.
          log.error('Could not register a gallery download batch', error, stack);
        }
      }
      final submission = await service._enqueueGallery(
        GalleryDownloadRequest(
          gid: galleryUrl.gid,
          token: galleryUrl.token,
          galleryUrl: galleryUrl.url,
          title: fields.title,
          category: fields.category,
          pageCount: fields.pageCount!,
          publishTime: fields.publishTime,
          uploader: fields.uploader,
          downloadOriginalImage: downloadOriginalImage,
          group: group.name,
          tags: fields.tags.map((tag) => '${tag.namespace}:${tag.key}').join(','),
          tagRefreshTime: fields.tags.isEmpty ? null : DateTime.now().toString(),
        ),
        comicInfo: fields.comicInfo(galleryUrl),
        groupChoice: group,
        canCommit: () => !stopped && !entry.retired,
        notificationBatch: _notificationRegistration?.id,
        onCreated: (task) {
          entry.finish(GallerySelectionEnqueueStatus.queued, task: task);
          onCreated?.call(task);
        },
      );
      switch (submission.status) {
        case GalleryEnqueueResult.queued:
          if (submission._group case final group? when group != _rememberedGroup) {
            _rememberedGroup = group;
            await service._rememberConfirmedGroup(group);
          }
        case GalleryEnqueueResult.alreadyExists:
          entry.finish(GallerySelectionEnqueueStatus.alreadyExists);
        case GalleryEnqueueResult.failed:
          entry.fail(GallerySelectionEnqueueFailure.queueWriteFailed);
        case GalleryEnqueueResult.cancelled:
          entry.finish(GallerySelectionEnqueueStatus.notSubmitted);
      }
    } catch (error, stack) {
      if (!entry.retired && !stopped) {
        log.error('Could not enqueue gallery ${galleryUrl.gid}', error, stack);
        entry.fail(GallerySelectionEnqueueFailure.queueWriteFailed);
      }
    }
  }
}

bool _matchesGalleryIdentity(GalleryUrl first, GalleryUrl second) => first.gid == second.gid && first.token == second.token;

bool _validGalleryPageCount(int? count) => count != null && count > 0 && count <= EHConsts.maxGalleryPageCount;

bool _hasRequiredGalleryDownloadFields(int? count, String title, String category, String publishTime) =>
    _validGalleryPageCount(count) && title.trim().isNotEmpty && category.trim().isNotEmpty && publishTime.trim().isNotEmpty;

List<TagData> _storedGalleryTags(String tags) {
  try {
    return tagDataString2TagDataList(tags);
  } on RangeError {
    return const [];
  }
}

class _GalleryDownloadFields {
  final String title;
  final String? japaneseTitle;
  final String category;
  final int? pageCount;
  final String publishTime;
  final String? uploader;
  final String? language;
  final double rating;
  final List<TagData> tags;

  const _GalleryDownloadFields({
    required this.title,
    this.japaneseTitle,
    required this.category,
    required this.pageCount,
    required this.publishTime,
    this.uploader,
    this.language,
    required this.rating,
    required this.tags,
  });

  bool get isComplete => _hasRequiredGalleryDownloadFields(pageCount, title, category, publishTime);

  _GalleryDownloadFields supplement({
    required String title,
    String? japaneseTitle,
    required String category,
    required int pageCount,
    required String publishTime,
    String? uploader,
    String? language,
    double? rating,
    required List<TagData> tags,
  }) {
    final titles = SiteSetting.preferJapaneseTitle.isTrue ? [japaneseTitle, title] : [title, japaneseTitle];
    return _GalleryDownloadFields(
      title: this.title.trim().isNotEmpty ? this.title : titles.nonNulls.firstWhereOrNull((name) => name.trim().isNotEmpty) ?? '',
      japaneseTitle: japaneseTitle ?? this.japaneseTitle,
      category: this.category.trim().isNotEmpty ? this.category : category,
      pageCount: _validGalleryPageCount(this.pageCount) ? this.pageCount : pageCount,
      publishTime: this.publishTime.trim().isNotEmpty ? this.publishTime : publishTime,
      uploader: this.uploader ?? uploader,
      language: this.language ?? language,
      rating: rating ?? this.rating,
      tags: tags.isEmpty ? this.tags : tags,
    );
  }

  EHGalleryComicInfo comicInfo(GalleryUrl url) => EHGalleryComicInfo(
        rawTitle: title,
        japaneseTitle: japaneseTitle,
        category: category,
        pageCount: pageCount!,
        galleryUrl: url.url,
        uploader: uploader,
        publishTime: publishTime,
        languageAbbreviation: LocaleConsts.language2Abbreviation[language]?.toLowerCase(),
        tagDatas: tags,
        rating: rating,
      );
}
