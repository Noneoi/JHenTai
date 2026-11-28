import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';

import '../service/gallery_download/gallery_download_service.dart';

/// A gallery menu and its dialog can live in different navigators on desktop.
Future<void> showGalleryRepairDialog(
  BuildContext source, {
  required GalleryDownloadService service,
  required GalleryDownloadInfo gallery,
  required bool Function() isInScope,
  required VoidCallback Function(VoidCallback) listenToScope,
}) async {
  if (!source.mounted || !isInScope()) {
    return;
  }
  final navigator = Navigator.of(source, rootNavigator: true);
  if (!_openRepairDialogs.add(navigator)) {
    return;
  }
  try {
    final sourceRoute = ModalRoute.of(source);
    await showDialog<void>(
      context: source,
      builder: (_) => _GalleryRepairDialog(
        service: service,
        gallery: gallery,
        isInScope: () => source.mounted && (sourceRoute?.isActive ?? true) && isInScope(),
        listenToScope: listenToScope,
      ),
    );
  } finally {
    _openRepairDialogs.remove(navigator);
  }
}

final _openRepairDialogs = <NavigatorState>{};

enum _RepairStep { checking, review, repairing, result, error, stale }

extension on GalleryRepairIssueKind {
  String get countKey => switch (this) {
        GalleryRepairIssueKind.missing => 'galleryRepairMissingCount',
        GalleryRepairIssueKind.empty => 'galleryRepairEmptyCount',
        GalleryRepairIssueKind.interrupted => 'galleryRepairInterruptedCount',
      };

  String get pageKey => switch (this) {
        GalleryRepairIssueKind.missing => 'galleryRepairMissingPage',
        GalleryRepairIssueKind.empty => 'galleryRepairEmptyPage',
        GalleryRepairIssueKind.interrupted => 'galleryRepairInterruptedPage',
      };
}

class _GalleryRepairDialog extends StatefulWidget {
  const _GalleryRepairDialog({
    required this.service,
    required this.gallery,
    required this.isInScope,
    required this.listenToScope,
  });

  final GalleryDownloadService service;
  final GalleryDownloadInfo gallery;
  final bool Function() isInScope;
  final VoidCallback Function(VoidCallback) listenToScope;

  @override
  State<_GalleryRepairDialog> createState() => _GalleryRepairDialogState();
}

