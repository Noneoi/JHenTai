import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/favorite_form.dart';

void main() {
  const gallery = GalleryUrl(isEH: true, gid: 42, token: '1234567890');
  String readNote(String html) => EHSpiderParser.favoritePopup2GalleryNote(Headers(), html).note;

  test('the favorite note is independent of the slot counter position and presence', () {
    for (final note in ['  a & <b>\n字  ', '']) {
      final html = favoritePopupHtml(gallery, (category: 1, note: note));
      expect(readNote(html), note);
      expect(readNote(html.replaceFirst('<textarea', '<textarea name="other">ignore</textarea><textarea')), note);
      expect(readNote(html.replaceFirst('<textarea', '<div></div><textarea')), note);
      expect(readNote(html.replaceFirst('<div>1 / 1000 favorite note slots used.</div>', '')), note);
    }
  });

  test('missing, disabled and ambiguous fields never become a blank favorite note', () {
    const original = (category: 2, note: 'keep');
    final html = favoritePopupHtml(gallery, original);
    for (final malformed in [
      favoritePopupHtml(gallery, original, omitNote: true),
      html.replaceFirst('name="favnote"', 'name="unrelated"'),
      html.replaceFirst('<textarea', '<textarea disabled'),
      html.replaceFirst('<textarea', '<textarea name="favnote"></textarea><textarea'),
    ]) {
      expect(() => readNote(malformed), throwsFormatException);
    }
  });
}
