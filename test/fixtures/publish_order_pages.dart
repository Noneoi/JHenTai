import 'dart:convert';

// The site serves every page newest first, including Last and date jumps.
// The two galleries on either side of the oldest/middle boundary share a minute.
String datedResultsPage({required Map<String, String> filters, String? prev, String? next, DateTime? seek}) {
  if (prev != null && next != null) {
    throw StateError('The site cannot seek in both directions');
  }
  final last = (filters['f_search'] ?? '').startsWith('atlas') ? '42-17' : '65-21';
  late int top;
  String? newer;
  String? older;
  if (seek != null || (prev == '215-6' && next == null) || (next == '706-9' && prev == null)) {
    top = 22;
    newer = '997-4';
    older = '311-8';
  } else if ((prev == last && next == null) || (next == '311-8' && prev == null)) {
    top = 11;
    newer = '215-6';
  } else if (next == null && (prev == null || prev == '997-4')) {
    top = 33;
    older = '706-9';
  } else {
    throw StateError('Unexpected gallery cursor for ${filters['f_search']}: prev=$prev, next=$next');
  }
  return galleryPageHtml(
    List.generate(11, (i) => top - i),
    filters: filters,
    total: 33,
    prev: newer,
    next: older,
    last: older == null ? null : last,
  );
}

String galleryPageHtml(
  List<int> ordinals, {
  Map<String, String> filters = const {},
  int? total,
  String? prev,
  String? next,
  String? last,
}) {
  String link(String id, String label, String parameter, String? cursor) {
    final url = Uri.https('e-hentai.org', '/', {...filters, parameter: cursor});
    final href = cursor == null ? '' : ' href="${htmlEscape.convert(url.toString())}"';
    return '<a id="$id"$href>$label</a>';
  }

  String row(int ordinal) {
    final gid = 1000 + (ordinal * 17) % 101; // IDs need not match publication order.
    final minute = ((ordinal - 1) ~/ 2).toString().padLeft(2, '0');
    return '''
      <tr>
        <td class="gl1c"><div class="cn">Non-H</div></td>
        <td class="gl2c"><div class="glthumb"><div><img src="https://example.invalid/$gid.jpg" style="height:160px;width:120px"></div></div>
          <div><div id="posted_$gid">2024-05-12 12:$minute</div><div class="ir" style="background-position:-16px -1px"></div></div></td>
        <td class="gl3c glname"><a href="https://e-hentai.org/g/$gid/0123456789/"><div class="glink">Study $ordinal</div></a></td>
        <td class="gl4c glhide"><div><a>Studio</a></div><div>32 pages</div></td>
      </tr>''';
  }

  return '''
    ${total == null ? '' : '<p class="searchtext">Found $total results.</p>'}
    ${ordinals.isEmpty ? '<p>No hits found</p>' : ''}
    <div class="searchnav"><div>
      ${link('uprev', 'Prev', 'prev', prev)} ${link('unext', 'Next', 'next', next)} ${link('ulast', 'Last', 'prev', last)}
    </div></div>
    <table class="itg gltc"><tbody>${ordinals.map(row).join()}</tbody></table>''';
}
