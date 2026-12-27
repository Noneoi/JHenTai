import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../database/database.dart';
import '../../exception/eh_site_exception.dart';
import '../../model/eh_raw_tag.dart';
import '../../model/gallery_image_page_url.dart';
import '../../model/gallery_url.dart';
import '../../model/search_resume_position.dart';
import '../../model/search_tag.dart';
import '../../network/eh_request.dart';
import '../../service/log.dart';
import '../../service/tag_translation_service.dart';
import '../../setting/eh_setting.dart';
import '../../setting/preference_setting.dart';
import '../../utils/eh_spider_parser.dart';

Future<List<TagAutoCompletionMatch>> fetchSearchTagSuggestions(String keyword) {
  if (tagTranslationService.isReady) {
    return tagTranslationService.searchTags(keyword, limit: 100);
  }
  return fetchOfficialSearchTagSuggestions(keyword);
}

Future<List<TagAutoCompletionMatch>> fetchOfficialSearchTagSuggestions(String keyword) async {
  final term = _siteTerm(keyword);
  if (term == null) {
    return [];
  }

  try {
    final tags = await ehRequest.requestTagSuggestion(term.query, EHSpiderParser.tagSuggestion2TagList);
    return [for (final tag in tags) _siteMatch(keyword, keyword.length, term, TagData(namespace: tag.namespace, key: tag.key))];
  } on DioException catch (error) {
    log.error('Request tag suggestion failed', error);
    return [];
  }
}

enum TagSuggestionSource { local, site }

enum TagSuggestionSiteStatus { idle, loading, complete, failed, rateLimited }

typedef SearchTagSuggestion = ({TagAutoCompletionMatch match, TagSuggestionSource source});
typedef _SiteTerm = ({String query, int start, String? operator});
typedef _Input = ({String text, String query, int replaceEnd, _SiteTerm? term});
typedef _Session = ({EHRequest request, SearchResumeSite site, int siteRevision, int accountRevision});
typedef _SiteLookup = ({_Session session, String query});

// Keep the canonical namespace with the result for preference changes. A simple
// value type also avoids rechecking nested match records as the map grows.
class _LocalSuggestion {
  const _LocalSuggestion(this.namespace, this.match);

  final String namespace;
  final TagAutoCompletionMatch match;
}

/// Owns a single Mac suggestion surface. The owner clears it when the
/// surface ceases to represent the current editing session.
class MacosTagSuggestionsController extends ChangeNotifier {
  MacosTagSuggestionsController({
    required this.automaticSiteFallback,
    this.localPageSize = 100,
    int? initialLocalLimit,
    this.canPublish,
  })  : assert(localPageSize > 0),
        assert(initialLocalLimit == null || initialLocalLimit > 0),
        _initialLocalLimit = initialLocalLimit ?? localPageSize {
    _session = _currentSession;
    _libraryVersion = _currentLibraryVersion;
    _visibleLocalLimit = _initialLocalLimit;
    _workers = [
      everAll([ehSetting.site, ehRequest.favoriteSessionRevision], (_) => _sessionChanged()),
      everAll([
        preferenceSetting.enableTagZHTranslation,
        tagTranslationService.loadingState,
        tagTranslationService.timeStamp,
      ], (_) => _libraryChanged()),
      ever(preferenceSetting.tagSuggestionNamespacePriorities, (_) {
        if (_input != null && _isActive) {
          _rankLocalMatches();
        }
      }),
    ];
  }

  final bool automaticSiteFallback;
  final int localPageSize;
  final int _initialLocalLimit;
  final bool Function()? canPublish;
  late final List<Worker> _workers;

  _Input? _input;
  late _Session _session;
  late (bool, String?) _libraryVersion;
  Timer? _debounce;
  Future<void>? _localLookup;
  final _pendingSiteLookups = <_SiteLookup>{};
  int _inputRevision = 0;
  bool _disposed = false;

  final _local = <SearchTagIdentity, _LocalSuggestion>{};
  Iterable<_LocalSuggestion> _rankedLocal = const [];
  List<TagAutoCompletionMatch> _site = const [];
  late int _visibleLocalLimit;
  List<SearchTagSuggestion> _matches = const [];
  TagSuggestionSiteStatus _siteStatus = TagSuggestionSiteStatus.idle;
  DateTime? _retryAfter;

