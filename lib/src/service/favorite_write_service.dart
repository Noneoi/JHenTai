import 'dart:async';

import 'package:dio/dio.dart';

import '../model/gallery_url.dart';
import '../network/eh_request.dart';
import '../network/favorite_popup.dart';
import '../setting/favorite_setting.dart';
import 'log.dart';

export '../network/favorite_popup.dart' show FavoritePopupValue, FavoriteRequestFailure, FavoriteSession, FavoriteWriteIssue;

enum _FavoriteAction { add, move, setCategory, remove }

class FavoriteWriteAction {
  const FavoriteWriteAction.add(int category, {int? expectedCategory}) : this._(_FavoriteAction.add, category, expectedCategory: expectedCategory);
  const FavoriteWriteAction.move(int category, {int? expectedCategory}) : this._(_FavoriteAction.move, category, expectedCategory: expectedCategory);
  const FavoriteWriteAction.setCategory(int category, {int? expectedCategory}) : this._(_FavoriteAction.setCategory, category, expectedCategory: expectedCategory);
  const FavoriteWriteAction.remove({required bool confirmed, int? expectedCategory, Map<String, int>? expectedFolders})
      : this._(_FavoriteAction.remove, null, expectedCategory: expectedCategory, expectedFolders: expectedFolders, confirmed: confirmed);

  /// Applies the user's edit only while the source still matches the form they saw.
  FavoriteWriteAction.editPopup({required FavoritePopupValue original, required FavoritePopupValue target})
      : this._(target.category == null ? _FavoriteAction.remove : _FavoriteAction.setCategory, target.category, original: original, note: target.note);

  const FavoriteWriteAction._(this._kind, this._category,
      {int? expectedCategory, Map<String, int>? expectedFolders, bool confirmed = true, FavoritePopupValue? original, String? note})
      : _expectedCategory = expectedCategory,
        _expectedFolders = expectedFolders,
        _confirmed = confirmed,
        _original = original,
        _note = note;

  final _FavoriteAction _kind;
  final int? _category;
  final int? _expectedCategory;
  final Map<String, int>? _expectedFolders;
  final bool _confirmed;
  final FavoritePopupValue? _original;
  final String? _note;
}

enum FavoriteWriteStatus { applied, unchanged, rejected, notSubmitted, unknown }

class FavoriteWriteItem {
  const FavoriteWriteItem._(
    this.gallery,
    this.status, {
    this.issue,
    this.retryAfter,
    this.category,
    this.categoryName,
    _FavoriteAttempt? attempt,
  }) : _attempt = attempt;

  final GalleryUrl gallery;
  final FavoriteWriteStatus status;
  final FavoriteWriteIssue? issue;
  final DateTime? retryAfter;

  /// Read only when [isConfirmed] is true. Null then means no favorite.
  final int? category;
  final String? categoryName;
  final _FavoriteAttempt? _attempt;

  bool get isConfirmed => status == FavoriteWriteStatus.applied || status == FavoriteWriteStatus.unchanged;
  bool get canVerify => _attempt != null;
}

class FavoriteWriteResult {
  FavoriteWriteResult._(Iterable<FavoriteWriteItem> items) : items = List.unmodifiable(items);

  /// One result per supplied selection, in the supplied order.
  final List<FavoriteWriteItem> items;

  DateTime? get retryAfter => items.where((item) => item.retryAfter != null).firstOrNull?.retryAfter;
}

typedef FavoriteGalleryChange = ({FavoriteSession session, int operation, FavoriteWriteItem item});

class FavoriteWriteService {
  FavoriteWriteService(this._request);

  static const selectionLimit = 25;

  final EHRequest _request;
  final _changes = StreamController<FavoriteGalleryChange>.broadcast(sync: true);
  final _pending = <String, _FavoriteAttempt>{};
  Future<void> _tail = Future.value();
  int _lastStartedOperation = 0;
  int _stopRevision = 0;
  FavoriteSession? _stoppedSession;
  ({FavoriteWriteIssue? issue, DateTime? retryAfter})? _stop;
  FavoriteSession? _refreshingSession;
  Future<bool>? _countsRefresh;

  FavoriteSession? get currentSession => _request.favoriteSession;

  /// A replacement view can ignore changes from operations already in flight or queued.
  int get lastStartedOperation => _lastStartedOperation;

  /// Confirmed item changes and confirmations for already-current items.
  /// Consumers should match the captured session and the full gallery URL.
  Stream<FavoriteGalleryChange> get changes => _changes.stream;

