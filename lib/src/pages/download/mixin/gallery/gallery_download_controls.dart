import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../../config/ui_config.dart';
import '../../../../model/gallery_read_progress.dart';
import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../service/log.dart';
import '../../../../widget/eh_download_dialog.dart';
import 'gallery_download_page_logic_mixin.dart';
import 'gallery_download_selection.dart';

class GalleryDownloadFocusTarget extends StatelessWidget {
  const GalleryDownloadFocusTarget({super.key, required this.onActivate, required this.child});

  final VoidCallback onActivate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Focus(
      onKeyEvent: (node, event) {
        if (node.hasPrimaryFocus &&
            event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.space)) {
          onActivate();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Builder(
          builder: (context) => DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: Focus.of(context).hasPrimaryFocus ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2) : null,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: child,
              )),
    );
  }
}

class GalleryDownloadActivityLabel extends StatelessWidget {
  const GalleryDownloadActivityLabel({super.key, required this.service, required this.gid, required this.style});

  final GalleryDownloadService service;
  final int gid;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => GetBuilder<GalleryDownloadService>(
        id: '${service.galleryDownloadActivityId}::$gid',
        builder: (_) {
          final label = switch (service.galleryDownloadActivity(gid)) {
            GalleryDownloadActivity.active => 'galleryActivityActive',
            GalleryDownloadActivity.waiting => 'galleryActivityWaiting',
            GalleryDownloadActivity.idle => 'galleryActivityIdle',
            GalleryDownloadActivity.paused => 'paused',
            _ => null,
          };
          if (label == null) {
            return const SizedBox.shrink();
          }
          return Tooltip(
            message: label.tr,
            triggerMode: TooltipTriggerMode.manual,
            excludeFromSemantics: true,
            child: Text(label.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
          );
        },
      );
}

class GalleryTransferButton extends StatelessWidget {
  const GalleryTransferButton({super.key, required this.gallery, required this.service, required this.grid, required this.interactive});

  final GalleryDownloadInfo gallery;
  final GalleryDownloadService service;
  final bool grid;
  final bool interactive;

  @override
  Widget build(BuildContext context) => GetBuilder<GalleryDownloadService>(
        id: '${service.galleryDownloadActivityId}::${gallery.gid}',
        builder: (_) {
          final status = gallery.downloadProgress.downloadStatus;
          final color = grid ? UIConfig.downloadPageGridTextColor : UIConfig.resumePauseButtonColor(context);
          if (status == DownloadStatus.downloaded) {
            return Icon(Icons.done, size: grid ? 24 : 26, color: color, semanticLabel: 'downloaded'.tr);
          }
          if (status != DownloadStatus.paused && status != DownloadStatus.downloading) {
            return Icon(Icons.info_outline, size: grid ? 24 : 26, color: color, semanticLabel: 'galleryDownloadIncomplete'.tr);
          }
          final active = service.galleryDownloadActivity(gallery.gid) == GalleryDownloadActivity.active;
          final paused = status == DownloadStatus.paused;
          final icon = Icon(paused ? Icons.play_arrow : Icons.pause, size: grid ? 24 : 26, color: color);
          Widget child = icon;
          if (active) {
            final speed = GetBuilder<GalleryDownloadService>(
              id: '${service.galleryDownloadSpeedComputerId}::${gallery.gid}',
              builder: (_) => Text(
                gallery.speedComputer.speed,
                maxLines: 1,
                style: TextStyle(
                  fontSize: grid ? UIConfig.downloadPageGridViewSpeedTextSize : UIConfig.downloadPageCardTextSize,
                  color: grid ? color : UIConfig.downloadPageCardTextColor(context),
                ),
              ),
            );
            child = grid ? speed : Column(mainAxisSize: MainAxisSize.min, children: [icon, speed]);
          }
          if (!interactive) {
            return child;
          }
          return IconButton(
            key: ValueKey('gallery-transfer-${gallery.gid}'),
            tooltip: (paused ? 'resume' : 'pause').tr,
            style: IconButton.styleFrom(
              minimumSize: const Size.square(44),
              visualDensity: VisualDensity.standard,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () {
              if (!identical(service.galleryDownloadInfos[gallery.gid], gallery)) {
                return;
              }
              switch (gallery.downloadProgress.downloadStatus) {
                case DownloadStatus.paused:
                  service.resumeDownloadGallery(gallery);
                case DownloadStatus.downloading:
                  service.pauseDownloadGallery(gallery);
                default:
                  break;
              }
            },
            icon: child,
          );
        },
      );
}

class GalleryDownloadFilterBar extends StatelessWidget {
  const GalleryDownloadFilterBar({super.key, required this.logic, required this.empty, this.enabled = true});

