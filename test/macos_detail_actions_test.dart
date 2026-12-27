import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/detail_action.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/linked_gallery_pages.dart';

void main() {
  test('Mac detail preferences preserve all eight actions after upgrades and ignore malformed entries', () {
    final prefs = PreferenceSetting();
    for (final config in ['{}', '{"macDetailActions":42}', '{"macDetailActions":{"order":{},"hidden":false}}']) {
      prefs.applyBeanConfig(config);
      expect(prefs.macDetailActions.value.order, DetailAction.values);
      expect(prefs.macDetailActions.value.hidden, isEmpty);
      expect(prefs.toConfigString(), isNot(contains('macDetailActions')));
    }
    prefs.applyBeanConfig('{"macDetailActions":{"order":["archive","unknown","archive",3,"read"],"hidden":["hh","hh",null,"bad"]}}');
    final restored = PreferenceSetting()..applyBeanConfig(prefs.toConfigString());
    expect(restored.macDetailActions.value.order, [DetailAction.archive, ...DetailAction.values.where((action) => action != DetailAction.archive)]);
    expect(restored.macDetailActions.value.hidden, {DetailAction.hh});
    for (final labels in LocaleText().keys.values) {
      for (final key in [
        'galleryInformation',
        'customizeDetailActions',
        'detailActionsHint',
        'viewRenamePetition',
        'viewExpungePetition',
        'petitionBrowserHint',
        'openPetitionInBrowser',
        'openPetitionFailed'
      ]) {
        expect(labels[key], isNotEmpty, reason: key);
      }
    }
  });

  Set<GalleryPetition> parse(String html) => EHSpiderParser.detailPage2GalleryAndDetailAndApikey(Headers(), html).galleryDetails.petitions;
  const gallery = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
  test('an absent, foreign or untrusted sidebar cannot enable petitions', () {
    final valid = detailWithPetitions(gallery);
    expect(parse(detailPageHtml(gallery)), isEmpty);
    expect(parse(detailPageHtml(gallery).replaceFirst('<p></p><p></p>', '')), isEmpty);
    expect(parse(valid), containsAll(GalleryPetition.values));
    expect(parse(valid.replaceFirst(gallery.url, 'https://untrusted.invalid/${gallery.url}')), isEmpty);
    expect(parse('$valid<div id="gd5"></div>'), isEmpty);
    final path = '${gallery.url}?act=expunge';
    for (final fake in [
      path.replaceFirst('https:', 'http:'),
      path.replaceFirst('.org', '.org.example.invalid'),
      path.replaceFirst('.org', '.org:8080'),
      path.replaceFirst('e-hentai.org', 'exhentai.org'),
      path.replaceFirst('e-hentai.org', 'guest@e-hentai.org'),
      path.replaceFirst('42', '43'),
      path.replaceFirst(galleryToken, '0000000000'),
      '$path&act=expunge',
      '$path&vote=1',
      '$path#other',
      'javascript:open("$path")',
    ]) {
      expect(parse(valid.replaceFirst(path, fake)), {GalleryPetition.rename}, reason: fake);
    }
    for (final (from, to) in [
      ('return pop_ren()', 'return pop_ren();submit()'),
      ('href="#"', 'href="https://example.invalid"'),
      ('var base_url = "https://e-hentai.org/', 'var base_url = "http://e-hentai.org/'),
      ('gallerypopups.php', 'other.php'),
      ('gid=42', 'gid=41'),
      ('&t=$galleryToken', '&t=0000000000'),
      ('&act=', '&vote=1&act='),
      ('popbase+"rename"', 'popbase+"rename&send=1"'),
      ('<script>', '<script src="https://example.invalid">'),
    ]) {
      expect(parse(valid.replaceFirst(from, to)), {GalleryPetition.expunge}, reason: to);
    }
  });
}