  List<SearchTagSuggestion> get matches => _matches;
  bool get hasMoreLocal => _local.length > _visibleLocalLimit;
  TagSuggestionSiteStatus get siteStatus => _siteStatus;
  DateTime? get retryAfter => _retryAfter;

  bool get hasSuggestionsPanel => matches.isNotEmpty || canLookupSite || siteStatus != TagSuggestionSiteStatus.idle;

  bool get canLookupSite {
    final term = _input?.term;
    return _isActive &&
        _siteStatus == TagSuggestionSiteStatus.idle &&
        term != null &&
        _hasTagText(term.query) &&
        !_pendingSiteLookups.contains((session: _currentSession, query: term.query));
  }

  /// A selection movement can change local matches and spans. Only typed
  /// text and completed composition can trigger the existing site fallback.
  void setInput(TextEditingValue value, {bool allowAutomaticSiteFallback = true}) {
    if (!_isActive) {
      return;
    }
    final input = _activeInput(value);
    if (input == _input) {
      return;
    }
    final changedText = input?.text != _input?.text;
    _startInput(input, allowFallback: automaticSiteFallback && allowAutomaticSiteFallback && changedText);
  }

  void clear() {
    if (_input != null) {
      _startInput(null, allowFallback: false);
    }
  }

  void showMoreLocal() {
    if (_isActive && hasMoreLocal) {
      _visibleLocalLimit += localPageSize;
      _publishMatches();
    }
  }

  Future<void> lookupSite() async {
    if (canLookupSite) {
      await _lookupSite(_input!, _inputRevision, _currentSession, explicit: true);
    }
  }

  bool isCurrentMatch(TagAutoCompletionMatch match) => _isActive && _input?.text == match.searchText && _matches.any((row) => row.match == match);

  /// Replaces the matched span in the current draft and positions its caret.
  TextEditingValue? replacementFor(TagAutoCompletionMatch match) {
    if (!isCurrentMatch(match)) {
      return null;
    }
    final tag = match.tagData.withSearchOperator(SearchTagOperator.fromPrefix(match.operator));
    final tailSpace = match.matchEnd < match.searchText.length && match.searchText[match.matchEnd].trim().isEmpty;
    final term = tailSpace ? tag.toSearchKeyword() : '${tag.toSearchKeyword()} ';
    return TextEditingValue(
      text: match.searchText.replaceRange(match.matchStart, match.matchEnd, term),
      selection: TextSelection.collapsed(offset: match.matchStart + term.length + (tailSpace ? 1 : 0)),
    );
  }

  bool get _isActive => !_disposed && canPublish?.call() != false;
  bool _acceptsInput(int revision) => _isActive && _inputRevision == revision;

  _Session get _currentSession => (
        request: ehRequest,
        site: SearchResumeSite.current,
        siteRevision: ehSetting.siteRevision,
        accountRevision: ehRequest.favoriteSessionRevision.value,
      );

  (bool, String?) get _currentLibraryVersion => (tagTranslationService.isReady, tagTranslationService.timeStamp.value);

  void _sessionChanged() {
    final session = _currentSession;
    if (_session != session) {
      _session = session;
      _clearSite();
      if (_input != null) {
        _publishMatches();
      }
    }
  }

  void _libraryChanged() {
    final version = _currentLibraryVersion;
    if (_libraryVersion != version) {
      _libraryVersion = version;
      if (_input != null) {
        _startInput(_input, allowFallback: false);
      }
    }
  }

  void _clearSite() {
    _site = const [];
    _siteStatus = TagSuggestionSiteStatus.idle;
    _retryAfter = null;
  }

