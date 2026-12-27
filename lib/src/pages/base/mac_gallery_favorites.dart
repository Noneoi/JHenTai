import 'dart:async';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../config/ui_config.dart';
import '../../model/gallery.dart';
import '../../model/gallery_url.dart';
import '../../network/eh_request.dart';
import '../../service/favorite_write_service.dart';
import '../../setting/favorite_setting.dart';
import '../../setting/style_setting.dart';
import '../../utils/route_util.dart';
import '../../widget/loading_state_indicator.dart';
import '../favorite/favorite_page_logic.dart';
import '../layout/home_tab_scope.dart';
import 'base_page_logic.dart';

typedef FavoriteListTarget = ({Gallery row, GalleryUrl address, String title, int? position});

/// A card and a checked group use the same authenticated operation and result view.
Future<GalleryFavoriteAction?> showGalleryFavorites(
  BuildContext context, {
  required BasePageLogic logic,
  required List<FavoriteListTarget> selection,
  GalleryFavoriteAction? initialAction,
}) async {
  final service = ehRequest.favoriteWrites;
  final session = service.currentSession;
  final lastOperationWhenOpened = service.lastStartedOperation;
  final favoritePage = logic is FavoritePageLogic ? logic : null;
  final sourceFolder = logic.listedFavoriteFolder;
  final epoch = logic.gallerySelectionEpoch;
  final revision = epoch.value;
  final layout = styleSetting.actualLayout;
  final tab = HomeTabScope.of(context);
  final page = ModalRoute.of(context);
  final lifetime = CancelToken();

  bool sourceIsCurrent({bool opening = false}) =>
      context.mounted &&
      !logic.isClosed &&
      !lifetime.isCancelled &&
      service.currentSession == session &&
      epoch.value == revision &&
      styleSetting.actualLayout == layout &&
      (tab == null || tab.value == logic.state.route) &&
      logic.state.refreshState != LoadingState.loading &&
      selection.every((target) {
        if (target.row.blockedByLocalRules || target.row.galleryUrl.url != target.address.url) {
          return false;
        }
        final position = target.position;
        if (position == null) {
          return logic.visibleGalleries.contains(target.row);
        }
        // Each confirmed item may leave the visible folder while the remaining items are still being written.
        return !opening && favoritePage != null ? logic.isLoadedGalleryAt(position, target.row) : logic.isCurrentGalleryAt(position, target.row);
      });

  if (selection.isEmpty || !sourceIsCurrent(opening: true) || (page != null && !isRouteVisible(page))) {
    return null;
  }

  // All favorites can mix folders. Freeze the first listing for each address before
  // showing the dialog. Unmarked rows still use the authenticated popup without guessing a folder.
  final folders = <String, int>{};
  if (favoritePage != null && sourceFolder == null) {
    for (final target in selection) {
      if (target.row.favoriteTagIndex case final index?) {
        folders.putIfAbsent(target.address.url, () => index);
      }
    }
  }
  final expectedFolders = Map<String, int>.unmodifiable(folders);
  late final DialogRoute<GalleryFavoriteAction> dialog;
  void leave() {
    if (lifetime.isCancelled) {
      return;
    }
    lifetime.cancel();
    // The navigator may be installing the replacement page right now.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (dialog.isActive) {
        dialog.navigator?.removeRoute(dialog);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void onTab() {
    if (tab?.value != logic.state.route) {
      leave();
    }
  }

  bool canStart() => dialog.isCurrent && sourceIsCurrent();
  late final addresses = selection.map((target) => target.address.url).toSet();
  // Index repeated listings only on the first confirmed change, while the source is still current.
  late final listings = groupBy(logic.visibleGalleries.where((row) => addresses.contains(row.galleryUrl.url)), (row) => row.galleryUrl.url);
  void applyConfirmed(FavoriteGalleryChange change) {
    final item = change.item;
    final address = item.gallery.url;
    if (change.session != session || change.operation <= lastOperationWhenOpened || !item.isConfirmed || !addresses.contains(address) || !canStart()) {
      return;
    }
    var changed = false;
    for (final row in listings[address] ?? const <Gallery>[]) {
      if (row.galleryUrl.url == address && (row.favoriteTagIndex != item.category || row.favoriteTagName != item.categoryName)) {
        row.favoriteTagIndex = item.category;
        row.favoriteTagName = item.categoryName;
        changed = true;
      }
    }
    if (changed) {
      logic.update();
    }
  }

  dialog = DialogRoute<GalleryFavoriteAction>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _GalleryFavoritesDialog(
      service: service,
      session: session,
      selection: selection,
      sourceFolder: sourceFolder,
      expectedFolders: expectedFolders,
      initialAction: initialAction,
      lifetime: lifetime,
      canStart: canStart,
      leaveSource: leave,
    ),
  );
  final unwatch = page == null
      ? null
      : RouteDepartureObserver.watchPageVisibility(page, (visible) {
          if (!visible) {
            leave();
          }
        });
  final credentials = ever(ehRequest.favoriteSessionRevision, (_) => leave());
  // A favorites controller also observes confirmations from details and other result lists.
  final confirmed = favoritePage == null ? service.changes.listen(applyConfirmed) : null;
  epoch.addListener(leave);
  tab?.addListener(onTab);
  try {
    return lifetime.isCancelled ? null : await Navigator.of(context, rootNavigator: true).push(dialog);
  } finally {
    lifetime.cancel();
    unwatch?.call();
    credentials.dispose();
    epoch.removeListener(leave);
    tab?.removeListener(onTab);
    unawaited(confirmed?.cancel());
  }
}

