import 'package:flutter/foundation.dart';

import '../../../../service/gallery_download/gallery_download_service.dart';

export '../../../../service/gallery_download/gallery_download_service.dart' show GalleryBatchAction;

bool get usesMacosDownloadSelection => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

enum GalleryBatchResult { applied, stale }

class GalleryBatchSnapshot {
  final GalleryBatchAction action;
  final String group;
  final GalleryBatchDiskScope? diskScope;
  final bool hasUpdatingDependent;
  final GalleryDownloadSelection _owner;
  final int _selectionRevision;
  final List<GalleryBatchTarget> _selection;
  final List<GalleryBatchTarget> _targets;

  int get count => _targets.length;

  GalleryBatchSnapshot._(
    this.action,
    this.group,
    this.diskScope,
    this.hasUpdatingDependent,
    this._owner,
    this._selectionRevision,
    this._selection,
    this._targets,
  );
}

/// Selection belongs to one controller. Widgets only read immutable gid sets.
class GalleryDownloadSelection {
  Map<int, GalleryDownloadInfo> _galleries = {};
  Set<int> _gids = const {};
  int _revision = 0;

  Set<int> get gids => _gids;

  void _didChange() {
    _gids = Set.unmodifiable(_galleries.keys);
    _revision++;
  }

  void toggle(GalleryDownloadInfo gallery) {
    if (_galleries.remove(gallery.gid) == null) {
      _galleries[gallery.gid] = gallery;
    }
    _didChange();
  }

  void replace(Iterable<GalleryDownloadInfo> galleries) {
    final next = {for (final gallery in galleries) gallery.gid: gallery};
    if (mapEquals(_galleries, next)) {
      return;
    }
    _galleries = next;
    _didChange();
  }

  void retainWhere(bool Function(GalleryDownloadInfo) isVisible) {
    _galleries.removeWhere((_, gallery) => !isVisible(gallery));
    if (_galleries.length != _gids.length) {
      _didChange();
    }
  }

  bool hasEligibleGalleries(GalleryBatchAction action) => _galleries.values.any(action.accepts);

  GalleryBatchSnapshot? capture(
    GalleryBatchAction action,
    String group,
    String downloadRoot,
    int downloadPathRevision,
    bool Function(Iterable<GalleryDownloadInfo>) hasUpdatingDependent,
  ) {
    final selection = _galleries.values.map(GalleryBatchTarget.new).toList();
    final targets = selection.where((target) => action.accepts(target.gallery)).toList();
    if (targets.isEmpty) {
      return null;
    }
    final diskScope = action.removesFiles ? GalleryBatchDiskScope.capture(downloadRoot, downloadPathRevision, targets) : null;
    if (action.removesFiles && diskScope == null) {
      return null;
    }
    return GalleryBatchSnapshot._(
      action,
      group,
      diskScope,
      action == GalleryBatchAction.delete && hasUpdatingDependent(targets.map((target) => target.gallery)),
      this,
      _revision,
      List.unmodifiable(selection),
      List.unmodifiable(targets),
    );
  }

  List<GalleryBatchTarget>? validate(
    GalleryBatchSnapshot snapshot,
    String? group,
    bool Function(GalleryDownloadInfo) isVisible,
    bool Function(Iterable<GalleryDownloadInfo>) hasUpdatingDependent,
  ) {
    if (!identical(snapshot._owner, this) || snapshot._selectionRevision != _revision || snapshot.group != group) {
      return null;
    }
    if (snapshot._selection.any((target) => !isVisible(target.gallery) || !target.isUnchanged)) {
      return null;
    }
    if (snapshot.action == GalleryBatchAction.delete &&
        snapshot.hasUpdatingDependent != hasUpdatingDependent(snapshot._targets.map((target) => target.gallery))) {
      return null;
    }
    return snapshot._targets;
  }
}
