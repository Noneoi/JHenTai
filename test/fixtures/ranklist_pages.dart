import 'package:dio/dio.dart' show CancelToken, Headers;
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

/// Three site pages, with the first matching Chinese-language galleries on page two.
class FixtureRanklistLogic extends RanklistPageLogic {
  final requests = <(RanklistType, int)>[];

  @override
  Future<RanklistPageInfo> requestRanklistPage(
    RanklistType type,
    int pageIndex, {
    CancelToken? cancelToken,
    bool allowAfterCooldown = false,
    void Function(bool waiting, DateTime? until)? onWaitChanged,
  }) async {
    requests.add((type, pageIndex));
    final rows = switch (pageIndex) {
      0 => List.generate(50, (i) => (i + 1, 'Coastal Sketch ${i + 1}', i.isEven ? 'english' : '')),
      1 => [(51, 'River Atlas', 'chinese'), (52, 'River Atlas Draft', 'chinese'), (53, 'Mountain Atlas', 'english')],
      2 => [(101, 'Summit Drawings', 'english')],
      _ => throw StateError('Unexpected ranking page $pageIndex'),
    };
    String link(int index) => '<a href="?p=$index">${index + 1}</a>';
    return EHSpiderParser.ranklistPageWithRanks(Headers(), '''
      <table class="ptt"><tr>
        <td>${pageIndex == 0 ? '' : link(pageIndex - 1)}</td>
        <td>${link(2)}</td><td>${pageIndex == 2 ? '' : link(pageIndex + 1)}</td>
      </tr></table>
      <table class="itg gltc"><tbody>
        ${rows.map((row) => _row(row.$1, row.$2, row.$3)).join()}
      </tbody></table>''');
  }

  // Production parsing, navigation and filtering stay in use. The fixture has no user database.
  @override
  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) async => galleries;

  @override
  Future<List<Gallery>> translateAndBlockGalleries(List<Gallery> galleries) async => galleries;

  String _row(int rank, String title, String language) => '''
    <tr>
      <td><p>#$rank</p><p>2000</p></td><td class="gl1c"><span class="cn">Non-H</span></td>
      <td class="gl2c"><div class="glthumb"><div><img src="https://example.invalid/$rank.jpg" style="height:160px;width:120px"></div></div>
        <div><div id="posted_$rank">2026-11-28 12:00</div><div class="ir" style="background-position:-16px -1px"></div></div></td>
      <td class="gl3c glname"><a href="https://e-hentai.org/g/$rank/0123456789/"><div class="glink">$title</div></a>
        ${language.isEmpty ? '' : '<div class="gt" title="language:$language">$language</div>'}</td>
    </tr>''';
}
