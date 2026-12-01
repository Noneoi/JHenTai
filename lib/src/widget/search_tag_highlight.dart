import 'package:flutter/material.dart';

import '../service/tag_translation_service.dart';

RichText highlightRawTag(BuildContext context, TagAutoCompletionMatch match, TextStyle? style, TextStyle? highlightStyle, {bool singleLine = false}) {
  final children = <TextSpan>[if (match.operator != null) TextSpan(text: match.operator, style: style)];

  if (match.namespaceMatch == null) {
    children.add(TextSpan(text: match.tagData.namespace, style: style));
  } else {
    children.addAll(
      [
        TextSpan(text: match.tagData.namespace.substring(0, match.namespaceMatch!.start), style: style),
        TextSpan(text: match.tagData.namespace.substring(match.namespaceMatch!.start, match.namespaceMatch!.end), style: highlightStyle),
        TextSpan(text: match.tagData.namespace.substring(match.namespaceMatch!.end), style: style),
      ],
    );
  }

  bool namespaceTotalMatch = match.namespaceMatch != null && match.namespaceMatch!.start == 0 && match.namespaceMatch!.end == match.tagData.namespace.length;
  children.add(TextSpan(text: ' : ', style: namespaceTotalMatch ? highlightStyle : style));

  if (match.keyMatch == null) {
    children.add(TextSpan(text: match.tagData.key, style: style));
  } else {
    children.addAll(
      [
        TextSpan(text: match.tagData.key.substring(0, match.keyMatch!.start), style: style),
        TextSpan(text: match.tagData.key.substring(match.keyMatch!.start, match.keyMatch!.end), style: highlightStyle),
        TextSpan(text: match.tagData.key.substring(match.keyMatch!.end), style: style),
      ],
    );
  }

  return RichText(
    text: TextSpan(children: children),
    maxLines: singleLine ? 1 : null,
    overflow: TextOverflow.ellipsis,
  );
}

RichText highlightTranslatedTag(BuildContext context, TagAutoCompletionMatch match, TextStyle? style, TextStyle? highlightStyle, {bool singleLine = false}) {
  final children = <TextSpan>[if (match.operator != null) TextSpan(text: match.operator, style: style)];
  final namespace = match.tagData.translatedNamespace;
  if (match.tagData.tagName == null) {
    return RichText(text: TextSpan(children: children));
  }
  if (namespace != null) {
    final range = match.translatedNamespaceMatch;
    if (range == null) {
      children.add(TextSpan(text: namespace, style: style));
    } else {
      children.addAll([
        TextSpan(text: namespace.substring(0, range.start), style: style),
        TextSpan(text: namespace.substring(range.start, range.end), style: highlightStyle),
        TextSpan(text: namespace.substring(range.end), style: style),
      ]);
    }
    final fullMatch = range != null && range.start == 0 && range.end == namespace.length;
    children.add(TextSpan(text: ' : ', style: fullMatch ? highlightStyle : style));
  }

  if (match.tagNameMatch == null) {
    children.add(TextSpan(text: match.tagData.tagName!, style: style));
  } else {
    children.addAll(
      [
        TextSpan(text: match.tagData.tagName!.substring(0, match.tagNameMatch!.start), style: style),
        TextSpan(text: match.tagData.tagName!.substring(match.tagNameMatch!.start, match.tagNameMatch!.end), style: highlightStyle),
        TextSpan(text: match.tagData.tagName!.substring(match.tagNameMatch!.end), style: style),
      ],
    );
  }

  return RichText(
    text: TextSpan(children: children),
    maxLines: singleLine ? 1 : null,
    overflow: TextOverflow.ellipsis,
  );
}
