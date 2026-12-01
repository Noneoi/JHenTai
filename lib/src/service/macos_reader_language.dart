import 'dart:async';

import 'package:flutter/services.dart';

import '../pages/read/layout/base/reader_original_pages.dart';

const _channel = MethodChannel('jhentai/reader_language');

enum ReaderTextLanguage { chinese, japanese }

enum ReaderTextStatus {
  ready,
  noText,
  unavailable,
  changed,
  cancelled,
  unsupported,
  oldSystem,
  missingLanguagePack,
  noVoice,
  failed,
}

class ReaderPageText {
  ReaderPageText._(
      this._recognition, this.page, List<String> lines, this.language)
      : lines = List.unmodifiable(lines);

  final int _recognition;
  final ReaderOriginalPage page;
  final List<String> lines;
  final ReaderTextLanguage? language;

  String get original => lines.join('\n');
}

class ReaderTextResult {
  const ReaderTextResult(this.status, {this.text});

  final ReaderTextStatus status;
  final ReaderPageText? text;
}

class ReaderTranslationResult {
  const ReaderTranslationResult(this.status, this.original, {this.translation});

  final ReaderTextStatus status;
  final String original;
  final String? translation;
}

/// A reader's in-memory, manually requested processing of one original page.
class MacosReaderLanguage {
  static final _statuses = ReaderTextStatus.values.asNameMap();
  static final _languages = ReaderTextLanguage.values.asNameMap();
  static int _nextRequest = 0;
  static int? _currentRequest;

  int? _ownedRequest;
  int? _recognition;

  static bool get isSupported => ReaderOriginalPages.isSupported;

  Future<ReaderTextResult> recognize(
    ReaderOriginalPages originals,
    ReaderOriginalPage page, {
    ReaderTextLanguage? language,
  }) async {
    if (!isSupported) {
      return const ReaderTextResult(ReaderTextStatus.unsupported);
    }
    final request = _begin();
    _recognition = request;
    try {
      final staged = await originals.withStaged(
        page,
        (file) => _invoke('recognize', request, {
          'path': file.path,
          if (language != null) 'language': language.name,
        }),
        isCancelled: () => _currentRequest != request,
      );
      if (_currentRequest != request) {
        return const ReaderTextResult(ReaderTextStatus.cancelled);
      }
      if (staged.status != ReaderOriginalPageStatus.ready) {
        return ReaderTextResult(
            _statuses[staged.status.name] ?? ReaderTextStatus.failed);
      }
      final reply = staged.value;
      final status = _status(reply);
      if (status != ReaderTextStatus.ready) {
        return ReaderTextResult(status);
      }
      final lines = reply?['lines'];
      if (lines is! List ||
          lines.isEmpty ||
          lines.any((line) => line is! String || line.isEmpty)) {
        return const ReaderTextResult(ReaderTextStatus.failed);
      }
      return ReaderTextResult(
        status,
        text: ReaderPageText._(request, page, lines.cast<String>(),
            _languages[reply?['language']]),
      );
    } finally {
      _end(request);
    }
  }

  /// Read every line or a nonempty selection, in the same order as the original.
  /// A successful result arrives when speech finishes.
  Future<ReaderTextStatus> speak(
    ReaderPageText text, {
    Iterable<int>? lineIndices,
    ReaderTextLanguage? language,
  }) async {
    final request = _begin();
    try {
      if (!_isCurrent(text)) {
        return ReaderTextStatus.changed;
      }
      final selected = lineIndices?.toSet();
      if (selected != null &&
          selected.any((index) => index < 0 || index >= text.lines.length)) {
        return ReaderTextStatus.failed;
      }
      final lines = [
        for (var index = 0; index < text.lines.length; index++)
          if (selected == null || selected.contains(index)) text.lines[index],
      ];
      if (lines.isEmpty) {
        return ReaderTextStatus.noText;
      }
      final voiceLanguage = language ?? text.language;
      if (voiceLanguage == null) {
        return ReaderTextStatus.noVoice;
      }
      final reply = await _invoke('speak', request,
          {'text': lines.join('\n'), 'language': voiceLanguage.name});
      return _resultStatus(request, text, reply);
    } finally {
      _end(request);
    }
  }

  /// Translate Japanese to Simplified Chinese using installed system resources.
  Future<ReaderTranslationResult> translate(ReaderPageText text) async {
    final request = _begin();
    final original = text.original;
    try {
      if (!_isCurrent(text)) {
        return ReaderTranslationResult(ReaderTextStatus.changed, original);
      }
      final reply = await _invoke('translate', request, {'text': original});
      final status = _resultStatus(request, text, reply);
      if (status != ReaderTextStatus.ready) {
        return ReaderTranslationResult(status, original);
      }
      final translation = reply?['translation'];
      return translation is String && translation.isNotEmpty
          ? ReaderTranslationResult(status, original, translation: translation)
          : ReaderTranslationResult(ReaderTextStatus.failed, original);
    } finally {
      _end(request);
    }
  }

  /// Stop this reader's current operation. Completed recognition can be reused
  /// while the UI is still showing the same original page.
  Future<void> cancel() async {
    final request = _ownedRequest;
    if (request != null && _currentRequest == request) {
      _end(request);
      await _invoke('cancel', request);
    }
  }

  int _begin() {
    final previous = _currentRequest;
    final request = ++_nextRequest;
    _currentRequest = _ownedRequest = request;
    if (previous != null) {
      unawaited(_invoke('cancel', previous));
    }
    return request;
  }

  void _end(int request) {
    if (_currentRequest == request) {
      _currentRequest = null;
    }
    if (_ownedRequest == request) {
      _ownedRequest = null;
    }
  }

  bool _isCurrent(ReaderPageText text) =>
      _recognition == text._recognition && text.page.isCurrent;

  ReaderTextStatus _resultStatus(
      int request, ReaderPageText text, Map<String, Object?>? reply) {
    if (_currentRequest != request) {
      return ReaderTextStatus.cancelled;
    }
    return _isCurrent(text) ? _status(reply) : ReaderTextStatus.changed;
  }

  static ReaderTextStatus _status(Map<String, Object?>? reply) =>
      _statuses[reply?['status']] ?? ReaderTextStatus.failed;

  static Future<Map<String, Object?>?> _invoke(
    String method,
    int request, [
    Map<String, Object?> arguments = const {},
  ]) async {
    try {
      return await _channel.invokeMapMethod<String, Object?>(
          method, {'id': request, ...arguments});
    } on MissingPluginException {
      return {'status': ReaderTextStatus.unsupported.name};
    } on PlatformException {
      return {'status': ReaderTextStatus.failed.name};
    }
  }
}