class _GalleryRepairDialogState extends State<_GalleryRepairDialog> {
  final _scroll = ScrollController();
  late final List<VoidCallback> _removeListeners;
  _RepairStep _step = _RepairStep.checking;
  GalleryRepairCheck? _check;
  GalleryRepairResult? _result;
  Set<int> _failedPages = const {};
  final _issueCounts = <GalleryRepairIssueKind, int>{};
  int _processed = 0;
  CancelToken? _cancelToken;
  bool _leaving = false;
  ModalRoute<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    final service = widget.service;
    _removeListeners = [
      widget.listenToScope(_scopeChanged),
      service.addListenerId(service.galleryCountChangedId, _scopeChanged),
      service.addListenerId('${service.galleryDownloadProgressId}::${widget.gallery.gid}', _scopeChanged),
    ];
    _checkFiles();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A reader or other page may be pushed above this dialog by a shortcut.
    _route = ModalRoute.of(context);
    if (_route?.isCurrent == false && !_leaving) {
      _invalidate();
    }
  }

  @override
  void dispose() {
    _leaving = true;
    _cancelToken?.cancel();
    for (final remove in _removeListeners) {
      remove();
    }
    _scroll.dispose();
    super.dispose();
  }

  void _invalidate() {
    _step = _RepairStep.stale;
    _check = null;
    _result = null;
    _cancelToken?.cancel();
  }

  void _scopeChanged() {
    if (!_leaving && mounted && _step != _RepairStep.stale && !widget.isInScope()) {
      _invalidate();
      // Layout changes may invalidate the original card during a build.
      if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_leaving) {
            setState(() {});
          }
        });
      } else {
        setState(() {});
      }
    }
  }

  bool get _canContinue {
    _scopeChanged();
    if (_route?.isCurrent == false) {
      _invalidate();
    }
    return mounted && !_leaving && _step != _RepairStep.stale;
  }

  void _scrollToStart() {
    if (_scroll.hasClients) {
      _scroll.jumpTo(0);
    }
  }

  void _checkAgain() {
    if (!_canContinue || _step == _RepairStep.checking || _step == _RepairStep.repairing) {
      return;
    }
    _scrollToStart();
    setState(() {
      _step = _RepairStep.checking;
      _check = null;
      _result = null;
      _failedPages = const {};
    });
    _checkFiles();
  }

  Future<void> _checkFiles() async {
    if (!_canContinue) {
      return;
    }
    try {
      final check = await widget.service.checkGalleryRepair(widget.gallery);
      if (_canContinue) {
        setState(() {
          _step = _RepairStep.review;
          _showCheck(check);
        });
      }
    } on Exception {
      if (_canContinue) {
        setState(() => _step = _RepairStep.error);
      }
    }
  }

  void _showCheck(GalleryRepairCheck? check) {
    _check = check;
    _issueCounts.clear();
    for (final issue in check?.issues ?? const <GalleryRepairIssue>[]) {
      _issueCounts[issue.kind] = (_issueCounts[issue.kind] ?? 0) + 1;
    }
  }

  Future<void> _repair() async {
    final check = _check;
    if (!_canContinue || _step != _RepairStep.review || check == null || check.status != GalleryRepairCheckStatus.checked || check.issues.isEmpty) {
      return;
    }
    _scrollToStart();
    final token = CancelToken();
    setState(() {
      _step = _RepairStep.repairing;
      _cancelToken = token;
      _processed = 0;
    });
    try {
      final result = await widget.service.repairGalleryPages(
        check,
        cancelToken: token,
        onProgress: (progress) {
          if (_canContinue && _step == _RepairStep.repairing) {
            setState(() => _processed = progress.processedPages);
          }
        },
      );
      if (_canContinue) {
        setState(() {
          _step = _RepairStep.result;
          _result = result;
          _failedPages = result.failedPageNumbers.toSet();
          _showCheck(result.verification);
        });
      }
    } on Exception {
      if (_canContinue) {
        setState(() => _step = _RepairStep.error);
      }
    } finally {
      _cancelToken = null;
    }
  }

  void _stop() {
    final token = _cancelToken;
    if (token != null && !token.isCancelled) {
      setState(token.cancel);
    }
  }

  String? _checkProblem(GalleryRepairCheckStatus? status) => switch (status) {
        GalleryRepairCheckStatus.directoryUnavailable => 'galleryRepairDirectoryUnavailable',
        GalleryRepairCheckStatus.ioError => 'galleryRepairIoError',
        GalleryRepairCheckStatus.taskChanged => 'galleryRepairTaskChanged',
        GalleryRepairCheckStatus.busy => 'galleryRepairBusy',
        GalleryRepairCheckStatus.checked || null => null,
      };

  String? _resultNotice(GalleryRepairResultStatus status) => switch (status) {
        GalleryRepairResultStatus.cancelled => 'galleryRepairStopped',
        GalleryRepairResultStatus.directoryUnavailable => 'galleryRepairDirectoryUnavailable',
        GalleryRepairResultStatus.ioError => _check?.status == GalleryRepairCheckStatus.checked ? 'galleryRepairSaveError' : 'galleryRepairIoError',
        GalleryRepairResultStatus.taskChanged => 'galleryRepairTaskChanged',
        GalleryRepairResultStatus.busy => 'galleryRepairBusy',
        GalleryRepairResultStatus.alreadyUsed => 'galleryRepairAlreadyUsed',
        GalleryRepairResultStatus.completed => null,
      };

  List<String> _messages() {
    switch (_step) {
      case _RepairStep.checking:
        return ['galleryRepairChecking'.tr];
      case _RepairStep.repairing:
        final total = _check!.issues.length;
        if (_cancelToken!.isCancelled) {
          return ['galleryRepairStopping'.tr];
        }
        return [
          _processed == total ? 'galleryRepairVerifying'.tr : 'galleryRepairProgress'.trParams({'done': '$_processed', 'count': '$total'})
        ];
      case _RepairStep.stale:
        return ['galleryRepairTaskChanged'.tr];
      case _RepairStep.error:
        return ['operationFailed'.tr, if (_check != null) 'galleryRepairUnverified'.tr];
      case _RepairStep.review:
      case _RepairStep.result:
        final check = _check;
        final result = _result;
        final notice = result == null ? null : _resultNotice(result.status);
        final problem = _checkProblem(check?.status);
        return [
          if (notice != null) notice.tr,
          if (problem != null && problem != notice) problem.tr,
          if (result != null && check?.status != GalleryRepairCheckStatus.checked) 'galleryRepairUnverified'.tr,
          if (check != null && check.status == GalleryRepairCheckStatus.checked) ...[
            if (result != null)
              'galleryRepairVerified'.trParams({
                'restored': '${result.restoredPageNumbers.length}',
                'present': '${result.alreadyPresentPageNumbers.length}',
                'failed': '${result.failedPageNumbers.length}',
              }),
            if (check.issues.isEmpty)
              'galleryRepairHealthy'.trParams({'count': '${check.pageCount}'}),
          ],
        ];
    }
  }

  Widget _buildIssueCounts() {
    final labels = [
      for (final kind in GalleryRepairIssueKind.values)
        if (_issueCounts.containsKey(kind)) kind.countKey.trParams({'count': '${_issueCounts[kind]}'}),
    ];
    return Semantics(
      container: true,
      liveRegion: true,
      excludeSemantics: true,
      label: labels.join(' · '),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        children: [for (final label in labels) Text(label)],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final check = _check;
    final reviewing = _step == _RepairStep.review;
    final repairing = _step == _RepairStep.repairing;
    final showIssues = (reviewing || _step == _RepairStep.result) && check?.status == GalleryRepairCheckStatus.checked && check!.issues.isNotEmpty;
    final canRepair = reviewing && showIssues;
    final resumeOnly = canRepair && _issueCounts[GalleryRepairIssueKind.interrupted] == check.issues.length;
    final canRetry = _step == _RepairStep.error ||
        (reviewing && check?.status != GalleryRepairCheckStatus.checked) ||
        (_step == _RepairStep.result &&
            (_result!.status != GalleryRepairResultStatus.completed || check?.status != GalleryRepairCheckStatus.checked || showIssues));
    final theme = Theme.of(context);

    return PopScope<void>(
      canPop: !repairing,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _leaving = true;
          _cancelToken?.cancel();
        } else if (repairing) {
          _stop();
        }
      },
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: PrimaryScrollController(
            controller: _scroll,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: CustomScrollView(
                    primary: true,
                    shrinkWrap: true,
                    semanticChildCount: showIssues ? check.issues.length : null,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(header: true, child: Text('galleryRepairTitle'.tr, style: theme.textTheme.titleLarge)),
                            const SizedBox(height: 4),
                            Text(widget.gallery.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
                            const SizedBox(height: 12),
                            for (final message in _messages())
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Semantics(container: true, liveRegion: true, child: Text(message)),
                              ),
                            if (showIssues)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: _buildIssueCounts(),
                              ),
                            if (_step == _RepairStep.checking || repairing)
                              LinearProgressIndicator(
                                value: repairing && _processed < check!.issues.length ? _processed / check.issues.length : null,
                              ),
                          ],
                        ),
                      ),
                      if (showIssues)
                        SliverList.builder(
                          itemCount: check.issues.length,
                          itemBuilder: (_, index) {
                            final issue = check.issues[index];
                            final page = issue.kind.pageKey.trParams({'page': '${issue.pageNumber}'});
                            final outcome = _failedPages.contains(issue.pageNumber) ? 'galleryRepairUnrestored' : 'galleryRepairNewIssue';
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Text(_result == null ? page : '$page · ${outcome.tr}'),
                            );
                          },
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                OverflowBar(
                  alignment: MainAxisAlignment.spaceBetween,
                  spacing: 8,
                  children: [
                    if (repairing)
                      TextButton(autofocus: true, onPressed: _cancelToken!.isCancelled ? null : _stop, child: Text('stop'.tr))
                    else
                      TextButton(
                        autofocus: true,
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(canRepair || _step == _RepairStep.checking ? 'cancel'.tr : 'galleryRepairClose'.tr),
                      ),
                    if (canRepair)
                      FilledButton(
                        onPressed: _repair,
                        child: Text(
                          (resumeOnly ? 'galleryRepairResume' : 'galleryRepairConfirm').trParams({'count': '${check.issues.length}'}),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    if (canRetry) FilledButton(onPressed: _checkAgain, child: Text('galleryRepairRetry'.tr)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