  final GalleryDownloadPageLogicMixin logic;
  final bool empty;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: LayoutBuilder(builder: (context, constraints) {
        final halfWidth = (constraints.maxWidth - 12) / 2;
        final fieldWidth = halfWidth >= MediaQuery.textScalerOf(context).scale(180)
            ? math.min(halfWidth, 300.0)
            : constraints.maxWidth;
        return Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: fieldWidth,
              child: _filter<DownloadStatus>(
                key: const ValueKey('download-status-filter'),
                label: 'downloadTaskStatus'.tr,
                value: logic.statusFilter,
                onChanged: logic.setStatusFilter,
                options: {
                  null: 'allDownloadStatuses'.tr,
                  for (final status in [DownloadStatus.downloading, DownloadStatus.paused, DownloadStatus.downloaded]) status: status.name.tr,
                },
              ),
            ),
            SizedBox(
              width: fieldWidth,
              child: _filter<GalleryReadStatus>(
                key: const ValueKey('download-read-status-filter'),
                label: 'downloadReadingStatus'.tr,
                value: logic.readStatusFilter,
                onChanged: logic.setReadStatusFilter,
                options: {
                  null: 'allDownloadStatuses'.tr,
                  GalleryReadStatus.noRecord: 'downloadNoReadingRecord'.tr,
                  GalleryReadStatus.inProgress: 'downloadReadingInProgress'.tr,
                  GalleryReadStatus.lastPage: 'downloadLastOnFinalPage'.tr,
                },
              ),
            ),
            if (empty) Semantics(liveRegion: true, child: Text(logic.hasActiveGalleryFilter ? 'noMatchingDownloads'.tr : 'noData'.tr)),
          ],
        );
      }),
    );
  }

  Widget _filter<T>({required Key key, required String label, required T? value, required ValueChanged<T?> onChanged, required Map<T?, String> options}) {
    return DropdownButtonFormField<T>(
      key: key,
      initialValue: value,
      isDense: false,
      isExpanded: true,
      itemHeight: null,
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), isDense: true),
      onChanged: enabled ? onChanged : null,
      selectedItemBuilder: (_) => [for (final option in options.entries) option.key == value ? Text(option.value) : const SizedBox.shrink()],
      items: [for (final option in options.entries) DropdownMenuItem(value: option.key, child: Text(option.value))],
    );
  }
}

class GalleryLastReadPage extends StatelessWidget {
  const GalleryLastReadPage({super.key, required this.pageIndex, required this.pageCount, required this.color});

  final int pageIndex;
  final int pageCount;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final page = pageIndex + 1;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.menu_book_outlined, size: 14, color: color),
        const SizedBox(width: 4),
        Text(
          '$page/$pageCount',
          semanticsLabel: 'downloadLastReadPage'.trParams({'page': '$page', 'total': '$pageCount'}),
          style: TextStyle(fontSize: 12, color: color),
        ),
      ],
    );
  }
}

class GalleryDownloadBatchBar extends StatefulWidget {
  const GalleryDownloadBatchBar({super.key, required this.logic, this.openGroups, this.onGroupChanged});

  final GalleryDownloadPageLogicMixin logic;
  final List<String>? openGroups;
  final ValueChanged<String>? onGroupChanged;

  @override
  State<GalleryDownloadBatchBar> createState() => _GalleryDownloadBatchBarState();
}

class _GalleryDownloadBatchBarState extends State<GalleryDownloadBatchBar> {
  bool busy = false;