  /// Reopen an unresolved write from another result or window in the same session.
  FavoriteWriteItem? pendingVerification(FavoriteSession session, GalleryUrl gallery) {
    final attempt = _pending[gallery.url];
    if (attempt == null || attempt.session != session || currentSession != session) {
      return null;
    }
    return FavoriteWriteItem._(gallery, FavoriteWriteStatus.unknown, issue: FavoriteWriteIssue.needsVerification, attempt: attempt);
  }

  void resetSession() {
    _pending.clear();
    _stoppedSession = null;
    _stop = null;
  }

  /// Capture [session] when opening the selector. Cancel on leaving or
  /// replacing its results; an already submitted item will still be verified.
  Future<FavoriteWriteResult> change(
    Iterable<GalleryUrl> selection, {
    required FavoriteSession? session,
    required FavoriteWriteAction action,
    CancelToken? cancelToken,
    bool Function()? canStart,
  }) {
    final galleries = List<GalleryUrl>.of(selection);
    if (galleries.map((gallery) => gallery.url).toSet().length > selectionLimit) {
      return Future.value(_skipAll(galleries, FavoriteWriteIssue.selectionLimit));
    }
    if (!action._confirmed) {
      return Future.value(_skipAll(galleries, FavoriteWriteIssue.confirmationRequired));
    }
    if ([action._category, action._expectedCategory].any((category) => category != null && (category < 0 || category > 9))) {
      return Future.value(_skipAll(galleries, FavoriteWriteIssue.invalidCategory));
    }
    final revision = _stopRevision;
    final operation = ++_lastStartedOperation;
    return _enqueue(() async {
      final items = <FavoriteWriteItem>[];
      final seen = <String>{};
      for (final gallery in galleries) {
        final blocked = _blocked(session, cancelToken, canStart);
        final stop = _stoppedSession == session && revision != _stopRevision ? _stop : null;
        final FavoriteWriteItem item;
        if (blocked != null || stop != null) {
          item = FavoriteWriteItem._(gallery, FavoriteWriteStatus.notSubmitted, issue: blocked ?? stop?.issue, retryAfter: stop?.retryAfter);
        } else if (!seen.add(gallery.url)) {
          item = FavoriteWriteItem._(gallery, FavoriteWriteStatus.notSubmitted, issue: FavoriteWriteIssue.duplicate);
        } else {
          item = await _changeOne(session!, gallery, action, cancelToken, canStart, operation);
          if (currentSession == session && _shouldStop(item)) {
            _stoppedSession = session;
            _stop = (issue: item.issue, retryAfter: item.retryAfter);
            _stopRevision++;
          }
        }
        items.add(item);
      }
      return FavoriteWriteResult._(items);
    });
  }

  Future<FavoritePopupValue> readPopup(FavoriteSession session, GalleryUrl gallery, {CancelToken? cancelToken}) =>
      _enqueue(() => _request.readFavoritePopup(session, gallery, cancelToken: cancelToken));

  /// Checks an ambiguous write with a fresh authenticated GET. If a valid
  /// popup shows a different state, the old outcome stays unknown and the
  /// user may make a fresh choice. This method never submits a POST.
  Future<FavoriteWriteItem> verify(
    FavoriteWriteItem item, {
    CancelToken? cancelToken,
  }) {
    final operation = ++_lastStartedOperation;
    return _enqueue(() async {
      final attempt = item._attempt;
      if (attempt == null) {
        return item;
      }
      if (currentSession != attempt.session) {
        return _issue(item.gallery, FavoriteWriteStatus.unknown, FavoriteWriteIssue.sessionChanged);
      }
      if (!identical(_pending[item.gallery.url], attempt)) {
        return attempt.resolved ?? item;
      }
      return _verify(attempt, operation, cancelToken: cancelToken, explicit: true);
    });
  }

  /// Returns true only after replacing the active account's folder names and counts.
  Future<bool> refreshCounts(FavoriteSession session) {
    if (_refreshingSession == session) {
      return _countsRefresh!;
    }
    _refreshingSession = session;
    return _countsRefresh = _enqueue(() => _readCounts(session)).whenComplete(() {
      if (_refreshingSession == session) {
        _refreshingSession = null;
        _countsRefresh = null;
      }
    });
  }

