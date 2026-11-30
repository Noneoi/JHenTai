import 'dart:io';

import 'package:dio/dio.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart';

/// Identifies the active credentials and site for the lifetime of a selection.
typedef FavoriteSession = ({bool isEH, int revision});

enum FavoriteWriteIssue {
  cancelled,
  authenticationRequired,
  sessionChanged,
  sourceMismatch,
  invalidGallery,
  invalidCategory,
  selectionLimit,
  duplicate,
  confirmationRequired,
  alreadyFavorited,
  notFavorited,
  stateChanged,
  galleryUnavailable,
  accessDenied,
  quotaExceeded,
  rateLimited,
  connection,
  unrecognizedResponse,
  needsVerification,
}

/// Carries only a reason and deadline. Dio exceptions include the request URL,
/// cookie headers and posted note, so keep them inside the transport.
class FavoriteRequestFailure implements Exception {
  const FavoriteRequestFailure(this.issue, {this.retryAfter});

  final FavoriteWriteIssue issue;
  final DateTime? retryAfter;
}

class FavoritePopupValue {
  const FavoritePopupValue(this.category, this.note);

  final int? category;
  final String note;

  bool matches(FavoritePopupValue other) => category == other.category && note == other.note;
}

typedef FavoriteStats = ({List<String> names, List<int> counts});

final _loginText = RegExp(
  r'\b(?:you (?:must|need to|have to) (?:be logged in|log in|login)|not logged in|login required)\b',
  caseSensitive: false,
);
final _accessText = RegExp(
  r'\b(?:access denied|permission denied|you (?:do not have|lack) permission|you cannot access|not authorized|not allowed to)\b',
  caseSensitive: false,
);
final _quotaText = RegExp(
  r'\b(?:too many (?:favorites|favorite notes)|maximum number of (?:favorites|favorite notes)|'
  r'(?:favorites?|favorite notes?) (?:quota|limit)|'
  r'no (?:more |free )?favorite note slots|(?:your )?favorites list is full|'
  r'(?:reached|exceeded) (?:your |the )?(?:maximum|limit)[^.]{0,48}\bfavorit(?:e|es|ed)\b)\b',
  caseSensitive: false,
);
final _loginPath = RegExp(r'(?:^|/)(?:bounce_login\.php|login(?:\.php)?)/?$', caseSensitive: false);
final _loginAction = RegExp(r'(?:^|&)act=login(?:&|$)', caseSensitive: false);
final _crlf = RegExp(r'\r\n');

Document validateFavoriteResponse(Response<String> response, {required bool isEH, bool isSubmission = false}) {
  final status = response.statusCode;
  final location = Uri.tryParse(response.headers[HttpHeaders.locationHeader]?.firstOrNull ?? '');
  if (status == HttpStatus.unauthorized || (location != null && (_loginPath.hasMatch(location.path) || _loginAction.hasMatch(location.query)))) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.authenticationRequired);
  }
  if (status == HttpStatus.notFound || status == HttpStatus.gone) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.galleryUnavailable);
  }
  if (status == HttpStatus.forbidden) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.accessDenied);
  }
  if (status == null || status < 200 || status >= 300) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.unrecognizedResponse);
  }

  final body = response.data ?? '';
  if (!isEH && !isSubmission && body.trim().isEmpty) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.accessDenied);
  }
  final document = parse(body, generateSpans: !isSubmission);
  final messages = document.body!.clone(true);
  for (final element in messages.querySelectorAll('script, style, template, textarea, select, .nosel, table.itg')) {
    element.remove();
  }
  for (final lineBreak in messages.querySelectorAll('br')) {
    lineBreak.replaceWith(Text(' '));
  }
  final text = messages.text.replaceAll(RegExp(r'\s+'), ' ');
  if (document.querySelector('input[type="password"], form[name="ipb_login_form"]') != null || _loginText.hasMatch(text)) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.authenticationRequired);
  }
  if (_accessText.hasMatch(text)) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.accessDenied);
  }
  if (_quotaText.hasMatch(text)) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.quotaExceeded);
  }
  return document;
}

