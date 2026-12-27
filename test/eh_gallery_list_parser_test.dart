import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_count.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

const _link = 'https://e-hentai.org/g/42/0123456789/';
const _title = '<div class="glink">Study</div>';
const _cover = '<img src="placeholder" data-src="cover.jpg" style="height:180px;width:100px">';
const _rating = '<div class="ir rated" style="background-position:-16px -21px"></div>';
const _badge = 'id="posted_42" title="Red" style="border-color:#f00;"';
const _date = '<s>2024-05-12 12:00</s>';
const _posted = '<div $_badge>$_date</div>';
const _tags = '''
  <div class="gt" title="language:english" style="color:#112233;background:radial-gradient(#aabbcc,#445566)"></div>
  <div class="gt" title=":untitled"></div>''';
const _header = '<tr><th>Category</th><th>Title</th></tr>';
const _ad = '<tr><td colspan="5">Ad</td></tr>';
const _lists = {
  'gltm': '''
    <table class="itg gltm"><tbody>$_header$_ad<tr>
      <td class="gl1m glcat"><div>Non-H</div></td>
      <td class="gl2m"><div class="glthumb"><div>$_cover</div></div><div><span $_badge></span>$_date</div></td>
      <td class="gl3m glname"><a href="$_link">$_title</a></td>
      <td class="gl4m">$_rating</td>
      <td class="gl5m glhide"><div><a>Studio</a></div></td>
    </tr></tbody></table>''',
  'gltc': '''
    <table class="itg gltc"><tbody>$_header$_ad<tr>
      <td class="gl1c"><div class="cn">Non-H</div></td>
      <td class="gl2c"><div class="glthumb"><div>$_cover</div></div><div>$_posted$_rating</div></td>
      <td class="gl3c glname"><a href="$_link">$_title</a>$_tags<div class="gt" title="broken"></div></td>
      <td class="gl4c glhide"><div><a>Studio</a></div><div>32 pages</div></td>
    </tr></tbody></table>''',
  'glte': '''
    <table class="itg glte"><tbody>$_ad<tr>
      <td class="gl1e"><div><a href="$_link">$_cover</a></div></td>
      <td class="gl2e"><div><a><div><div>
        <table><tbody><tr><th>Tags</th><td>$_tags</td></tr></tbody></table>
      </div></div></a></div>$_title</td>
      <td class="gl3e"><div class="cn">Non-H</div>$_posted$_rating<div><a>Studio</a></div><div>32 pages</div></td>
    </tr></tbody></table>''',
  'gld': '''
    <div class="itg gld"><div><section>
      <div class="gl3t"><a href="$_link">$_cover</a></div>$_title<span class="cs">Non-H</span>
      <div class="gl5t"><div>$_posted<div>32 pages</div>$_rating</div></div>
    </section></div></div>''',
};

const _navigation = '''
  <div class="nosel"><div class="fp">Red</div></div>
  <div class="searchnav"><div><select><option selected>Favorited Time</option></select></div></div>
  <p class="searchtext">Found 50,000+ results.</p>
  <a id="uprev" href="?prev=1&amp;prev=2">Ambiguous</a>
  <a id="unext" href="?next=65-4">Next</a>
  <a id="ulast" href="/favorites.php?prev=1">Wrong index</a>
  <a id="dprev" href="?prev=98-2">Previous</a>
  <a id="dnext" href="?next=3">Later link</a>
  <a id="dlast" href="https://exhentai.org/?prev=7-2">Last</a>''';