enum GalleryFavoriteAction {
  setCategory('chooseFavoriteFolder'),
  add('addToFavoriteFolder'),
  move('moveToFavoriteFolder'),
  remove('removeFromFavorites');

  const GalleryFavoriteAction(this.label);
  final String label;
}

class _GalleryFavoritesDialog extends StatefulWidget {
  const _GalleryFavoritesDialog({
    required this.service,
    required this.session,
    required this.selection,
    required this.sourceFolder,
    required this.expectedFolders,
    required this.initialAction,
    required this.lifetime,
    required this.canStart,
    required this.leaveSource,
  });

  final FavoriteWriteService service;
  final FavoriteSession? session;
  final List<FavoriteListTarget> selection;
  final int? sourceFolder;
  final Map<String, int> expectedFolders;
  final GalleryFavoriteAction? initialAction;
  final CancelToken lifetime;
  final bool Function() canStart;
  final VoidCallback leaveSource;

  @override
  State<_GalleryFavoritesDialog> createState() => _GalleryFavoritesDialogState();
}

class _GalleryFavoritesDialogState extends State<_GalleryFavoritesDialog> {
  GalleryFavoriteAction? _choice;
  CancelToken? _operation;
  List<FavoriteWriteItem>? _results;
  final _previous = <int, FavoriteWriteStatus>{};

  @override
  void initState() {
    super.initState();
    widget.lifetime.whenCancel.then((_) => _operation?.cancel());
    _choice = widget.initialAction;
    if (_choice != null && widget.selection.length == 1) {
      final session = widget.session;
      final pending = session == null ? null : widget.service.pendingVerification(session, widget.selection.single.address);
      if (pending != null) {
        _results = [pending];
        _previous[0] = pending.status;
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Resizing home can replace a whole navigator while its root dialog stays mounted.
    MediaQuery.sizeOf(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.canStart()) {
        widget.leaveSource();
      }
    });
  }

  @override
  void dispose() {
    _operation?.cancel();
    super.dispose();
  }

  Future<void> _submit(FavoriteWriteAction action) async {
    if (_operation != null || _results != null || !widget.canStart()) {
      return;
    }
    final token = CancelToken();
    setState(() => _operation = token);
    final result = await widget.service.change(
      widget.selection.map((target) => target.address),
      session: widget.session,
      action: action,
      cancelToken: token,
      canStart: widget.canStart,
    );
    if (mounted) {
      setState(() {
        _operation = null;
        _results = List.of(result.items);
      });
    }
  }

