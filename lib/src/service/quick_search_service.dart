import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:uuid/uuid.dart';

import '../widget/eh_search_config_dialog.dart';
import 'jh_service.dart';
import 'local_config_service.dart';

QuickSearchService quickSearchService = QuickSearchService();

typedef QuickSearchGroup = ({String id, String name});

enum QuickSearchChange { changed, unchanged, stale, nameTaken, invalidName }

class QuickSearchEntry {
  QuickSearchEntry._(this.id, this.name, this._query, this.group, [SearchConfig? config]) : _config = config ?? SearchConfig.fromJson(_query);

  final String id;
  final String name;
  final QuickSearchGroup? group;
  final Map<String, dynamic> _query;
  final SearchConfig _config;

  SearchConfig get config => _config.copyWith();

  QuickSearchEntry _withGroup(QuickSearchGroup? group) => QuickSearchEntry._(id, name, _query, group, _config);
}

class QuickSearchService extends GetxController with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  QuickSearchService([this._storage]);

  final LocalConfigService? _storage;
  LocalConfigService get _store => _storage ?? localConfigService;

  static const _configKey = ConfigEnum.quickSearch;
  static const _metadataKey = 'quickSearchEntry';
  static const _fieldEquality = DeepCollectionEquality();

  LocalConfigSnapshot? _snapshot;
  List<QuickSearchEntry> _entries = const [];
  Map<String, SearchConfig>? _configs;
  List<QuickSearchGroup> _groups = const [];

  List<QuickSearchEntry> get quickSearchEntries => _entries;
  Map<String, SearchConfig> get quickSearchConfigs => _configs ??= Map.unmodifiable({for (final entry in _entries) entry.name: entry.config});
  List<QuickSearchGroup> get quickSearchGroups => _groups;
  final ScrollController drawerScrollController = _PersistentScrollController();

  @override
  List<JHLifeCircleBean> get initDependencies => [...super.initDependencies, _store];

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);
    await refreshBean();
  }

  @override
  Future<void> doAfterBeanReady() async {}

  void applyBeanConfig(String configString) {
    final snapshot = (value: configString, utime: '');
    _publish(snapshot, _decode(snapshot));
  }

  Future<void> refreshBean() => _store.withConfigEdit(_configKey, () async {
        final snapshot = await _store.readSnapshot(configKey: _configKey);
        if (snapshot != _snapshot) {
          _publish(snapshot, _decode(snapshot));
        }
      });

  Future<void> addQuickSearch(String name, SearchConfig searchConfig) async {
    final entry = QuickSearchEntry._(const Uuid().v4(), name, _queryJson(searchConfig), null);
    final message = await _edit((entries) {
      if (entries.any((saved) => saved.name == name)) {
        return 'sameNameExists'.tr;
      }
      for (final saved in entries) {
        if (saved._config.isSameQueryAs(entry._config)) {
          return '${'sameConfigExists'.tr}: ${saved.name}';
        }
      }
      entries.add(entry);
      return null;
    });
    toast(message ?? 'saveSuccess'.tr, isShort: message == null);
  }

  Future<QuickSearchChange> updateQuickSearch(QuickSearchEntry expected, {required String name, required SearchConfig config}) {
    final editedQuery = _queryJson(config);
    return _edit((entries) {
      final index = _indexOf(entries, expected);
      if (index == -1) {
        return QuickSearchChange.stale;
      }
      if (name.isEmpty) {
        return QuickSearchChange.invalidName;
      }
      if (name != expected.name && entries.any((entry) => entry.name == name)) {
        return QuickSearchChange.nameTaken;
      }
      final current = entries[index];
      final knownFields = _queryJson(current._config);
      final changedFields = {
        for (final field in editedQuery.entries)
          if (!_fieldEquality.equals(field.value, knownFields[field.key])) field.key: field.value,
      };
      if (name == current.name && changedFields.isEmpty) {
        return QuickSearchChange.unchanged;
      }
      entries[index] = QuickSearchEntry._(current.id, name, {...current._query, ...changedFields}, current.group);
      return QuickSearchChange.changed;
    });
  }

  Future<QuickSearchChange> removeQuickSearch(QuickSearchEntry expected) => _edit((entries) {
        final index = _indexOf(entries, expected);
        if (index == -1) {
          return QuickSearchChange.stale;
        }
        entries.removeAt(index);
        return QuickSearchChange.changed;
      });

  Future<QuickSearchChange> moveQuickSearch(QuickSearchEntry expected, {required String? groupId}) {
    return _moveQuickSearch(expected, groupId: groupId);
  }

  Future<QuickSearchChange> moveQuickSearchToNewGroup(QuickSearchEntry expected, String name) {
    return _moveQuickSearch(expected, newGroupName: name.trim());
  }

  Future<QuickSearchChange> _moveQuickSearch(QuickSearchEntry expected, {String? groupId, String? newGroupName}) => _edit((entries) {
        final index = _indexOf(entries, expected);
        if (index == -1 || entries[index].group?.id != expected.group?.id) {
          return QuickSearchChange.stale;
        }
        final entry = entries[index];
        final groups = _groupsOf(entries);
        final QuickSearchGroup? group;
        if (newGroupName != null) {
          if (newGroupName.isEmpty) {
            return QuickSearchChange.invalidName;
          }
          if (groups.values.any((group) => group.name == newGroupName)) {
            return QuickSearchChange.nameTaken;
          }
          group = (id: const Uuid().v4(), name: newGroupName);
        } else {
          group = groups[groupId];
          if (groupId != null && group == null) {
            return QuickSearchChange.stale;
          }
        }
        if (entry.group == group) {
          return QuickSearchChange.unchanged;
        }
        entries[index] = entry._withGroup(group);
        return QuickSearchChange.changed;
      });

  Future<QuickSearchChange> renameQuickSearchGroup(QuickSearchGroup group, String name) {
    return _changeGroup(group, name.trim());
  }

  Future<QuickSearchChange> removeQuickSearchGroup(QuickSearchGroup group) => _changeGroup(group, null);

  Future<QuickSearchChange> _changeGroup(QuickSearchGroup expected, String? name) => _edit((entries) {
        final groups = _groupsOf(entries);
        if (groups[expected.id] != expected) {
          return QuickSearchChange.stale;
        }
        if (name == expected.name) {
          return QuickSearchChange.unchanged;
        }
        if (name == '') {
          return QuickSearchChange.invalidName;
        }
        if (name != null && groups.values.any((group) => group.name == name)) {
          return QuickSearchChange.nameTaken;
        }
        final group = name == null ? null : (id: expected.id, name: name);
        for (final (index, entry) in entries.indexed) {
          if (entry.group?.id == expected.id) {
            entries[index] = entry._withGroup(group);
          }
        }
        return QuickSearchChange.changed;
      });

  /// Indices refer to the rows displayed when the drag began, with the destination already adjusted for removal.
  Future<QuickSearchChange> reorderQuickSearches(List<QuickSearchEntry> shown, int oldIndex, int newIndex, {bool withinGroup = true}) {
    if (oldIndex < 0 || newIndex < 0 || oldIndex >= shown.length || newIndex >= shown.length || oldIndex == newIndex) {
      return Future.value(QuickSearchChange.unchanged);
    }
    final shownIds = shown.map((entry) => entry.id).toList();
    final groupId = shown[oldIndex].group?.id;
    return _edit((entries) {
      final positions = [
        for (final (index, entry) in entries.indexed)
          if (!withinGroup || entry.group?.id == groupId) index,
      ];
      final reordered = positions.map((index) => entries[index]).toList();
      if (!const ListEquality<String>().equals(shownIds, reordered.map((entry) => entry.id).toList())) {
        return QuickSearchChange.stale;
      }
      reordered.insert(newIndex, reordered.removeAt(oldIndex));
      for (final (index, position) in positions.indexed) {
        entries[position] = reordered[index];
      }
      return QuickSearchChange.changed;
    });
  }

  Future<void> handleUpdateQuickSearch(QuickSearchEntry entry) async {
    final result = await Get.dialog<Map<String, dynamic>>(
      EHSearchConfigDialog(
        type: EHSearchConfigDialogType.update,
        quickSearchName: entry.name,
        searchConfig: entry.config,
      ),
    );
    if (result == null) {
      return;
    }
    final delete = result['delete'] == true;
    final change =
        delete ? await removeQuickSearch(entry) : await updateQuickSearch(entry, name: result['quickSearchName'], config: result['searchConfig']);
    switch (change) {
      case QuickSearchChange.changed:
      case QuickSearchChange.unchanged:
        if (!delete) {
          toast('updateSuccess'.tr);
        }
      case QuickSearchChange.nameTaken:
        toast('sameNameExists'.tr);
      case QuickSearchChange.invalidName:
        toast('pleaseInputValidName'.tr);
      case QuickSearchChange.stale:
        toast('failed'.tr);
    }
  }

  /// Applies an explicitly selected backup in its original order. Legacy disk migration uses onlyIfMissing.
  Future<void> applyQuickSearchSnapshot(String value, {bool onlyIfMissing = false}) => _store.withConfigEdit(_configKey, () async {
        final snapshot = await _store.restoreSnapshot(
          _configKey,
          value,
          onlyIfMissing: onlyIfMissing,
          validate: () {
            _decode((value: value, utime: ''));
          },
        );
        if (snapshot != _snapshot) {
          _publish(snapshot, _decode(snapshot));
        }
      });

  Future<T> _edit<T>(T Function(List<QuickSearchEntry>) edit) => _store.withConfigEdit(_configKey, () async {
        for (var attempt = 0; attempt < 5; ++attempt) {
          final snapshot = await _store.readSnapshot(configKey: _configKey);
          final current = snapshot == _snapshot ? _entries : _decode(snapshot);
          final next = current.toList();
          final result = edit(next);
          if (const ListEquality<QuickSearchEntry>().equals(current, next)) {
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
        throw StateError('Quick searches changed during the edit');
      });

  void _publish(LocalConfigSnapshot? snapshot, List<QuickSearchEntry> entries) {
    _snapshot = snapshot;
    _entries = List.unmodifiable(entries);
    _configs = null;
    _groups = List.unmodifiable(_groupsOf(entries).values);
    updateSafely();
  }

  static int _indexOf(List<QuickSearchEntry> entries, QuickSearchEntry expected) => entries.indexWhere(
        (entry) => entry.id == expected.id && entry.name == expected.name && _fieldEquality.equals(entry._query, expected._query),
      );

  static Map<String, QuickSearchGroup> _groupsOf(Iterable<QuickSearchEntry> entries) => {
        for (final entry in entries)
          if (entry.group case final group?) group.id: group,
      };

  static Map<String, dynamic> _queryJson(SearchConfig config) => {...config.toJson(), 'tags': config.tags?.map((tag) => tag.toJson()).toList()};

  static String _encode(List<QuickSearchEntry> entries) => jsonEncode({
        for (final entry in entries)
          entry.name: {
            ...entry._query,
            _metadataKey: {
              'id': entry.id,
              if (entry.group case final group?) 'group': {'id': group.id, 'name': group.name},
            },
          },
      });

  static List<QuickSearchEntry> _decode(LocalConfigSnapshot? snapshot) {
    if (snapshot == null) {
      return const [];
    }
    final map = jsonDecode(snapshot.value);
    if (map is! Map<String, dynamic>) {
      throw const FormatException('Expected an object of saved searches');
    }
    final groups = <String, QuickSearchGroup>{};
    final ids = <String>{};
    return map.entries.map((entry) {
      if (entry.value is! Map<String, dynamic>) {
        throw const FormatException('Expected a saved search object');
      }
      final query = Map<String, dynamic>.of(entry.value);
      final hasMetadata = query.containsKey(_metadataKey);
      final metadata = query.remove(_metadataKey);
      String? storedId;
      QuickSearchGroup? group;
      if (hasMetadata) {
        if (metadata case {'id': final String id} when id.trim().isNotEmpty && !ids.contains(id)) {
          storedId = id;
        } else {
          throw const FormatException('Invalid saved search identity');
        }
        if (metadata.containsKey('group')) {
          if (metadata['group'] case {'id': final String id, 'name': final String name} when id.trim().isNotEmpty && name.trim().isNotEmpty) {
            group = (id: id, name: name);
            if (groups.putIfAbsent(id, () => group!) != group) {
              throw const FormatException('Inconsistent saved search group');
            }
          } else {
            throw const FormatException('Invalid saved search group');
          }
        }
      }
      // A legacy writer can replace the row without retaining entry identities.
      var id = storedId ?? _derivedId([snapshot.utime, entry.key, query]);
      while (!ids.add(id)) {
        id = _derivedId([id, entry.key]);
      }
      try {
        return QuickSearchEntry._(id, entry.key, query, group);
      } on TypeError {
        throw const FormatException('Invalid saved search fields');
      } on RangeError {
        throw const FormatException('Invalid saved search fields');
      }
    }).toList();
  }

  static String _derivedId(Object fields) => 'legacy-${sha256.convert(utf8.encode(jsonEncode(fields)))}';
}

/// 在 attach 时自动跳回上次记录的偏移量，解决 Drawer 卸载重挂后位置丢失的问题
class _PersistentScrollController extends ScrollController {
  double _savedOffset = 0.0;

  _PersistentScrollController() : super(keepScrollOffset: false) {
    addListener(_onScroll);
  }

  void _onScroll() {
    if (hasClients) {
      _savedOffset = offset;
    }
  }

  @override
  void attach(ScrollPosition position) {
    super.attach(position);
    if (_savedOffset > 0.0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (hasClients && position.hasContentDimensions) {
          final double target = _savedOffset.clamp(position.minScrollExtent, position.maxScrollExtent);
          if ((position.pixels - target).abs() > 0.5) {
            position.jumpTo(target);
          }
        }
      });
    }
  }

  @override
  void dispose() {
    removeListener(_onScroll);
    super.dispose();
  }
}
