import '../../database/database.dart';
import '../../enum/eh_namespace.dart';
import '../../model/gallery.dart';
import '../../model/search_tag.dart';

enum RanklistFilterAddResult { added, duplicate, invalid }

class RanklistFilter {
  final String label;
  final bool exclude;
  final String? _namespace;
  final String _value;

  const RanklistFilter._(this.label, this.exclude, this._namespace, this._value);

  static final RegExp _nonStandardWhitespace = RegExp(r'\s{2,}|[^\S ]');

  static String _normalize(String value) {
    final lower = value.trim().toLowerCase();
    return _nonStandardWhitespace.hasMatch(lower) ? lower.replaceAll(_nonStandardWhitespace, ' ') : lower;
  }

  // Unlike the user's text filters, a site rule is an exact pair of source
  // fields. Never compare titles, translated labels or tag weights here.
  static SearchTagIdentity? siteTag(TagData data) {
    final identity = data.searchIdentity;
    if (identity == null || identity.namespace.isEmpty || identity.key.isEmpty) {
      return null;
    }
    return (namespace: identity.namespace, key: _normalize(identity.key));
  }

  static RanklistFilter? parse(String input, {bool exclude = false}) {
    String label = input.trim();
    if (label.startsWith('-')) {
      label = label.substring(1).trim();
      exclude = true;
    }
    label = label.replaceAll(_nonStandardWhitespace, ' ');

    String text = label;
    String? namespace;
    final colon = label.indexOf(':');
    if (colon >= 0 && !label.startsWith('"')) {
      final prefix = _normalize(label.substring(0, colon));
      if (prefix.isEmpty) {
        return null;
      }
      if (!prefix.contains(' ') && !prefix.contains('"')) {
        namespace = EHNamespace.findNameSpaceFromDescOrAbbr(prefix)?.desc ?? prefix;
        text = label.substring(colon + 1).trim();
      }
    }

    if (namespace != null && text.endsWith(r'$')) {
      text = text.substring(0, text.length - 1).trimRight();
    }
    if (text.startsWith('"')) {
      if (text.length < 2 || !text.endsWith('"')) {
        return null;
      }
      text = text.substring(1, text.length - 1).trim();
      if (namespace != null && text.endsWith(r'$')) {
        text = text.substring(0, text.length - 1);
      }
    }

    final value = _normalize(text);
    return value.isEmpty ? null : RanklistFilter._(label, exclude, namespace, value);
  }

  bool matches(Gallery gallery) => _matchesGallery(gallery, _matchesTag, _matchesNamespace);

  bool Function(Gallery) createPredicate() {
    // Many ranked galleries share tag names. Reuse their comparisons within this pass.
    final tags = <String, bool>{};
    final namespaces = <String, bool>{};
    bool matchesTag(String name) => tags[name] ??= _matchesTag(name);
    bool matchesNamespace(String name) => namespaces[name] ??= _matchesNamespace(name);
    return (gallery) => _matchesGallery(gallery, matchesTag, matchesNamespace) != exclude;
  }

  bool _matchesGallery(Gallery gallery, bool Function(String) matchesTag, bool Function(String) matchesNamespace) {
    final namespace = _namespace;
    if (namespace == null && _normalize(gallery.title).contains(_value)) {
      return true;
    }

    for (final tags in gallery.tags.values) {
      for (final tag in tags) {
        final data = tag.tagData;
        final translatedNamespace = data.translatedNamespace;
        if (namespace != null && !matchesNamespace(data.namespace) && (translatedNamespace == null || !matchesNamespace(translatedNamespace))) {
          continue;
        }
        final name = data.tagName;
        if (matchesTag(data.key) || (name != null && matchesTag(name))) {
          return true;
        }
      }
    }
    return false;
  }

  bool _matchesNamespace(String text) => text == _namespace || _normalize(text) == _namespace;

  bool _matchesTag(String text) => _namespace == null ? _normalize(text).contains(_value) : text == _value || _normalize(text) == _value;

  @override
  bool operator ==(Object other) => other is RanklistFilter && other.exclude == exclude && other._namespace == _namespace && other._value == _value;

  @override
  int get hashCode => Object.hash(exclude, _namespace, _value);
}