  @override
  Widget build(BuildContext context) {
    final logic = widget.logic;
    final selectedCount = logic.multiSelectDownloadPageState.selectedGids.length;
    final scope = Row(
      children: [
        const Icon(Icons.folder_outlined, size: 18),
        const SizedBox(width: 6),
        Expanded(flex: 2, child: _groupSelector()),
        const SizedBox(width: 8),
        Flexible(
          child: Semantics(liveRegion: true, child: Text('downloadSelectedCount'.trParams({'count': '$selectedCount'}))),
        ),
      ],
    );
    final close = IconButton(
      tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
      icon: const Icon(Icons.close),
      onPressed: logic.exitSelectMode,
    );
    final actions = Wrap(
      children: [
        IconButton(
          key: const ValueKey('download-select-all'),
          tooltip: MaterialLocalizations.of(context).selectAllButtonLabel,
          icon: const Icon(Icons.done_all),
          onPressed: !busy && logic.canSelectAllGalleries ? logic.selectAllItem : null,
        ),
        for (final (action, icon, label) in [
          (GalleryBatchAction.resume, Icons.play_arrow, 'resume'),
          (GalleryBatchAction.pause, Icons.pause, 'pause'),
          (GalleryBatchAction.reDownload, Icons.refresh, 'reDownload'),
          (GalleryBatchAction.changeGroup, Icons.drive_file_move_outline, 'changeGroup'),
          (GalleryBatchAction.delete, Icons.delete_outline, 'delete'),
        ])
          IconButton(
            key: ValueKey('download-batch-${action.name}'),
            tooltip: label.tr,
            icon: Icon(icon),
            onPressed: !busy && logic.canBatchAction(action) ? () => _run(action, label.tr) : null,
          ),
      ],
    );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: LayoutBuilder(builder: (context, constraints) {
            if (constraints.maxWidth >= 600) {
              return Row(children: [Expanded(child: scope), const SizedBox(width: 12), actions, close]);
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [Expanded(child: scope), close]),
                actions
              ],
            );
          }),
        ),
      ),
    );
  }

  Widget _groupSelector() {
    final group = widget.logic.batchGroup;
    final groups = widget.openGroups;
    if (groups == null || groups.isEmpty) {
      final label = group ?? 'openDownloadGroup'.tr;
      return Tooltip(message: label, child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis));
    }
    return DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        key: const ValueKey('download-selection-group'),
        value: group,
        hint: Text('chooseGroup'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
        isExpanded: true,
        menuWidth: 320,
        onChanged: busy
            ? null
            : (value) {
                if (value != null) {
                  widget.onGroupChanged!(value);
                }
              },
        items: [
          for (final name in groups)
            DropdownMenuItem(
              value: name,
              child: Tooltip(message: name, child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ),
        ],
      ),
    );
  }

  Future<void> _run(GalleryBatchAction action, String label) async {
    final logic = widget.logic;
    final messenger = ScaffoldMessenger.of(context);
    final snapshot = logic.captureBatchAction(action);
    if (snapshot == null) {
      _feedback(messenger, 'downloadSelectionChanged'.tr);
      return;
    }
    setState(() => busy = true);
    try {
      final params = {'count': '${snapshot.count}', 'group': snapshot.group};
      String? newGroup;
      if (action == GalleryBatchAction.changeGroup) {
        final result = await Get.dialog<({String group, bool downloadOriginalImage})>(EHDownloadDialog(
          title: '$label · ${'downloadSelectedCount'.trParams(params)}',
          currentGroup: snapshot.group,
          candidates: logic.downloadService.allGroups,
        ));
        if (result == null || result.group == snapshot.group) {
          return;
        }
        newGroup = result.group;
      } else if (action == GalleryBatchAction.delete || action == GalleryBatchAction.reDownload) {
        final deleting = action == GalleryBatchAction.delete;
        final message = (deleting ? 'deleteSelectedDownloads' : 'reDownloadSelectedDownloads').trParams(params);
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            scrollable: true,
            title: Text(label),
            content: Text(deleting && snapshot.hasUpdatingDependent ? '$message\n\n${'deleteUpdatingDependentHint'.tr}' : message),
            actions: [
              TextButton(autofocus: true, onPressed: () => Navigator.pop(context), child: Text('cancel'.tr)),
              TextButton(onPressed: () => Navigator.pop(context, true), child: Text(label)),
            ],
          ),
        );
        if (confirmed != true) {
          return;
        }
      }
      if (!mounted) {
        _feedback(messenger, 'downloadSelectionChanged'.tr);
        return;
      }
      final result = await logic.applyBatchAction(snapshot, newGroup: newGroup);
      _feedback(messenger, result == GalleryBatchResult.stale ? 'downloadSelectionChanged'.tr : 'downloadAffectedCount'.trParams(params));
    } catch (error, stack) {
      log.error('Download batch action ${action.name} failed', error, stack);
      _feedback(messenger, 'operationFailed'.tr);
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  void _feedback(ScaffoldMessengerState messenger, String message) {
    if (messenger.mounted) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text(message), showCloseIcon: true));
    }
  }
}
