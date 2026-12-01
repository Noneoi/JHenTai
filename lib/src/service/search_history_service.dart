import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/search_history.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';

import '../database/database.dart';
import 'jh_service.dart';
import 'local_config_service.dart';

SearchHistoryService searchHistoryService = SearchHistoryService();

class SearchHistoryService extends ChangeNotifier with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  SearchHistoryService([this._storage]);

  final LocalConfigService? _storage;
  LocalConfigService get _store => _storage ?? localConfigService;

  static const _configKey = ConfigEnum.searchHistory;
  static const _maxLength = 50;

  LocalConfigSnapshot? _snapshot;
  List<SearchHistory> _histories = const [];
  List<SearchHistory> get histories => _histories;

  @override
  List<JHLifeCircleBean> get initDependencies => [...super.initDependencies, _store, tagTranslationService];

  @override
  Future<void> doInitBean() => refreshBean();

  @override
  Future<void> doAfterBeanReady() async {}

  String toConfigString() => _encode(histories);

  Future<void> refreshBean() => _store.withConfigEdit(_configKey, () async {
        final snapshot = await _store.readSnapshot(configKey: _configKey);
        if (snapshot != _snapshot) {
          _publish(snapshot, await _decode(snapshot));
        }
      });

  Future<void> writeHistory(String searchHistory) => _edit((items) async {
        final history = await _makeHistory(searchHistory);
        items.removeWhere((item) => item.rawKeyword == searchHistory);
        items.insert(0, history);
        if (items.length > _maxLength) {
          items.removeRange(_maxLength, items.length);
        }
      });

  Future<void> deleteHistory(SearchHistory searchHistory) async => await deleteHistories([searchHistory]);

  /// Deletes the selected occurrences. Running a keyword again creates a fresh occurrence.
  Future<int> deleteHistories(Iterable<SearchHistory> selection) {
    final selected = Set<SearchHistory>.identity()..addAll(selection);
    if (selected.isEmpty) {
      return Future.value(0);
    }
    return _edit((items) {
      final before = items.length;
      items.removeWhere(selected.contains);
      return before - items.length;
    });
  }

  Future<void> clearHistory() => _edit((items) => items.clear(), clear: true);

  Future<void> importHistories(String value, {bool onlyIfMissing = false}) => _store.withConfigEdit(_configKey, () async {
        List<SearchHistory>? imported;
        final snapshot = await _store.restoreSnapshot(
          _configKey,
          value,
          onlyIfMissing: onlyIfMissing,
          validate: () async {
            imported = await _decode((value: value, utime: ''));
          },
        );
        if (snapshot != _snapshot) {
          _publish(snapshot, (snapshot.value == value ? imported : null) ?? await _decode(snapshot));
        }
      });

  Future<T> _edit<T>(
    FutureOr<T> Function(List<SearchHistory>) edit, {
    bool clear = false,
  }) =>
      _store.withConfigEdit(_configKey, () async {
        for (var attempt = 0; attempt < 5; ++attempt) {
          final snapshot = await _store.readSnapshot(configKey: _configKey);
          final current = snapshot == _snapshot ? _histories : await _decode(snapshot);
          final next = current.toList();
          final result = await edit(next);
          if (clear && snapshot != null) {
            if (await _store.deleteSnapshot(_configKey, snapshot)) {
              _publish(null, next);
              return result;
            }
            continue;
          }
          if (const ListEquality<SearchHistory>().equals(current, next)) {
            if (snapshot != _snapshot) {
              _publish(snapshot, current);
            }
            return result;
          }
          final saved = await _store.replaceSnapshot(_configKey, snapshot, _encode(next));
          if (saved != null) {
            _publish(saved, next);
            return result;
          }
        }
        throw StateError('Search history changed during the edit');
      });

  void _publish(LocalConfigSnapshot? snapshot, List<SearchHistory> items) {
    _snapshot = snapshot;
    _histories = List.unmodifiable(items);
    notifyListeners();
  }

  static String _encode(List<SearchHistory> items) => jsonEncode([for (final item in items) item.rawKeyword]);

  Future<List<SearchHistory>> _decode(LocalConfigSnapshot? snapshot) async => [
        if (snapshot != null)
          for (final raw in jsonDecode(snapshot.value) as List) await _makeHistory(raw as String),
      ];

  Future<SearchHistory> _makeHistory(String raw) async =>
      SearchHistory(rawKeyword: raw, translatedKeyword: tagTranslationService.isReady ? await translateSearchHistory(raw) : null);

  /// find each pair and then translate, remains the parts which can't be translated
  Future<String> translateSearchHistory(String searchHistory) async {
    List<RegExpMatch> matches = RegExp(r'(\w+):"([^"]+)\$"').allMatches(searchHistory).toList();
    if (matches.isEmpty) {
      return searchHistory;
    }

    String result = '';
    int index = 0;
    int matchIndex = 0;
    while (index < searchHistory.length) {
      if (matchIndex >= matches.length) {
        result += searchHistory.substring(index);
        break;
      }

      if (index < matches[matchIndex].start) {
        result += searchHistory.substring(index, matches[matchIndex].start);
        index = matches[matchIndex].start;
        continue;
      }

      if (index == matches[matchIndex].start) {
        String namespace = matches[matchIndex].group(1)!;
        String key = matches[matchIndex].group(2)!;
        TagData? tagData = await tagTranslationService.getTagTranslation(namespace, key);

        if (tagData == null) {
          result += searchHistory.substring(matches[matchIndex].start, matches[matchIndex].end);
        } else {
          result += '｢${tagData.translatedNamespace}:${tagData.tagName}｣';
        }

        index = matches[matchIndex].end;
        matchIndex++;
        continue;
      }
    }

    return result;
  }
}
