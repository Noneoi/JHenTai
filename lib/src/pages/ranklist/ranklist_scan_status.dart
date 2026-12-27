import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../widget/loading_state_indicator.dart';
import 'ranklist_page_logic.dart';
import 'ranklist_page_state.dart';

/// Kept above the bottom safe area so a long scan can be stopped at any scroll position.
class RanklistScanStatus extends StatefulWidget {
  const RanklistScanStatus({super.key, required this.logic, required this.owner, required this.maxHeight});

  final RanklistPageLogic logic;
  final Object owner;
  final double maxHeight;

  @override
  State<RanklistScanStatus> createState() => _RanklistScanStatusState();
}

class _RanklistScanStatusState extends State<RanklistScanStatus> {
  Timer? _timer;

  int _secondsUntil(DateTime? until) {
    if (until == null) {
      return 0;
    }
    final ms = until.difference(widget.logic.ranklistNow).inMilliseconds;
    return ms > 0 ? (ms + 999) ~/ 1000 : 0;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final logic = widget.logic;
    final state = logic.state;
    final site = logic.ranklistSiteDeadline;
    final cooldown = _secondsUntil(site ?? logic.ranklistCooldownUntil);
    final local = cooldown > 0 && site == null;
    final wait = _secondsUntil(state.ranklistRequestReadyAt);
    // Only this strip ticks. A deadline never issues another request.
    if (TickerMode.valuesOf(context).enabled && (cooldown > 0 || wait > 0)) {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    } else {
      _timer?.cancel();
      _timer = null;
    }
    final filtering = state.filters.isNotEmpty;
    final waiting = state.waitingForRanklistRequest;
    if (!filtering && cooldown == 0 && !waiting) {
      return const SizedBox.shrink();
    }

    final status = state.filterStatus;
    final scanning = status == RanklistFilterStatus.scanning;
    final busy = state.loadingState == LoadingState.loading || state.refreshState == LoadingState.loading;
    final complete = status == RanklistFilterStatus.complete;
    final pages = state.totalRanklistPages == null ? '${state.scannedPageCount}' : '${state.scannedPageCount}/${state.totalRanklistPages}';
    final label = switch (status) {
      RanklistFilterStatus.filling => 'rankFilling',
      RanklistFilterStatus.scanning => 'rankScanning',
      RanklistFilterStatus.complete => 'rankComplete',
      RanklistFilterStatus.paused || RanklistFilterStatus.cooldown => 'rankStopped',
      RanklistFilterStatus.error => 'rankScanFailed',
      RanklistFilterStatus.idle || RanklistFilterStatus.awaitingScroll || RanklistFilterStatus.endOfList => 'rankPartial',
    };
    final message = [
      if (filtering) 'rankProgress'.trParams({'pages': pages, 'matches': state.visibleGalleries.length.toString()}),
      if (cooldown > 0)
        (local ? 'rankSavedCooldown' : 'rankCooldown').trParams({'seconds': '$cooldown'})
      else if (waiting)
        wait > 0 ? 'rankRequestIn'.trParams({'seconds': '$wait'}) : 'rankRequestQueued'.tr
      else if (filtering)
        label.tr,
    ].join(' · ');

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxHeight),
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (filtering && (scanning || status == RanklistFilterStatus.filling))
                  TextButton(onPressed: () => logic.stopRanklistScan(widget.owner), child: Text('rankStopScan'.tr)),
                Text(message, style: Theme.of(context).textTheme.bodySmall),
                if (local)
                  TextButton(
                    onPressed: busy || waiting || !logic.canRecheckRanklist ? null : () => logic.recheckRanklist(widget.owner),
                    child: Text('rankRecheck'.tr),
                  ),
                if (filtering && !complete && !scanning)
                  TextButton(onPressed: busy || cooldown > 0 ? null : () => logic.startFullRanklistScan(widget.owner), child: Text('rankCheckAll'.tr)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
