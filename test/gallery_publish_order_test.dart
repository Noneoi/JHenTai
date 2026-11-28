import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/publish_order_pages.dart';

void main() {
  GalleryPageInfo parse(String html) => EHSpiderParser.galleryPage2GalleryPageInfo(Headers(), html);

  test('both navigation bars expose the complete Last cursor in every gallery layout', () {
    for (final layout in ['gltm', 'gltc', 'glte', 'gld']) {
      final list = layout == 'gld' ? '<div class="itg gld"></div>' : '<table class="itg $layout"></table>';
      for (final id in ['ulast', 'dlast']) {
        final page = parse('''
          $list
          <a id="uprev" href="?prev=918-3">Prev</a>
          <a id="unext" href="?next=741-2">Next</a>
          <a id="$id" href="/?f_search=atlas&amp;prev=42-17">Last</a>
        ''');
        expect((page.prevGid, page.nextGid, page.lastGid), ('918-3', '741-2', '42-17'), reason: '$layout / $id');
      }
    }
    for (final href in ['', '?next=123', '?prev=12oops', '?prev=', 'https://other.invalid/?prev=123', '/favorites.php?prev=123']) {
      expect(parse('<a id="ulast" href="$href">Last</a>').lastGid, isNull, reason: href);
    }
  });

  test('empty and single-page searches need only one request in either direction', () async {
    for (final ordinals in [<int>[], [4, 3, 2, 1]]) {
      for (final order in PublishDateOrder.values) {
        var reads = 0;
        final page = await fetchGalleryPageInPublishOrder(
          order: order,
          fetchPage: ({prevGid, nextGid, seek}) async {
            reads++;
            expect((prevGid, nextGid, seek), (null, null, null));
            return parse(galleryPageHtml(ordinals, total: ordinals.isEmpty ? null : 4));
          },
        );
        final expected = order == PublishDateOrder.oldestFirst ? ordinals.reversed : ordinals;
        expect(page.galleries.map((g) => g.title), expected.map((n) => 'Study $n'));
        expect(page.totalCount?.count, ordinals.isEmpty ? null : '4');
        expect((page.prevGid, page.nextGid), (null, null));
        expect(reads, 1);
      }
    }
  });

  test('an oldest-first date jump on a one-page or empty query reuses the discovery page', () async {
    for (final rows in [<int>[], [2, 1]]) {
      final calls = <(String?, String?, DateTime?)>[];
      final page = await fetchGalleryPageInPublishOrder(
        order: PublishDateOrder.oldestFirst,
        seek: DateTime(2019, 1, 1),
        fetchPage: ({prevGid, nextGid, seek}) async {
          calls.add((prevGid, nextGid, seek));
          return parse(galleryPageHtml(rows));
        },
      );
      expect(calls, [(null, null, null)]);
      expect(page.galleries.map((g) => g.title), rows.reversed.map((n) => 'Study $n'));
    }
  });
}
