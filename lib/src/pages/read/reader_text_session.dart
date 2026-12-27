import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../service/macos_reader_language.dart';
import 'layout/base/reader_original_pages.dart';

enum ReaderTextAction { recognize, speak, translate }

/// Owns the text and pending work for one explicitly opened original page.
class ReaderTextSession extends ChangeNotifier {
  ReaderTextSession(this.pages, this.index);

  final ReaderOriginalPages pages;
  final int index;
  final _language = MacosReaderLanguage();
  final selected = <int>{};

  ReaderTextLanguage? source;
  ReaderPageText? text;
  String? translation;
  ReaderTextStatus? status;
  ReaderTextAction? action;
  int _generation = 0;
  bool _disposed = false;

  // A gesture can end after the session closes but before the panel unmounts.
  bool get isDisposed => _disposed;

  void chooseSource(ReaderTextLanguage choice) {
    if (_disposed || choice == source) {
      return;
    }
    _interrupt();
    source = choice;
    _clearText();
    notifyListeners();
  }

  void _clearText() {
    text = null;
    translation = null;
    selected.clear();
  }

  void selectLine(int index, bool include) {
    if (_disposed) {
      return;
    }
    _interrupt();
    if (include) {
      selected.add(index);
    } else {
      selected.remove(index);
    }
    notifyListeners();
  }

  void dismissTranslation() {
    if (_disposed) {
      return;
    }
    _interrupt();
    translation = null;
    notifyListeners();
  }

  void stop() {
    if (_disposed) {
      return;
    }
    _interrupt();
    notifyListeners();
  }

  void _interrupt() {
    ++_generation;
    unawaited(_language.cancel());
    action = null;
    status = null;
  }

  Future<void> recognize() async {
    final language = source;
    if (language == null) {
      return;
    }
    _clearText();
    await _run(ReaderTextAction.recognize, (generation) async {
      final file = await pages.inspect(index);
      if (generation != _generation) {
        return ReaderTextStatus.cancelled;
      }
      final page = file.page;
      if (page == null) {
        return switch (file.status) {
          ReaderOriginalPageStatus.changed => ReaderTextStatus.changed,
          ReaderOriginalPageStatus.unsupported => ReaderTextStatus.unsupported,
          ReaderOriginalPageStatus.cancelled => ReaderTextStatus.cancelled,
          ReaderOriginalPageStatus.failed => ReaderTextStatus.failed,
          _ => ReaderTextStatus.unavailable,
        };
      }
      final result = await _language.recognize(pages, page, language: language);
      if (generation != _generation) {
        return ReaderTextStatus.cancelled;
      }
      if (!page.isCurrent) {
        return ReaderTextStatus.changed;
      }
      text = result.text;
      return result.status;
    });
  }

  Future<void> readAloud({bool selectionOnly = false}) async {
    final original = text;
    if (original == null) {
      return;
    }
    final lines = selectionOnly ? selected.toList() : null;
    await _run(ReaderTextAction.speak, (generation) async {
      if (!await _matchesOriginal(original, generation)) {
        return ReaderTextStatus.changed;
      }
      return _language.speak(original, lineIndices: lines, language: source);
    });
  }

  Future<void> translate() async {
    final original = text;
    if (original == null || source != ReaderTextLanguage.japanese) {
      return;
    }
    await _run(ReaderTextAction.translate, (generation) async {
      if (!await _matchesOriginal(original, generation)) {
        return ReaderTextStatus.changed;
      }
      final result = await _language.translate(original);
      if (generation != _generation) {
        return ReaderTextStatus.cancelled;
      }
      if (result.status == ReaderTextStatus.ready && !await _matchesOriginal(original, generation)) {
        return ReaderTextStatus.changed;
      }
      translation = result.translation;
      return result.status;
    });
  }

  Future<bool> _matchesOriginal(ReaderPageText original, int generation) async {
    final current = await pages.inspect(index);
    return generation == _generation && current.page?.identity == original.page.identity;
  }

  Future<void> _run(ReaderTextAction next, Future<ReaderTextStatus> Function(int generation) work) async {
    _interrupt();
    final generation = _generation;
    action = next;
    notifyListeners();
    ReaderTextStatus outcome;
    try {
      outcome = await work(generation);
    } on Exception {
      outcome = ReaderTextStatus.failed;
    }
    if (generation != _generation) {
      return;
    }
    if (outcome == ReaderTextStatus.changed || text?.page.isCurrent == false) {
      outcome = ReaderTextStatus.changed;
      _clearText();
    }
    action = null;
    status = outcome;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _interrupt();
    source = null;
    _clearText();
    super.dispose();
  }
}
