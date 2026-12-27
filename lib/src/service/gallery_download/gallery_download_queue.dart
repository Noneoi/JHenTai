part of 'gallery_download_service.dart';

/// Admits galleries before any of their work enters the shared image executor.
class _GalleryDownloadQueue {
  final GalleryDownloadService _service;
  final _waiting = SplayTreeSet<_GalleryWork>(_compareOrder);
  // A gallery still counts while its started work drains after a decrease.
  final _active = <_GalleryWork>{};
  bool _fillScheduled = false;

  _GalleryDownloadQueue(this._service);

  static int _compareOrder(_GalleryWork a, _GalleryWork b) {
    final priority = a.priority.compareTo(b.priority);
    if (priority != 0) {
      return priority;
    }
    final sortOrder = a.sortOrder.compareTo(b.sortOrder);
    if (sortOrder != 0) {
      return sortOrder;
    }
    final insertTime = a.gallery.insertTime.compareTo(b.gallery.insertTime);
    return insertTime == 0 ? a.gallery.gid.compareTo(b.gallery.gid) : insertTime;
  }

  _GalleryWorkItem? submit(
    GalleryDownloadInfo gallery,
    int offset,
    AsyncTask<void> action, {
    void Function(_GalleryWorkItem)? onDone,
    bool deferAdmission = false,
  }) {
    if (_service._downloadClosed || _service._liveInfoOrSkip(gallery, DownloadStatus.downloading) == null) {
      return null;
    }
    final item = _GalleryWorkItem(offset, action, onDone);
    final current = gallery._downloadWork;
    final work = current ?? (gallery._downloadWork = _GalleryWork(gallery));
    work.items.add(item);
    if (current == null) {
      _waiting.add(work);
      _publish(gallery);
      if (!deferAdmission && !_service._queueControlMutations.containsKey(gallery.gid)) {
        fill();
      }
    } else if (work.admitted && !work.draining) {
      _dispatch(work, item);
    }
    return item;
  }

  void scheduleFill() {
    if (_service._downloadClosed || _fillScheduled || _waiting.isEmpty) {
      return;
    }
    _fillScheduled = true;
    scheduleMicrotask(() {
      _fillScheduled = false;
      fill();
    });
  }

  void fill() {
    final limit = downloadSetting.activeGalleryLimit.value;
    while (!_service._downloadClosed && _waiting.isNotEmpty && (limit == null || _active.length < limit)) {
      final work = _waiting.first;
      // Let a pending control operation publish its committed state before
      // admitting this gallery or advancing past it.
      if (_service._queueControlMutations.containsKey(work.gallery.gid)) {
        return;
      }
      _waiting.remove(work);
      _active.add(work);
      work.admitted = true;
      work.gallery.speedComputer.start();
      for (final item in work.items) {
        _dispatch(work, item);
      }
      _publish(work.gallery);
    }
  }

  void updateLimit() {
    if (_service._downloadClosed) {
      return;
    }
    final limit = downloadSetting.activeGalleryLimit.value;
    final ranked = _active.toList()..sort(_compareOrder);
    final shrinking = limit != null && ranked.length > limit;
    for (var i = 0; i < ranked.length; i++) {
      final work = ranked[i];
      // A reserved but unstarted gallery goes back through admission so
      // it cannot start its first request while other galleries are draining.
      final drain = limit != null && (i >= limit || (shrinking && work.running == 0));
      if (work.draining == drain) {
        continue;
      }
      work.draining = drain;
      if (drain) {
        for (final item in work.items) {
          _withdraw(item);
        }
        _settle(work);
      } else {
        for (final item in work.items) {
          if (item.scheduled == null) {
            _dispatch(work, item);
          }
        }
      }
    }
    scheduleFill();
  }