  void _startInput(_Input? input, {required bool allowFallback}) {
    if (_disposed) {
      return;
    }
    _debounce?.cancel();
    final revision = ++_inputRevision;
    final session = _session = _currentSession;
    _input = input;
    _localLookup = null;
    _local.clear();
    _rankedLocal = const [];
    _visibleLocalLimit = _initialLocalLimit;
    _clearSite();
    _publishMatches();

    if (input == null || (!tagTranslationService.isReady && (!allowFallback || input.term == null))) {
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (!_acceptsInput(revision)) {
        return;
      }
      if (tagTranslationService.isReady) {
        unawaited(_ensureLocal(input, revision));
      } else if (allowFallback && session == _currentSession) {
        unawaited(_lookupSite(input, revision, session, explicit: false));
      }
    });
  }

  Future<void> _ensureLocal(_Input input, int revision) => _localLookup ??= _loadLocal(input, revision);

  Future<void> _loadLocal(_Input input, int revision) async {
    try {
      // The existing query ranks all matches before limiting. Retain that
      // ranking for this input and reveal further slices on demand.
      final found = await tagTranslationService.searchTags(input.query);
      if (!_acceptsInput(revision)) {
        return;
      }
      for (final candidate in found) {
        final identity = candidate.tagData.searchIdentity;
        if (identity == null) {
          continue;
        }
        final current = _local[identity];
        if (current == null || (!_hasTranslation(current.match.tagData) && _hasTranslation(candidate.tagData))) {
          final match = candidate.searchText == input.text ? candidate : _withInputSpan(candidate, input);
          _local[identity] = _LocalSuggestion(identity.namespace, match);
        }
      }
      _rankLocalMatches();
    } catch (error, stack) {
      log.error('Could not load local tag suggestions', error, stack);
    }
  }

  Future<void> _lookupSite(_Input input, int revision, _Session session, {required bool explicit}) async {
    final term = input.term;
    if (term == null || _siteStatus != TagSuggestionSiteStatus.idle) {
      return;
    }
    final lookup = (session: session, query: term.query);
    if (!_pendingSiteLookups.add(lookup)) {
      return;
    }
    bool current() => _acceptsInput(revision) && _currentSession == session;
    _siteStatus = TagSuggestionSiteStatus.loading;
    notifyListeners();
    try {
      final local = tagTranslationService.isReady ? _ensureLocal(input, revision) : null;
      final tags = await session.request.requestTagSuggestion<List<EHRawTag>>(
        term.query,
        (headers, data) => EHSpiderParser.tagSuggestion2TagList(headers, data, checkErrors: true),
        searchSite: session.site,
        allowRedirects: !explicit,
      );
      await local;
      if (!current()) {
        return;
      }

      final official = <SearchTagIdentity, TagData>{};
      for (final tag in tags) {
        final raw = TagData(namespace: tag.namespace, key: tag.key);
        final identity = raw.searchIdentity;
        if (identity != null && identity.namespace.isNotEmpty && identity.key.isNotEmpty && !_local.containsKey(identity)) {
          official.putIfAbsent(identity, () => TagData(namespace: identity.namespace, key: raw.key));
        }
      }
      final translations = await _siteTranslations(official.keys.toSet());
      if (!current()) {
        return;
      }
      _site = [
        for (final entry in official.entries) _siteMatch(input.text, input.replaceEnd, term, _withTranslation(entry.value, translations[entry.key])),
      ];
      _siteStatus = TagSuggestionSiteStatus.complete;
    } on TagSuggestionRateLimit catch (error) {
      if (current()) {
        _retryAfter = error.retryAfter;
        _siteStatus = TagSuggestionSiteStatus.rateLimited;
      }
    } on EHSiteException catch (error) {
      if (current()) {
        _siteStatus = error.type == EHSiteExceptionType.banned || error.type == EHSiteExceptionType.exceedLimit
            ? TagSuggestionSiteStatus.rateLimited
            : TagSuggestionSiteStatus.failed;
      }
    } catch (_) {
      if (current()) {
        _retryAfter = session.request.tagSuggestionRetryAfter(session.site);
        _siteStatus = _retryAfter == null ? TagSuggestionSiteStatus.failed : TagSuggestionSiteStatus.rateLimited;
      }
    } finally {
      // Let a sent request settle so even a stale reply can convey Retry-After.
      _pendingSiteLookups.remove(lookup);
      if (current()) {
        _publishMatches();
      } else if (_isActive && _input?.term?.query == lookup.query) {
        notifyListeners();
      }
    }
  }

  Future<Map<SearchTagIdentity, TagData>> _siteTranslations(Set<SearchTagIdentity> identities) async {
    if (identities.isEmpty || !tagTranslationService.isReady) {
      return const {};
    }
    try {
      return await tagTranslationService.findTagTranslations(identities);
    } catch (error, stack) {
      log.error('Could not read translations for site tag suggestions', error, stack);
      return const {};
    }
  }

  void _rankLocalMatches() {
    _rankedLocal = _prioritize(_local.values, (row) => row.namespace);
    _publishMatches();
  }

  void _publishMatches() {
    final visible = <SearchTagSuggestion>[
      for (final row in _rankedLocal.take(_visibleLocalLimit)) (match: row.match, source: TagSuggestionSource.local),
      for (final match in _site) (match: match, source: TagSuggestionSource.site),
    ];
    _matches = List.unmodifiable(_prioritize<SearchTagSuggestion>(visible, (row) => row.match.tagData.searchIdentity?.namespace));
    notifyListeners();
  }

  Iterable<T> _prioritize<T>(Iterable<T> entries, String? Function(T) namespaceOf) {
    final priorities = preferenceSetting.tagSuggestionNamespacePriorities.value;
    if (priorities.isEmpty) {
      return entries;
    }
    final buckets = {for (final namespace in priorities) namespace.desc: <T>[]};
    final rest = <T>[];
    for (final entry in entries) {
      (buckets[namespaceOf(entry)] ?? rest).add(entry);
    }
    return [...buckets.values.expand((bucket) => bucket), ...rest];
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    for (final worker in _workers) {
      worker.dispose();
    }
    super.dispose();
  }
}

