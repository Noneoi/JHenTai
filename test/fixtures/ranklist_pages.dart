import 'package:dio/dio.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

typedef FixtureRankRow = (int rank, String title, String language);
typedef FixtureRankRows = List<FixtureRankRow> Function(RanklistType type, int page);

/// Synthetic ranking transport for widget tests. The optional gate runs the same
/// queue and cooldown code as the app against an injectable clock.
class FixtureRanklistLogic extends RanklistPageLogic {
  FixtureRanklistLogic({this.pageCount = 3, this.rowsOnPage = exampleRankRows, this.beforePage, this.gate, this.now = DateTime.now});

  final int pageCount;
  final FixtureRankRows rowsOnPage;
  final Future<void> Function(RanklistType, int, CancelToken?)? beforePage;
  final RanklistRequestGate? gate;
  final DateTime Function() now;
  final requests = <(RanklistType, int)>[];

  @override
  DateTime get ranklistNow => now();
  @override
  DateTime? get ranklistCooldownUntil => gate?.cooldownUntil;

  @override
  DateTime? get ranklistSiteDeadline => gate?.activeSiteDeadline;
  @override
  bool get canRecheckRanklist => gate?.canRecheckNetwork ?? false;

  @override
  Future<RanklistPageInfo> requestRanklistPage(
    RanklistType type,
    int pageIndex, {
    CancelToken? cancelToken,
    bool allowAfterCooldown = false,
    bool recheckNetwork = false,
    void Function(bool waiting, DateTime? until)? onWaitChanged,
  }) async {
    Future<Response<String>> send() async {
      requests.add((type, pageIndex));
      await beforePage?.call(type, pageIndex, cancelToken);
      return Response<String>(
        requestOptions: RequestOptions(path: '/toplist.php'),
        statusCode: 200,
        data: fixtureRanklistHtml(type, pageIndex, pageCount, rowsOnPage(type, pageIndex)),
      );
    }

    final parser = EHSpiderParser.ranklistParserFor(type.siteParameter, pageIndex);
    RanklistPageInfo? verified;
    final response = gate == null
        ? await send()
        : await gate!.request<String>(
            cancelToken: cancelToken!,
            send: send,
            allowAfterCooldown: allowAfterCooldown,
            onWaitChanged: onWaitChanged,
            validateNetworkRecheck: recheckNetwork
                ? (reply) async {
                    verified = parser(reply.headers, reply.data);
                  }
                : null,
          );
    return verified ?? parser(response.headers, response.data);
  }

  // Production parsing, navigation and filtering stay in use. The fixture has no user database.
  @override
  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) async => galleries;

  @override
  Future<void> translateGalleryTagsIfNeeded(List<Gallery> galleries) async {}

  @override
  void preloadGalleryCoversIfEnabled(List<Gallery> galleries) {}

  @override
  Stream<GalleryBlockFilter> watchGalleryBlockRules() => Stream.value((galleries) => galleries);
}

List<FixtureRankRow> exampleRankRows(RanklistType type, int page) => switch (page) {
      0 => List.generate(50, (i) => (i + 1, 'Coastal Sketch ${i + 1}', i.isEven ? 'english' : '')),
      1 => [(51, 'River Atlas', 'chinese'), (52, 'River Atlas Draft', 'chinese'), (53, 'Mountain Atlas', 'english')],
      2 => [(101, 'Summit Drawings', 'english')],
      _ => throw StateError('Unexpected ranking page $page'),
    };

String fixtureRanklistHtml(RanklistType type, int page, int count, List<FixtureRankRow> rows) {
  String link(int index) => '<a href="?tl=${type.siteParameter}&amp;p=$index">${index + 1}</a>';
  return '''
      <table class="ptt"><tr>
        <td>${page == 0 ? '' : link(page - 1)}</td><td class="ptds">${page + 1}</td>
        <td>${link(count - 1)}</td><td>${page == count - 1 ? '' : link(page + 1)}</td>
      </tr></table>
      <table class="itg gltc"><tbody>
        ${rows.map((row) => _row(row.$1, row.$2, row.$3)).join()}
      </tbody></table>''';
}

String _row(int rank, String title, String language) => '''
    <tr>
      <td><p>#$rank</p><p>2000</p></td><td class="gl1c"><span class="cn">Non-H</span></td>
      <td class="gl2c"><div class="glthumb"><div><img src="https://example.invalid/$rank.jpg" style="height:160px;width:120px"></div></div>
        <div><div id="posted_$rank">2026-11-28 12:00</div><div class="ir" style="background-position:-16px -1px"></div></div></td>
      <td class="gl3c glname"><a href="https://e-hentai.org/g/$rank/0123456789/"><div class="glink">$title</div></a>
        ${language.isEmpty ? '' : '<div class="gt" title="language:$language">$language</div>'}</td>
    </tr>''';