  void updateOrder(GalleryDownloadInfo gallery, {bool priorityChanged = false}) {
    final work = gallery._downloadWork;
    if (work == null) {
      return;
    }
    if (!work.admitted) {
      _waiting.remove(work);
    }
    work.updateOrder();
    if (!work.admitted) {
      _waiting.add(work);
      scheduleFill();
    } else if (priorityChanged && !work.draining) {
      final pending = work.items.where((item) => !item.running).toList()..sort((a, b) => a.offset.compareTo(b.offset));
      for (final item in pending) {
        _withdraw(item);
      }
      for (final item in pending) {
        _dispatch(work, item);
      }
    }
  }

  void cancel(GalleryDownloadInfo gallery) {
    final work = gallery._downloadWork;
    if (work == null) {
      return;
    }
    for (final item in work.items) {
      _withdraw(item);
    }
    _release(work);
  }

  void cancelItem(GalleryDownloadInfo gallery, _GalleryWorkItem item) {
    final work = gallery._downloadWork;
    if (work == null || item.running || !work.items.remove(item)) {
      return;
    }
    _withdraw(item);
    _settle(work);
  }

  void _dispatch(_GalleryWork work, _GalleryWorkItem item) {
    final executor = _service.executor;
    Future<void> run() async {
      if (!identical(item.scheduled, run)) {
        return;
      }
      item.running = true;
      work.running++;
      await item.action();
    }

    item.scheduled = run;
    final priority = _service._computeGalleryTaskPriority(work.gallery) + item.offset;
    unawaited(executor.scheduleTask(priority, run).then<void>((_) {}, onError: (Object error, StackTrace stack) {
      if (error is! CancelException) {
        log.error('Executor exception!', error, stack);
        log.uploadError(error);
      }
    }).whenComplete(() {
      if (!identical(item.scheduled, run) || !identical(work.gallery._downloadWork, work)) {
        return;
      }
      if (item.running) {
        work.running--;
      }
      work.items.remove(item);
      try {
        item.onDone?.call(item);
      } finally {
        _settle(work);
      }
    }));
  }

  void _withdraw(_GalleryWorkItem item) {
    final scheduled = item.scheduled;
    if (!item.running && scheduled != null) {
      // The executor may have signalled its trigger without running the
      // callback yet. Invalidating this wrapper also handles that window.
      item.scheduled = null;
      _service.executor.cancelTask(scheduled);
    }
  }

  void _settle(_GalleryWork work) {
    if (work.items.isEmpty) {
      _release(work);
    } else if (work.draining && work.running == 0) {
      _active.remove(work);
      work.admitted = false;
      work.draining = false;
      work.gallery._speedComputer?.pause();
      _waiting.add(work);
      _publish(work.gallery);
      scheduleFill();
    }
  }

  void _release(_GalleryWork work) {
    final gallery = work.gallery;
    gallery._downloadWork = null;
    work.releaseUpgradeSource();
    if (work.admitted) {
      _active.remove(work);
    } else {
      _waiting.remove(work);
    }
    work.items.clear();
    gallery._speedComputer?.pause();
    _publish(gallery);
    scheduleFill();
  }

  void _publish(GalleryDownloadInfo gallery) {
    if (gallery.downloadProgress.downloadStatus == DownloadStatus.downloading) {
      _service._publishGalleryActivity(gallery);
    }
  }
}

class _GalleryWork {
  final GalleryDownloadInfo gallery;
  GalleryDownloadInfo? upgradeSource;
  final items = <_GalleryWorkItem>{};
  bool admitted = false;
  bool draining = false;
  int running = 0;
  late int priority;
  late int sortOrder;

  _GalleryWork(this.gallery) {
    updateOrder();
  }

  void releaseUpgradeSource() {
    upgradeSource?.releaseImages(owner: 'GalleryUpgrade');
    upgradeSource = null;
  }

  // Keep comparator keys stable until this work is removed from the tree.
  void updateOrder() {
    priority = gallery.priority;
    sortOrder = gallery.sortOrder;
  }
}

class _GalleryWorkItem {
  final int offset;
  final AsyncTask<void> action;
  final void Function(_GalleryWorkItem)? onDone;
  AsyncTask<void>? scheduled;
  bool running = false;

  _GalleryWorkItem(this.offset, this.action, this.onDone);
}