final _tagText = RegExp(r'[\p{L}\p{N}]', unicode: true);

bool _hasTagText(String query) => _tagText.hasMatch(query.substring(query.indexOf(':') + 1));

_SiteTerm? _siteTerm(String text) {
  final term = searchTerms.allMatches(text).lastOrNull;
  if (term == null || term.end != text.length) {
    return null;
  }
  final raw = term.group(0)!;
  final operator = raw.startsWith('-') || raw.startsWith('~') ? raw[0] : null;
  var query = raw.substring(operator == null ? 0 : 1).replaceAll('"', '');
  if (query.endsWith(r'$')) {
    query = query.substring(0, query.length - 1);
  }
  return query.isEmpty ? null : (query: query, start: term.start, operator: operator);
}

_Input? _activeInput(TextEditingValue value) {
  final text = value.text;
  if ((value.isComposingRangeValid && !value.composing.isCollapsed) ||
      text.trim().isEmpty ||
      GalleryUrl.tryParse(text) != null ||
      GalleryImagePageUrl.tryParse(text) != null) {
    return null;
  }
  final caret = value.selection.isValid && value.selection.extentOffset <= text.length ? value.selection.extentOffset : text.length;
  final query = caret == text.length ? text : text.substring(0, caret);
  if (query.trim().isEmpty) {
    return null;
  }
  final term = _siteTerm(query);
  if (term == null && caret != text.length) {
    return null;
  }
  final replaceEnd = caret != text.length && term != null ? searchTerms.matchAsPrefix(text, term.start)?.end ?? caret : caret;
  return (text: text, query: query, replaceEnd: replaceEnd, term: term);
}

({int start, int end})? _highlight(String text, String query) {
  final start = text.indexOf(query);
  return start < 0 ? null : (start: start, end: start + query.length);
}

TagAutoCompletionMatch _siteMatch(String text, int end, _SiteTerm term, TagData data) => (
      searchText: text,
      matchStart: term.start,
      matchEnd: end,
      tagData: data,
      operator: term.operator,
      score: 0.0,
      namespaceMatch: _highlight(data.namespace, term.query),
      translatedNamespaceMatch: null,
      keyMatch: _highlight(data.key, term.query),
      tagNameMatch: null,
    );

TagAutoCompletionMatch _withInputSpan(TagAutoCompletionMatch match, _Input input) => (
      searchText: input.text,
      matchStart: match.matchStart,
      matchEnd: input.replaceEnd,
      tagData: match.tagData,
      operator: match.operator,
      score: match.score,
      namespaceMatch: match.namespaceMatch,
      translatedNamespaceMatch: match.translatedNamespaceMatch,
      keyMatch: match.keyMatch,
      tagNameMatch: match.tagNameMatch,
    );

bool _hasTranslation(TagData tag) => tag.tagName?.isNotEmpty == true;

TagData _withTranslation(TagData tag, TagData? translation) => translation == null
    ? tag
    : TagData(namespace: tag.namespace, key: tag.key, tagName: translation.tagName, translatedNamespace: translation.translatedNamespace);
