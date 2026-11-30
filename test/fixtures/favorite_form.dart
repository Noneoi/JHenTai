import 'dart:convert';

import 'package:jhentai/src/model/gallery_url.dart';

String favoritePopupHtml(GalleryUrl gallery, ({int category, String note})? existing, {bool omitNote = false, bool noChecked = false, String? action}) {
  final label = existing == null ? 'Add to Favorites' : 'Apply Changes';
  final submitTo = action ?? '?gid=${gallery.gid}&amp;t=${gallery.token}&amp;act=addfav';
  return '''
<!doctype html><title>Favorite gallery</title>
<form method="post" action="$submitTo">
  <div id="galpop"><div>
    <div>Choose a favorite color</div>
    <div class="nosel">
      ${List.generate(10, (i) => '<div><input type="radio" name="favcat" value="$i"${!noChecked && i == (existing?.category ?? 0) ? ' checked="checked"' : ''}>Fixture $i</div>').join()}
      ${existing == null ? '' : '<div><input type="radio" name="favcat" value="favdel">Remove from Favorites</div>'}
    </div>
    <div>
      ${omitNote ? '' : '<textarea name="favnote">${const HtmlEscape(HtmlEscapeMode.element).convert(existing?.note ?? '')}</textarea>'}
      <div>1 / 1000 favorite note slots used.</div>
      <input type="hidden" name="update" value="1">
      <input type="submit" name="apply" value="$label">
    </div>
  </div></div>
</form>
''';
}