void main() {
  GalleryPageInfo parse(String html) => EHSpiderParser.galleryPage2GalleryPageInfo(Headers(), html);
  GalleryPageInfo resume(String html) => EHSpiderParser.resumeSearchPage2GalleryPageInfo(Headers(), html);

  for (final entry in _lists.entries) {
    final layout = entry.key;
    test('$layout reads its own fields and the first valid cursor in each direction', () {
      final page = EHSpiderParser.favoriteGalleryPage2GalleryPageInfo(Headers(), _navigation + entry.value);
      expect((page.prevGid, page.nextGid, page.lastGid), ('98-2', '65-4', '7-2'));
      expect(page.favoriteSortOrder, FavoriteSortOrder.favoritedTime);
      expect((page.totalCount?.type, page.totalCount?.count), (GalleryCountType.accurate, '50,000+'));
      final gallery = page.galleries.single;
      expect((gallery.galleryUrl.url, gallery.title, gallery.category), (_link, 'Study', 'Non-H'));
      expect((gallery.cover.url, gallery.cover.height, gallery.cover.width), ('cover.jpg', 180.0, 100.0));
      expect((gallery.hasRated, gallery.rating), (true, 3.5));
      expect((gallery.favoriteTagIndex, gallery.favoriteTagName), (1, 'Red'));
      expect((gallery.publishTime, gallery.isExpunged), ('2024-05-12 12:00', true));
      expect(gallery.pageCount, layout == 'gltm' ? null : 32);
      expect(gallery.uploader, layout == 'gld' ? null : 'Studio');
      if (layout == 'gltc' || layout == 'glte') {
        expect(gallery.language, 'english');
        expect(gallery.tags.keys, ['language', 'temp']);
        expect(gallery.tags['temp']!.single.tagData.key, 'untitled');
        final tag = gallery.tags['language']!.single;
        expect((tag.color?.toARGB32(), tag.backgroundColor?.toARGB32()), (0xff112233, 0xff445566));
      } else {
        expect(gallery.tags, isEmpty);
        expect(gallery.language, isNull);
      }
    });

    test('$layout accepts an empty listing with navigation and distinguishes an unknown error', () {
      final empty = layout == 'gld' ? '<div class="itg gld"></div>' : '<table class="itg $layout"></table>';
      final page = '<div class="searchnav">Next</div>$empty';
      expect(resume(page).galleries, isEmpty);
      expect(() => resume('$page<p>Request failed.</p>'), _siteError(EHSiteExceptionType.ehServerError));
    });

    test('$layout ignores whitespace and comments between metadata elements', () {
      final (before, after) = switch (layout) {
        'gltm' || 'gltc' => ('</div></div>', '<div>'),
        'glte' => ('<a><div>', '<div>'),
        _ => ('<div class="gl5t">', '<div>'),
      };
      for (final gap in ['\n  ', '<!-- gap -->\n']) {
        final html = entry.value.replaceFirst('$before$after', '$before$gap$after');
        expect(html, isNot(entry.value));
        final gallery = parse(html).galleries.single;
        expect((gallery.favoriteTagIndex, gallery.hasRated, gallery.publishTime), (1, true, '2024-05-12 12:00'));
        expect(gallery.pageCount, layout == 'gltm' ? null : 32);
        expect(gallery.language, layout == 'gltc' || layout == 'glte' ? 'english' : null);
      }
    });

    test('$layout keeps a usable row with missing optional fields and rejects a broken identity or cover', () {
      final partial = entry.value.replaceFirst(_rating, '').replaceFirst('<div>32 pages</div>', '');
      final gallery = parse(partial).galleries.single;
      expect((gallery.gid, gallery.hasRated, gallery.rating, gallery.pageCount), (42, false, 0.0, null));
      for (final missing in [_link, _cover]) {
        final broken = entry.value.replaceFirst(missing, '');
        expect(() => resume(broken), _siteError(EHSiteExceptionType.ehServerError));
      }
    });
  }

  test('layout precedence is independent of source order and does not mix rows', () {
    final mixed = _lists.values.toList().reversed.join();
    expect(parse(mixed).galleries.single.pageCount, isNull);
    expect(parse(_lists['gld']! + _lists['gltc']!).galleries.single.uploader, 'Studio');
  });

  test('favorite rows can omit page information and use the direct cover URL', () {
    final row = _lists['gltc']!
        .replaceFirst('gl4c glhide', 'hidden')
        .replaceFirst(' data-src="cover.jpg"', '')
        .replaceFirst(_badge, 'id="posted_42"')
        .replaceFirst('ir rated', 'ir');
    final gallery = EHSpiderParser.favoriteGalleryPage2GalleryPageInfo(Headers(), _navigation + row).galleries.single;
    expect(gallery.pageCount, isNull);
    expect(gallery.uploader, isNull);
    expect(gallery.isFavorite, isFalse);
    expect(gallery.hasRated, isFalse);
    expect(gallery.cover.url, 'placeholder');
  });

  test('extended tags and thumbnail page counts also survive a preceding metadata block', () {
    final extended = _lists['glte']!.replaceFirst('<a><div><div>', '<a><div>$_title<div>');
    final thumbnail = _lists['gld']!.replaceFirst(
      '<div>$_posted<div>32 pages</div>$_rating</div>',
      '<div>$_posted$_rating</div><div><div class="cs">Non-H</div><div>32 pages</div></div>',
    );
    expect(parse(extended).galleries.single.language, 'english');
    final gallery = parse(thumbnail).galleries.single;
    expect((gallery.pageCount, gallery.publishTime), (32, '2024-05-12 12:00'));
    expect(parse(thumbnail.replaceFirst('32 pages', '32 MB')).galleries.single.pageCount, isNull);
    expect(parse(thumbnail.replaceFirst('32 pages', '1 page')).galleries.single.pageCount, 1);
  });

  test('malformed optional styles cannot drop a row or invent a favorite folder', () {
    final partial = _lists['glte']!
        .replaceFirst('-16px -21px', '-16px')
        .replaceFirst('color:#112233;', 'color:#xyz;')
        .replaceFirst(':untitled', 'broken');
    final gallery = parse(partial).galleries.single;
    expect(gallery.tags.keys, ['language']);
    expect(gallery.tags['language']!.single.color, isNull);
    expect(gallery.rating, 0);
    final unknown = partial.replaceFirst('border-color:#f00;', 'border-color:#eee;');
    expect(() => parse(unknown), _siteError(EHSiteExceptionType.ehServerError));
  });

  test('an invalid encoded cursor and unrelated links do not obscure the other navigation bar', () {
    final page = parse('''
      <a id="first" href="?next=1"></a><a id="unext" href="?next=%FF"></a>
      <a id="ulast" href="https://other.invalid/?prev=2"></a>
      <a id="dnext" href="?next=23-8"></a><a id="dlast" href="?prev=6"></a>''');
    expect((page.nextGid, page.lastGid), ('23-8', '6'));
  });

  test('navigation and count remain available without gallery rows', () {
    final published = _navigation.replaceFirst('Favorited Time', 'Published Time').replaceFirst('50,000+', 'hundreds of');
    expect(parse(published).favoriteSortOrder, FavoriteSortOrder.publishedTime);
    expect(parse(published).totalCount?.type, GalleryCountType.hundreds);
    final unknown = published.replaceFirst('Published Time', 'Published time').replaceFirst('hundreds of', 'thousands of');
    expect(parse(unknown).favoriteSortOrder, isNull);
    expect(parse(unknown).totalCount?.type, GalleryCountType.thousands);
    expect(parse('<a id="unext" href="?next=oops">Next</a>').nextGid, isNull);
    expect(resume('<p>No hits found.</p>').totalCount, isNull);
  });

  test('only a standalone cursor failure triggers recovery, and a login takes precedence', () {
    const expired = '<p>The search cursor has expired.</p>';
    const login = '<form name="ipb_login_form"><input type="password"></form>';
    expect(() => resume(expired), throwsA(isA<SearchCursorExpired>()));
    expect(() => resume('$expired<p>Retry later</p>'), _siteError(EHSiteExceptionType.ehServerError));
    expect(() => resume('$login$expired'), _siteError(EHSiteExceptionType.internalError));
    expect(() => EHSpiderParser.searchCursorPage2GalleryPageInfo(Headers(), login), _siteError(EHSiteExceptionType.internalError));
    expect(() => EHSpiderParser.favoriteGalleryPage2GalleryPageInfo(Headers(), expired), _siteError(EHSiteExceptionType.internalError));
  });

  test('a fatal error outside the list takes precedence, the same text in a title is harmless', () {
    const fatal = 'Page load has been aborted due to a fatal error';
    final listing = _lists['gld']!.replaceFirst('Study', fatal);
    expect(resume(listing).galleries.single.title, fatal);
    expect(() => resume('$listing<p>$fatal</p>'), _siteError(EHSiteExceptionType.ehServerError));
  });
}

Matcher _siteError(EHSiteExceptionType type) => throwsA(isA<EHSiteException>()
    .having((e) => e.type, 'type', type)
    .having((e) => e.shouldPauseAllDownloadTasks, 'pause downloads', isFalse));
