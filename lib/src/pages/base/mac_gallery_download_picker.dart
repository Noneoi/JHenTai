import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../model/gallery.dart';
import '../../model/jh_layout.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../setting/download_setting.dart';
import '../../setting/style_setting.dart';
import '../../setting/user_setting.dart';
import '../../utils/route_util.dart';
import '../../widget/eh_download_dialog.dart';
import '../../widget/eh_gallery_collection.dart';
import '../../widget/loading_state_indicator.dart';
import '../layout/home_tab_scope.dart';
import 'base_page_logic.dart';

typedef _DownloadOptions = ({String group, bool downloadOriginalImage});
typedef _SelectedRow = ({Gallery row, GalleryDownloadCandidate snapshot});
typedef _LayoutDraft = ({LayoutMode layout, int epoch, Map<int, _SelectedRow> rows});

class MacGalleryDownloadPicker extends StatefulWidget {
  const MacGalleryDownloadPicker({super.key, required this.logic, required this.results});

  final BasePageLogic logic;
  final Widget Function(GalleryCardBuilder? decorateCard) results;

  @override
  State<MacGalleryDownloadPicker> createState() => _MacGalleryDownloadPickerState();
}

class _MacGalleryDownloadPickerState extends State<MacGalleryDownloadPicker> {
  static final _layoutDrafts = Expando<_LayoutDraft>();
  LayoutMode _layout = styleSetting.actualLayout;
  final _selected = <int, _SelectedRow>{};
  final _focus = FocusNode();
  Object? _session;
  CancelToken? _operation;
  DialogRoute<_DownloadOptions>? _dialog;
  ValueListenable<String?>? _homeTab;
  VoidCallback? _unwatchRoute;
  GalleryDownloadGroupChoice? _group;
  bool _original = false;
  List<GallerySelectionEnqueueItem>? _report;
  final _counts = <GallerySelectionEnqueueStatus, int>{};
  DateTime? _retryAfter;