FavoritePopupValue parseFavoriteForm(Document document, Uri requestUri, String source) {
  const invalid = FavoriteRequestFailure(FavoriteWriteIssue.unrecognizedResponse);
  final fields = document.querySelectorAll('#galpop textarea[name="favnote"]');
  if (fields.length != 1) {
    throw invalid;
  }
  final field = fields.single;
  var form = field.parent;
  while (form != null && form.localName != 'form') {
    form = form.parent;
  }
  if (form == null || form.attributes['method']?.toLowerCase() != 'post' || field.attributes.containsKey('disabled')) {
    throw invalid;
  }

  // An empty action submits back to the requested popup. If the server
  // names another target explicitly, it must still be this gallery and site.
  final action = form.attributes['action'] ?? '';
  final expected = requestUri.queryParameters;
  if (action.isNotEmpty) {
    final target = requestUri.resolveUri(Uri.tryParse(action) ?? (throw invalid));
    if (target.scheme != requestUri.scheme || target.host != requestUri.host || target.port != requestUri.port || target.path != requestUri.path) {
      throw invalid;
    }
    final Map<String, List<String>> parameters;
    try {
      parameters = target.queryParametersAll;
    } on ArgumentError {
      throw invalid;
    } on FormatException {
      throw invalid;
    }
    for (final key in ['gid', 't', 'act']) {
      final values = parameters[key];
      if (values != null && (values.length != 1 || values.single != expected[key])) {
        throw invalid;
      }
    }
  }
  for (final input in form.querySelectorAll('input[type="hidden"]')) {
    final name = input.attributes['name'];
    if ((name == 'gid' || name == 't' || name == 'act') && input.attributes['value'] != expected[name]) {
      throw invalid;
    }
  }

  final choices = <String>{};
  String? checked;
  for (final input in form.querySelectorAll('input[type="radio"][name="favcat"]')) {
    final value = input.attributes['value'];
    if (value == null || !choices.add(value) || input.attributes.containsKey('disabled')) {
      throw invalid;
    }
    if (input.attributes.containsKey('checked')) {
      if (checked != null) {
        throw invalid;
      }
      checked = value;
    }
  }
  if (choices.any((value) => value != 'favdel' && !RegExp(r'^[0-9]$').hasMatch(value)) ||
      !Iterable.generate(10, (index) => '$index').every(choices.contains) ||
      checked == 'favdel') {
    throw invalid;
  }

  final submit = form.querySelectorAll('input[type="submit"], button[type="submit"]');
  if (submit.length != 1 || submit.single.attributes.containsKey('disabled')) {
    throw invalid;
  }
  final label = (submit.single.attributes['value'] ?? submit.single.text).trim();
  final note = _readNote(field, source);
  if (label == 'Add to Favorites' && note.isEmpty && !choices.contains('favdel')) {
    // The site can preselect a color even when there is no existing favorite.
    return const FavoritePopupValue(null, '');
  }
  if (label == 'Apply Changes' && checked != null) {
    return FavoritePopupValue(int.parse(checked), note);
  }
  throw invalid;
}

String _readNote(Element field, String source) {
  // Textarea parsing drops the first newline and normalizes CRLF. Decode HTML
  // entities in RCDATA while retaining the original whitespace for the POST.
  final start = field.sourceSpan?.end.offset;
  final end = field.endSourceSpan?.start.offset;
  if (start == null || end == null || end < start) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.unrecognizedResponse);
  }
  final originalStart = _originalOffset(source, start);
  final originalEnd = _originalOffset(source, end);
  if (originalEnd > source.length) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.unrecognizedResponse);
  }
  final raw = source.substring(originalStart, originalEnd);
  if (raw.contains('\u0000')) {
    throw const FavoriteRequestFailure(FavoriteWriteIssue.unrecognizedResponse);
  }
  final escapedCarriageReturns = raw.replaceAll('\r', '&#13;');
  return parse('<textarea>x$escapedCarriageReturns</textarea>').querySelector('textarea')!.text.substring(1);
}

int _originalOffset(String source, int offset) {
  // The parser's source spans index the input after collapsing CRLF pairs.
  for (final match in _crlf.allMatches(source)) {
    if (match.start >= offset) {
      break;
    }
    offset++;
  }
  return offset;
}

FavoriteStats parseFavoriteStats(Document document) {
  const invalid = FavoriteRequestFailure(FavoriteWriteIssue.unrecognizedResponse);
  final rows = document.querySelectorAll('.nosel > .fp');
  if (rows.length != 11) {
    throw invalid;
  }
  final names = <String>[];
  final counts = <int>[];
  for (final row in rows.take(10)) {
    final name = row.querySelector('div:last-child')?.text;
    final count = int.tryParse(row.querySelector('div:first-child')?.text.trim().replaceAll(',', '') ?? '');
    if (name == null || count == null || count < 0) {
      throw invalid;
    }
    names.add(name);
    counts.add(count);
  }
  return (names: names, counts: counts);
}
