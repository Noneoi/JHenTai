import 'dart:collection';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import 'layout/base/reader_original_pages.dart';

class ReaderCopyPagesDialog extends StatefulWidget {
  const ReaderCopyPagesDialog({super.key, required this.pages, required this.pageCount, required this.initialIndex});

  final ReaderOriginalPages pages;
  final int pageCount;
  final int initialIndex;

  @override
  State<ReaderCopyPagesDialog> createState() => _ReaderCopyPagesDialogState();
}

class _ReaderCopyPagesDialogState extends State<ReaderCopyPagesDialog> {
  static const _batchSize = 12;
  final _checks = <int, Future<Map<int, ReaderOriginalPageResult>>>{};
  final _selected = SplayTreeMap<int, ReaderOriginalPage>();
  int _generation = 0;
  bool _copying = false;
  bool _cancelRequested = false;
  String? _error;

  double get _rowHeight => max(64, MediaQuery.textScalerOf(context).scale(40) + 20);
  late final _scroll = ScrollController(initialScrollOffset: widget.initialIndex.clamp(0, max(0, widget.pageCount - 1)) * _rowHeight);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<Map<int, ReaderOriginalPageResult>> _checkBatch(int index) {
    final start = index - index % _batchSize;
    final existing = _checks[start];
    if (existing != null) {
      return existing;
    }
    // Keep recently viewed ranges. Checked pages retain their file identities independently.
    if (_checks.length >= 6) {
      _checks.remove(_checks.keys.first);
    }
    final generation = _generation;
    final indices = Iterable<int>.generate(min(_batchSize, widget.pageCount - start), (offset) => start + offset);
    return _checks[start] = widget.pages.available(indices, isCancelled: () => !mounted || generation != _generation);
  }

  void _refresh() {
    _generation++;
    _checks.clear();
  }

  void _cancel() {
    if (_copying) {
      setState(() => _cancelRequested = true);
    } else {
      Navigator.of(context).pop();
    }
  }

  Future<void> _copy() async {
    if (_copying || _selected.isEmpty) {
      return;
    }
    final route = ModalRoute.of<ReaderPageCopyResult>(context)!;
    setState(() {
      _copying = true;
      _error = null;
    });
    late final ReaderPageCopyResult result;
    try {
      result = await widget.pages.copy(
        _selected.values.toList(growable: false),
        isCancelled: () => _cancelRequested || !mounted || !route.isCurrent,
      );
    } catch (_) {
      if (mounted && route.isActive) {
        _showError('readerCopyFailed'.tr);
      }
      return;
    }
    if (!mounted || !route.isActive) {
      return;
    }
    if (result.status == ReaderPageCopyStatus.copied || result.status == ReaderPageCopyStatus.cancelled) {
      final navigator = Navigator.of(context);
      if (route.isCurrent) {
        navigator.pop(result);
      } else {
        navigator.removeRoute(route, result);
      }
      return;
    }
    final index = result.pageIndex;
    if (index != null && (result.status == ReaderPageCopyStatus.changed || result.status == ReaderPageCopyStatus.unavailable)) {
      _showError('readerCopyLostPage'.trParams({'page': '${index + 1}'}), staleIndex: index);
      return;
    }
    final message = switch (result.status) {
      ReaderPageCopyStatus.tooLarge => 'readerCopyTooLarge'.tr,
      ReaderPageCopyStatus.unsupported when index != null => 'readerCopyUnsupported'.tr,
      _ => 'readerCopyFailed'.tr,
    };
    final pageLabel = index == null ? null : 'readerPageNumber'.trParams({'page': '${index + 1}'});
    _showError(pageLabel == null ? message : '$pageLabel · $message');
  }

  void _showError(String message, {int? staleIndex}) {
    setState(() {
      _copying = false;
      _cancelRequested = false;
      _error = message;
      _selected.remove(staleIndex);
      _refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final progressLabel = _cancelRequested ? 'readerCopyCancelling' : 'readerCopyPreparing';
    final copyLabel = _copying ? progressLabel.tr : 'readerCopySelection'.trParams({'count': '${_selected.length}'});
    return PopScope<ReaderPageCopyResult>(
      canPop: !_copying,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _cancel();
        }
      },
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        title: Row(children: [
          Expanded(child: Text('readerCopyPages'.tr)),
          IconButton(
            tooltip: 'refresh'.tr,
            onPressed: _copying ? null : () => setState(_refresh),
            icon: const Icon(Icons.refresh),
          ),
        ]),
        contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text('readerCopyHint'.tr)),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
                ),
              const SizedBox(height: 8),
              Flexible(
                child: SizedBox(
                  height: min(400, widget.pageCount * _rowHeight),
                  child: ListView.builder(
                    controller: _scroll,
                    itemCount: widget.pageCount,
                    itemExtent: _rowHeight,
                    itemBuilder: _buildRow,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: _cancelRequested ? null : _cancel, child: Text('cancel'.tr)),
          FilledButton(
            onPressed: _copying || _selected.isEmpty ? null : _copy,
            child: Text(copyLabel),
          ),
        ],
      ),
    );
  }

  Widget _buildRow(BuildContext context, int index) {
    return FutureBuilder<Map<int, ReaderOriginalPageResult>>(
      future: _checkBatch(index),
      builder: (_, snapshot) {
        final checking = snapshot.connectionState != ConnectionState.done;
        final result = checking ? null : snapshot.data?[index];
        final page = result?.status == ReaderOriginalPageStatus.ready ? result?.page : null;
        final selected = _selected[index];
        final ready = page != null && page.isCurrent && (selected == null || selected.identity == page.identity);
        final availability = ready ? 'readerCopyReady' : 'readerCopyUnavailable';
        return CheckboxListTile(
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          value: selected != null,
          title: Text('readerPageNumber'.trParams({'page': '${index + 1}'})),
          subtitle: Text((checking ? 'loading' : availability).tr),
          onChanged: _copying || (selected == null && !ready)
              ? null
              : (checked) => setState(() {
                    _error = null;
                    if (checked == true && page != null) {
                      _selected[index] = page;
                    } else {
                      _selected.remove(index);
                    }
                  }),
        );
      },
    );
  }
}