  Future<void> _verify(int index) async {
    if (_operation != null || !widget.canStart()) {
      return;
    }
    final item = _results![index];
    if (!item.canVerify) {
      return;
    }
    final token = CancelToken();
    setState(() => _operation = token);
    final checked = await widget.service.verify(item, cancelToken: token);
    if (mounted) {
      setState(() {
        _operation = null;
        if (item.issue == FavoriteWriteIssue.needsVerification) {
          _previous.putIfAbsent(index, () => item.status);
        }
        _results![index] = checked;
      });
    }
  }

  void _closeOrStop() {
    final token = _operation;
    if (token == null) {
      Navigator.of(context).pop(_results == null ? null : _choice);
    } else if (!token.isCancelled) {
      setState(token.cancel);
    }
  }

  @override
  Widget build(BuildContext context) {
    final choice = _choice;
    final report = _results;
    final busy = _operation != null;
    const limit = FavoriteWriteService.selectionLimit;
    final overLimit = widget.selection.length > limit && widget.selection.map((target) => target.address.url).toSet().length > limit;
    final ready = widget.session != null && !overLimit;
    final title = report == null
        ? choice?.label ?? 'manageFavorites'
        : busy
            ? 'verifyFavoriteStatus'
            : 'favoriteChangeResults';
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _closeOrStop},
      child: Focus(
        autofocus: true,
        child: PopScope(
          canPop: !busy,
          child: AlertDialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            scrollable: true,
            title: Text(title.tr),
            content: SizedBox(
              width: 380,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (busy)
                  LinearProgressIndicator(semanticsLabel: title.tr)
                else if (widget.session == null)
                  Text('needLoginToOperate'.tr)
                else if (overLimit)
                  Text('favoriteSelectionLimit'.trParams({'limit': '$limit'}))
                else if (report != null)
                  for (var i = 0; i < report.length; i++) _result(i, report[i])
                else ...[
                  if (choice == GalleryFavoriteAction.setCategory)
                    _identity(widget.selection.single)
                  else if (choice != GalleryFavoriteAction.remove)
                    Text('downloadSelectedCount'.trParams({'count': '${widget.selection.length}'})),
                  const SizedBox(height: 8),
                  if (choice == null)
                    for (final action in [GalleryFavoriteAction.add, GalleryFavoriteAction.move, GalleryFavoriteAction.remove])
                      ListTile(title: Text(action.label.tr), onTap: () => setState(() => _choice = action))
                  else if (choice == GalleryFavoriteAction.remove) ...[
                    Text('confirmRemoveFavorites'.trParams({'count': '${widget.selection.length}'})),
                    for (final target in widget.selection) _identity(target),
                  ] else
                    Obx(() => Column(children: [
                          for (final (index, name) in favoriteSetting.favoriteTagNames.indexed)
                            ListTile(
                              key: ValueKey('favorite-target-$index'),
                              leading: Icon(Icons.favorite, size: 18, color: UIConfig.favoriteTagColor[index]),
                              title: Text(name),
                              selected: choice == GalleryFavoriteAction.setCategory && widget.selection.single.row.favoriteTagIndex == index,
                              trailing: favoriteSetting.favoriteCounts[index] < 0 ? null : Text('${favoriteSetting.favoriteCounts[index]}'),
                              onTap: () => _submit(switch (choice) {
                                GalleryFavoriteAction.add => FavoriteWriteAction.add(index, expectedCategory: widget.sourceFolder),
                                GalleryFavoriteAction.move => FavoriteWriteAction.move(index, expectedCategory: widget.sourceFolder),
                                _ => FavoriteWriteAction.setCategory(index, expectedCategory: widget.sourceFolder),
                              }),
                            ),
                        ])),
                ],
              ]),
            ),
            actions: [
              TextButton(
                onPressed: _operation?.isCancelled == true ? null : _closeOrStop,
                child: Text(busy
                    ? (report == null ? 'favoriteStopRemaining' : 'cancel').tr
                    : report != null
                        ? MaterialLocalizations.of(context).closeButtonLabel
                        : 'cancel'.tr),
              ),
              if (!busy && ready && report == null && choice == GalleryFavoriteAction.remove)
                FilledButton(
                  onPressed: () => _submit(FavoriteWriteAction.remove(
                    confirmed: true,
                    expectedCategory: widget.sourceFolder,
                    expectedFolders: widget.expectedFolders,
                  )),
                  child: Text('removeFromFavorites'.tr),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _identity(FavoriteListTarget target) => ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(target.title),
        subtitle: Text(target.address.url),
      );

  Widget _result(int index, FavoriteWriteItem item) {
    final target = widget.selection[index];
    final status = switch (item.status) {
      FavoriteWriteStatus.applied => 'success',
      FavoriteWriteStatus.unchanged => 'favoriteUnchanged',
      FavoriteWriteStatus.rejected => 'failed',
      FavoriteWriteStatus.notSubmitted => 'galleryNotSubmitted',
      FavoriteWriteStatus.unknown => 'favoriteUnverified',
    };
    final retry = item.retryAfter?.toLocal();
    final local = MaterialLocalizations.of(context);
    final detail = [
      if (_previous[index] == FavoriteWriteStatus.notSubmitted) 'galleryNotSubmitted'.tr,
      if (_previous.containsKey(index)) 'previousFavoriteChange'.tr,
      status.tr,
      if (item.isConfirmed) item.category == null ? 'notInFavorites'.tr : item.categoryName ?? '${item.category}',
      if (item.status == FavoriteWriteStatus.rejected && item.issue == FavoriteWriteIssue.stateChanged)
        'favoriteSourceFolderChanged'.tr
      else if (item.issue case final issue?)
        _issueLabel(issue),
      if (retry != null)
        'galleryLookupPausedUntil'.trParams({'time': '${local.formatShortDate(retry)} ${local.formatTimeOfDay(TimeOfDay.fromDateTime(retry))}'}),
    ];
    return Semantics(
      liveRegion: true,
      child: Padding(
        key: ValueKey('favorite-result-$index-${item.gallery.gid}'),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(target.title, style: Theme.of(context).textTheme.titleSmall),
          Text(item.gallery.url),
          Text(detail.join(' · ')),
          if (item.canVerify)
            TextButton.icon(icon: const Icon(Icons.fact_check_outlined), label: Text('verifyFavoriteStatus'.tr), onPressed: () => _verify(index)),
        ]),
      ),
    );
  }

  String _issueLabel(FavoriteWriteIssue issue) => switch (issue) {
        FavoriteWriteIssue.cancelled => 'favoriteStopped'.tr,
        FavoriteWriteIssue.authenticationRequired => 'needLoginToOperate'.tr,
        FavoriteWriteIssue.sessionChanged || FavoriteWriteIssue.sourceMismatch => 'favoriteSourceChanged'.tr,
        FavoriteWriteIssue.invalidGallery || FavoriteWriteIssue.invalidCategory => 'invalidParam'.tr,
        FavoriteWriteIssue.selectionLimit => 'favoriteSelectionLimit'.trParams({'limit': '${FavoriteWriteService.selectionLimit}'}),
        FavoriteWriteIssue.duplicate => 'duplicateGallerySelection'.tr,
        FavoriteWriteIssue.confirmationRequired => 'confirmRemoveFavorites'.trParams({'count': '${widget.selection.length}'}),
        FavoriteWriteIssue.alreadyFavorited => 'favoriteInOtherFolder'.tr,
        FavoriteWriteIssue.notFavorited => 'notInFavorites'.tr,
        FavoriteWriteIssue.stateChanged => 'favoriteStateChanged'.tr,
        FavoriteWriteIssue.galleryUnavailable => 'invisibleHints'.tr,
        FavoriteWriteIssue.accessDenied => 'favoriteAccessDenied'.tr,
        FavoriteWriteIssue.quotaExceeded => 'favoriteQuotaReached'.tr,
        FavoriteWriteIssue.rateLimited => 'favoriteRateLimited'.tr,
        FavoriteWriteIssue.connection => 'favoriteConnectionFailed'.tr,
        FavoriteWriteIssue.unrecognizedResponse => 'favoriteFormUnavailable'.tr,
        FavoriteWriteIssue.needsVerification => 'favoriteWriteUnknown'.tr,
      };
}