  BasePageLogic get logic => widget.logic;
  bool get _onTab => _homeTab == null || _homeTab!.value == logic.state.route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tab = HomeTabScope.of(context);
    if (tab != _homeTab) {
      _homeTab?.removeListener(_tabChanged);
      _homeTab = tab;
      _homeTab?.addListener(_tabChanged);
      _tabChanged();
    }
    final draft = _layoutDrafts[logic];
    if (_session == null && _onTab && draft != null && draft.layout == styleSetting.actualLayout && draft.epoch == logic.gallerySelectionEpoch.value) {
      _layoutDrafts[logic] = null;
      if (draft.rows.entries.every(_sameRow)) {
        _start();
        if (_session != null) {
          _selected.addAll(draft.rows);
        }
      }
    }
  }

  @override
  void deactivate() {
    // A home resize rebuilds its navigators. A replacement displaying the same loaded rows
    // can claim the checkmarks during this frame. Operations and dialogs stay with their source.
    if (_session != null && _operation == null && _report == null && _selected.isNotEmpty && _layout != styleSetting.actualLayout) {
      final source = logic;
      final draft = (layout: styleSetting.actualLayout, epoch: source.gallerySelectionEpoch.value, rows: Map.of(_selected));
      _layoutDrafts[source] = draft;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_layoutDrafts[source] == draft) {
          _layoutDrafts[source] = null;
        }
      });
    }
    super.deactivate();
  }

  @override
  void didUpdateWidget(MacGalleryDownloadPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.logic != logic) {
      oldWidget.logic.gallerySelectionEpoch.removeListener(_end);
      _reset();
    }
  }

  void _tabChanged() {
    if (!_onTab) {
      _end();
    }
  }

  void _start() {
    final route = ModalRoute.of(context);
    if (_session != null || !_onTab || (route != null && !isRouteVisible(route)) || logic.state.refreshState == LoadingState.loading) {
      return;
    }
    final session = Object();
    setState(() => _session = session);
    logic.gallerySelectionEpoch.addListener(_end);
    if (route != null) {
      final unwatch = RouteDepartureObserver.watchPageVisibility(route, (visible) {
        if (!visible) {
          _end();
        }
      });
      if (_session != session) {
        unwatch();
        return;
      }
      _unwatchRoute = unwatch;
    }
    _focus.requestFocus();
  }

  void _reset() {
    _session = null;
    _unwatchRoute?.call();
    _unwatchRoute = null;
    logic.gallerySelectionEpoch.removeListener(_end);
    _operation?.cancel();
    _operation = null;
    final dialog = _dialog;
    _dialog = null;
    if (dialog != null) {
      // Navigation may be in progress. Dismiss only the confirmation owned by this source.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.isActive) {
          dialog.navigator?.removeRoute(dialog);
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    _selected.clear();
    _group = null;
    _report = null;
    _counts.clear();
    _retryAfter = null;
  }

  void _end() {
    if (_session == null) {
      return;
    }
    _reset();
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {});
        }
      });
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _homeTab?.removeListener(_tabChanged);
    _reset();
    _focus.dispose();
    super.dispose();
  }

  bool _rowIsCurrent(int position, Gallery row) {
    final index = position - logic.state.firstGalleryIndex;
    final loaded = logic.state.galleries;
    return index >= 0 && index < loaded.length && identical(loaded[index], row) && !row.blockedByLocalRules;
  }

  bool _sameRow(MapEntry<int, _SelectedRow> entry) {
    final selected = entry.value;
    return _rowIsCurrent(entry.key, selected.row) && selected.row.galleryUrl.url == selected.snapshot.galleryUrl.url;
  }

  bool _validSelection(Object session) {
    if (!mounted || _session != session) {
      return false;
    }
    if (!_selected.entries.every(_sameRow)) {
      _end();
      return false;
    }
    return true;
  }

  void _toggle(int position, Gallery row) {
    if (_session == null || _dialog != null || _operation != null || _report != null || !_rowIsCurrent(position, row)) {
      return;
    }
    setState(() {
      if (identical(_selected[position]?.row, row)) {
        _selected.remove(position);
      } else {
        _selected[position] = (row: row, snapshot: GalleryDownloadCandidate.snapshot(row));
      }
    });
  }

  Future<void> _confirm() async {
    final session = _session;
    if (session == null || _selected.isEmpty || _report != null || _dialog != null || _operation != null || !_validSelection(session)) {
      return;
    }
    final choices = downloadSetting.captureGalleryDownloadGroups(galleryDownloadService.allGroups);
    final canChooseOriginal = userSetting.hasLoggedIn();
    final dialog = DialogRoute<_DownloadOptions>(
      context: context,
      builder: (_) => EHDownloadDialog(
        title: 'chooseGroup'.tr,
        currentGroup: choices.initialGroup,
        candidates: choices.groups,
        preferredGroups: downloadSetting.preferredGalleryGroups,
        showDownloadOriginalImageCheckBox: canChooseOriginal,
        downloadOriginalImage: canChooseOriginal && downloadSetting.downloadOriginalImageByDefault.value,
      ),
    );
    _dialog = dialog;
    final options = await Navigator.of(context, rootNavigator: true).push(dialog);
    if (!_validSelection(session)) {
      return;
    }
    _dialog = null;
    if (options == null) {
      return;
    }
    _group = choices.confirm(options.group);
    _original = options.downloadOriginalImage;
    await _submit(session, _selected.values.map((row) => row.snapshot));
  }

  Future<void> _submit(Object session, Iterable<GalleryDownloadCandidate> selection, {int? retryIndex}) async {
    if (_operation != null || !_validSelection(session) || (retryIndex != null && _report?[retryIndex].canRetry != true)) {
      return;
    }
    final token = CancelToken();
    setState(() => _operation = token);
    final result = await galleryDownloadService.enqueueGallerySelection(
      selection,
      group: _group!,
      downloadOriginalImage: _original,
      cancelToken: token,
    );
    if (!mounted || _session != session || _operation != token) {
      return;
    }
    setState(() {
      _operation = null;
      if (retryIndex == null) {
        _report = result.items.toList();
      } else {
        final previous = _report![retryIndex].status;
        _counts[previous] = _counts[previous]! - 1;
        _report![retryIndex] = result.items.single;
      }
      for (final item in result.items) {
        _counts.update(item.status, (count) => count + 1, ifAbsent: () => 1);
      }
      _retryAfter = (_counts[GallerySelectionEnqueueStatus.notSubmitted] ?? 0) > 0 ? result.retryAfter ?? _retryAfter : null;
    });
  }

  Widget _selectableCard(Gallery row, int index, Widget card) {
    if (row.blockedByLocalRules) {
      return IgnorePointer(child: ExcludeFocus(child: card));
    }
    final position = logic.state.firstGalleryIndex + index;
    final selected = identical(_selected[position]?.row, row);
    final colors = Theme.of(context).colorScheme;
    return Stack(children: [
      ExcludeSemantics(child: ExcludeFocus(child: IgnorePointer(child: card))),
      Positioned.fill(
        child: Semantics(
          checked: selected,
          label: '${row.title} · GID ${row.gid}',
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('gallery-download-row-$position-${row.gid}'),
              onTap: () => _toggle(position, row),
              child: Align(
                alignment: AlignmentDirectional.topStart,
                child: Container(
                  margin: const EdgeInsets.all(5),
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(color: selected ? colors.primary : colors.surface, borderRadius: BorderRadius.circular(6)),
                  child: Icon(selected ? Icons.check_box : Icons.check_box_outline_blank, color: selected ? colors.onPrimary : colors.onSurface),
                ),
              ),
            ),
          ),
        ),
      ),
    ]);
  }

  void _stop() {
    final token = _operation;
    if (token != null && !token.isCancelled) {
      setState(token.cancel);
    }
  }

  @override
  Widget build(BuildContext context) {
    _layout = styleSetting.actualLayout;
    final session = _session;
    final report = _report;
    final busy = _operation != null;
    final close = MaterialLocalizations.of(context).closeButtonTooltip;
    return CallbackShortcuts(
      bindings: {
        if (session != null) const SingleActivator(LogicalKeyboardKey.escape): busy ? _stop : _end,
      },
      child: Focus(
        focusNode: _focus,
        skipTraversal: true,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (session != null || logic.state.galleries.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (session == null)
                  TextButton.icon(
                    key: const ValueKey('gallery-download-select'),
                    onPressed: logic.state.refreshState == LoadingState.loading ? null : _start,
                    icon: const Icon(Icons.checklist),
                    label: Text('selectGalleriesForDownload'.tr),
                  )
                else if (busy) ...[
                  const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  Text('addingToDownloads'.tr),
                  TextButton(onPressed: _operation!.isCancelled ? null : _stop, child: Text('stopUnsubmittedDownloads'.tr)),
                ] else ...[
                  if (report == null) ...[
                    Text('downloadSelectedCount'.trParams({'count': '${_selected.length}'})),
                    TextButton.icon(
                      key: const ValueKey('gallery-download-confirm'),
                      onPressed: _selected.isEmpty ? null : _confirm,
                      icon: const Icon(Icons.file_download_outlined),
                      label: Text('download'.tr),
                    ),
                  ] else
                    Text('downloadQueueResults'.tr, style: Theme.of(context).textTheme.titleSmall),
                  IconButton(tooltip: close, onPressed: _end, icon: const Icon(Icons.close)),
                ],
              ]),
            ),
          if (report != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Semantics(
                liveRegion: true,
                child: Text('galleryQueueCounts'.trParams({
                  for (final status in GallerySelectionEnqueueStatus.values) status.name: '${_counts[status] ?? 0}',
                })),
              ),
            ),
          if (_retryAfter case final until? when report != null && until.isAfter(DateTime.now()))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text('galleryLookupPausedUntil'.trParams({'time': _formatTime(until)})),
            ),
          Expanded(
            child: report != null
                ? ListView.separated(
                    key: const PageStorageKey('gallery-download-results'),
                    itemCount: report.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, index) {
                      final item = report[index];
                      return ListTile(
                        key: ValueKey('gallery-download-result-$index-${item.gallery.gid}'),
                        title: Text(item.gallery.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text('GID ${item.gallery.gid} · ${_resultLabel(item)}'),
                        trailing: item.canRetry
                            ? IconButton(
                                tooltip: 'retryGallerySubmission'.tr,
                                icon: const Icon(Icons.refresh),
                                onPressed: busy ? null : () => _submit(session!, [item.gallery], retryIndex: index),
                              )
                            : null,
                      );
                    },
                  )
                : busy
                    ? const SizedBox.shrink()
                    : widget.results(session == null ? null : _selectableCard),
          ),
        ]),
      ),
    );
  }

  String _formatTime(DateTime until) {
    final local = until.toLocal();
    final strings = MaterialLocalizations.of(context);
    return '${strings.formatShortDate(local)} ${strings.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
  }

  String _resultLabel(GallerySelectionEnqueueItem item) => switch (item.status) {
        GallerySelectionEnqueueStatus.queued => 'addedToDownloads'.tr,
        GallerySelectionEnqueueStatus.alreadyExists => 'alreadyInDownloads'.tr,
        GallerySelectionEnqueueStatus.duplicate => 'duplicateGallerySelection'.tr,
        GallerySelectionEnqueueStatus.notSubmitted => 'galleryNotSubmitted'.tr,
        GallerySelectionEnqueueStatus.failed => switch (item.failure) {
            GallerySelectionEnqueueFailure.invalidSelection => 'gallerySelectionInvalid'.tr,
            GallerySelectionEnqueueFailure.metadataUnavailable => 'galleryMetadataFailed'.tr,
            _ => 'galleryQueueWriteFailed'.tr,
          },
      };
}