  Future<bool> _readCounts(FavoriteSession session) async {
    if (currentSession != session) {
      return false;
    }
    try {
      final stats = await _request.readFavoriteStats(session);
      if (currentSession == session) {
        favoriteSetting.replaceManagedStats(session, stats);
        return true;
      }
    } on FavoriteRequestFailure {
      // The existing display can continue to use its last verified counts.
    }
    return false;
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  FavoriteWriteIssue? _blocked(FavoriteSession? session, CancelToken? token, bool Function()? canStart) {
    if (session == null) {
      return FavoriteWriteIssue.authenticationRequired;
    }
    if (currentSession != session) {
      return FavoriteWriteIssue.sessionChanged;
    }
    return token?.isCancelled == true || canStart?.call() == false ? FavoriteWriteIssue.cancelled : null;
  }

  Future<FavoriteWriteItem> _changeOne(
    FavoriteSession session,
    GalleryUrl gallery,
    FavoriteWriteAction action,
    CancelToken? token,
    bool Function()? canStart,
    int operation,
  ) async {
    if (_pending[gallery.url] case final attempt?) {
      return FavoriteWriteItem._(gallery, FavoriteWriteStatus.notSubmitted, issue: FavoriteWriteIssue.needsVerification, attempt: attempt);
    }

    final FavoritePopupValue previous;
    try {
      previous = await _request.readFavoritePopup(session, gallery, cancelToken: token);
    } on FavoriteRequestFailure catch (failure) {
      return _failedBeforeWrite(gallery, failure);
    }
    if (_blocked(session, token, canStart) case final issue?) {
      return _issue(gallery, FavoriteWriteStatus.notSubmitted, issue);
    }

    final original = action._original;
    final expectedCategory = action._expectedCategory ?? action._expectedFolders?[gallery.url];
    if ((original != null && !previous.matches(original)) || (expectedCategory != null && previous.category != expectedCategory)) {
      return _issue(gallery, FavoriteWriteStatus.rejected, FavoriteWriteIssue.stateChanged);
    }
    final removing = action._kind == _FavoriteAction.remove;
    final targetCategory = action._category;
    final FavoriteWriteIssue? refusal = switch (action._kind) {
      _FavoriteAction.add when previous.category != null && previous.category != targetCategory => FavoriteWriteIssue.alreadyFavorited,
      _FavoriteAction.move when previous.category == null => FavoriteWriteIssue.notFavorited,
      _ => null,
    };
    if (refusal != null) {
      return _issue(gallery, FavoriteWriteStatus.rejected, refusal);
    }
    final target = FavoritePopupValue(targetCategory, removing ? '' : action._note ?? previous.note);
    if (target.matches(previous)) {
      return _publish(session, operation, gallery, FavoriteWriteStatus.unchanged, target.category);
    }

    // The popup accepts a category and note without a version precondition.
    // An edit from another device can still land between this read and the POST.
    final attempt = _FavoriteAttempt(session, gallery, previous.category, target, favoriteSetting.managedStatsVersion);
    var submitted = false;
    try {
      await _request.submitFavoritePopup(
        session,
        gallery,
        target,
        editing: previous.category != null,
        onSubmitted: () => submitted = true,
        cancelToken: token,
        canStart: canStart,
      );
    } on FavoriteRequestFailure catch (failure) {
      if (!submitted) {
        return _failedBeforeWrite(gallery, failure);
      }
      switch (failure.issue) {
        case FavoriteWriteIssue.quotaExceeded:
          return _issue(gallery, FavoriteWriteStatus.rejected, failure.issue);
        case FavoriteWriteIssue.authenticationRequired:
        case FavoriteWriteIssue.sessionChanged:
        case FavoriteWriteIssue.accessDenied:
        case FavoriteWriteIssue.rateLimited:
          return _unknown(attempt, failure);
        default:
          // Transport loss and unrecognized receipts are resolved by readback.
          break;
      }
    }
    return _verify(attempt, operation);
  }

  Future<FavoriteWriteItem> _verify(_FavoriteAttempt attempt, int operation, {CancelToken? cancelToken, bool explicit = false}) async {
    final FavoritePopupValue current;
    try {
      current = await _request.readFavoritePopup(attempt.session, attempt.gallery, cancelToken: cancelToken);
    } on FavoriteRequestFailure catch (failure) {
      return _unknown(attempt, failure);
    }
    if (currentSession != attempt.session) {
      return _unknown(attempt, const FavoriteRequestFailure(FavoriteWriteIssue.sessionChanged));
    }
    if (!current.matches(attempt.target)) {
      if (explicit) {
        _pending.remove(attempt.gallery.url);
        return attempt.resolved = _issue(attempt.gallery, FavoriteWriteStatus.unknown, FavoriteWriteIssue.stateChanged);
      }
      return _unknown(attempt, const FavoriteRequestFailure(FavoriteWriteIssue.stateChanged));
    }
    final result = await _publish(attempt.session, operation, attempt.gallery, FavoriteWriteStatus.applied, current.category, attempt: attempt);
    _pending.remove(attempt.gallery.url);
    return attempt.resolved = result;
  }

  Future<FavoriteWriteItem> _publish(
    FavoriteSession session,
    int operation,
    GalleryUrl gallery,
    FavoriteWriteStatus status,
    int? category, {
    _FavoriteAttempt? attempt,
  }) async {
    if (currentSession != session) {
      return _issue(gallery, attempt == null ? FavoriteWriteStatus.notSubmitted : FavoriteWriteStatus.unknown, FavoriteWriteIssue.sessionChanged);
    }
    if (attempt != null) {
      try {
        await _request.removeCacheByGalleryUrlAndPage(gallery.url, 0);
      } catch (_) {
        log.warning('Could not invalidate the favorite detail cache');
      }
    }
    if (currentSession != session) {
      return _issue(gallery, attempt == null ? FavoriteWriteStatus.notSubmitted : FavoriteWriteStatus.unknown, FavoriteWriteIssue.sessionChanged);
    }
    if (attempt != null) {
      if (favoriteSetting.managedStatsVersion == attempt.statsVersion) {
        favoriteSetting.applyManagedChange(session, attempt.previousCategory, category);
      } else {
        // An intervening count read may already include this mutation.
        await _readCounts(session);
        if (currentSession != session) {
          return _issue(gallery, FavoriteWriteStatus.unknown, FavoriteWriteIssue.sessionChanged);
        }
      }
    }
    final item = FavoriteWriteItem._(
      gallery,
      status,
      category: category,
      categoryName: category == null ? null : favoriteSetting.favoriteTagNames.elementAtOrNull(category),
    );
    _changes.add((session: session, operation: operation, item: item));
    return item;
  }

  FavoriteWriteItem _unknown(_FavoriteAttempt attempt, FavoriteRequestFailure failure) {
    final canVerify = currentSession == attempt.session;
    if (canVerify) {
      _pending[attempt.gallery.url] = attempt;
    }
    return FavoriteWriteItem._(
      attempt.gallery,
      FavoriteWriteStatus.unknown,
      issue: canVerify ? failure.issue : FavoriteWriteIssue.sessionChanged,
      retryAfter: failure.retryAfter,
      attempt: canVerify ? attempt : null,
    );
  }

  static FavoriteWriteResult _skipAll(Iterable<GalleryUrl> galleries, FavoriteWriteIssue issue) =>
      FavoriteWriteResult._(galleries.map((gallery) => _issue(gallery, FavoriteWriteStatus.notSubmitted, issue)));

  static FavoriteWriteItem _issue(GalleryUrl gallery, FavoriteWriteStatus status, FavoriteWriteIssue issue) =>
      FavoriteWriteItem._(gallery, status, issue: issue);

  static FavoriteWriteItem _failedBeforeWrite(GalleryUrl gallery, FavoriteRequestFailure failure) => FavoriteWriteItem._(
        gallery,
        failure.issue == FavoriteWriteIssue.cancelled || failure.issue == FavoriteWriteIssue.sessionChanged
            ? FavoriteWriteStatus.notSubmitted
            : FavoriteWriteStatus.rejected,
        issue: failure.issue,
        retryAfter: failure.retryAfter,
      );

  static bool _shouldStop(FavoriteWriteItem item) =>
      item.status == FavoriteWriteStatus.unknown ||
      item.issue == FavoriteWriteIssue.authenticationRequired ||
      item.issue == FavoriteWriteIssue.rateLimited ||
      item.issue == FavoriteWriteIssue.accessDenied ||
      item.issue == FavoriteWriteIssue.quotaExceeded;
}

class _FavoriteAttempt {
  _FavoriteAttempt(this.session, this.gallery, this.previousCategory, this.target, this.statsVersion);

  final FavoriteSession session;
  final GalleryUrl gallery;
  final int? previousCategory;
  final FavoritePopupValue target;
  final int statsVersion;
  FavoriteWriteItem? resolved;
}
