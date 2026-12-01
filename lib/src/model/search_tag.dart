import '../database/database.dart';
import '../enum/eh_namespace.dart';

enum SearchTagOperator {
  include(''),
  exclude('-'),
  anyOf('~');

  const SearchTagOperator(this.prefix);

  final String prefix;

  static SearchTagOperator fromPrefix(String? prefix) => switch (prefix) {
        '-' => exclude,
        '~' => anyOf,
        _ => include,
      };
}

typedef SearchTagIdentity = ({String namespace, String key});

final aiGeneratedExclusion = const TagData(namespace: 'other', key: 'ai generated').withSearchOperator(SearchTagOperator.exclude);

// A quote can start after a namespace. Keep quoted phrases (including unfinished ones) together.
final searchTerms = RegExp(r'(?:"(?:\\.|[^"\\])*"?|[^\s"])+');
final _exactAiExclusion = RegExp(r'^,*-(?:o|other):(?:ai_generated\$|"ai[ _]generated\$"|"ai[ _]generated"\$),*$', caseSensitive: false);
final _quotedCharacter = RegExp(r'\\.|"');

bool containsHandwrittenAiExclusion(String text) =>
    text.contains('-') && searchTerms.allMatches(text).any((term) => _exactAiExclusion.hasMatch(term[0]!));

bool hasUnclosedSearchQuote(String text) => _quotedCharacter.allMatches(text).where((match) => match[0] == '"').length.isOdd;

extension SearchTagData on TagData {
  /// The composite SQLite key. Use the original values across library pages.
  SearchTagIdentity get libraryIdentity => (namespace: namespace, key: key);

  /// Search aliases compare equal. Free-form terms have no structured identity.
  SearchTagIdentity? get searchIdentity {
    if (namespace.isEmpty) {
      return null;
    }
    final name = namespace.trim().toLowerCase();
    final canonical = EHNamespace.findNameSpaceFromDescOrAbbr(name)?.desc ??
        switch (name) {
          'char' => 'character',
          'circle' => 'group',
          'lang' => 'language',
          'series' => 'parody',
          _ => name,
        };
    return (namespace: canonical, key: key.trim().toLowerCase());
  }

  SearchTagOperator get searchOperator => switch (this) {
        _OperatedSearchTag(:final operator) => operator,
        _ => SearchTagOperator.include,
      };

  bool get isAiExclusion {
    if (searchOperator != SearchTagOperator.exclude) {
      return false;
    }
    final identity = searchIdentity;
    return identity != null && identity.namespace == 'other' && identity.key.replaceAll('_', ' ') == 'ai generated';
  }

  bool get isAiExclusionShortcut => identical(this, aiGeneratedExclusion);

  String toSearchKeyword({bool withTranslation = false}) {
    if (namespace.isEmpty) {
      return key;
    }
    final prefix = searchOperator.prefix;
    if (withTranslation && tagName != null) {
      return '$prefix${translatedNamespace ?? namespace}:$tagName';
    }
    return '$prefix$namespace:"$key\$"';
  }

  TagData withSearchOperator(SearchTagOperator operator) {
    if (searchOperator == operator || namespace.isEmpty) {
      return this;
    }
    final tag = copyWith();
    return operator == SearchTagOperator.include ? tag : _OperatedSearchTag(tag, operator);
  }

  Map<String, dynamic> toSearchTagJson() {
    final data = toJson();
    if (searchOperator == SearchTagOperator.include) {
      return data;
    }
    // Older versions send a namespace-less entry verbatim. Keep that wire
    // format and add the information needed to reopen the structured editor.
    return {
      ...data,
      'namespace': '',
      '_key': toSearchKeyword(),
      'searchTagCondition': {
        'namespace': namespace,
        '_key': key,
        'operator': searchOperator.prefix,
        if (isAiExclusionShortcut) 'shortcut': 'excludeAiGenerated',
      },
    };
  }
}

// The condition moves with its immutable tag when callers edit the list.
class _OperatedSearchTag extends TagData {
  _OperatedSearchTag(TagData tag, this.operator)
      : super(
          namespace: tag.namespace,
          key: tag.key,
          translatedNamespace: tag.translatedNamespace,
          tagName: tag.tagName,
          fullTagName: tag.fullTagName,
          intro: tag.intro,
          links: tag.links,
        );

  final SearchTagOperator operator;
}

TagData searchTagFromJson(Map<String, dynamic> json) {
  final tag = TagData.fromJson(json);
  if (json['searchTagCondition'] case {'namespace': final String namespace, '_key': final String key, 'operator': final String prefix}
      when tag.namespace.isEmpty) {
    final operator = SearchTagOperator.fromPrefix(prefix);
    if (namespace.isNotEmpty && operator != SearchTagOperator.include) {
      final structured = TagData.fromJson({...json, 'namespace': namespace, '_key': key}).withSearchOperator(operator);
      // Preserve the actual query when older software edits the raw term.
      if (tag.key == structured.toSearchKeyword()) {
        if (json['searchTagCondition']['shortcut'] == 'excludeAiGenerated' && tag.key == aiGeneratedExclusion.toSearchKeyword()) {
          return aiGeneratedExclusion;
        }
        return structured;
      }
    }
  }
  return tag;
}
