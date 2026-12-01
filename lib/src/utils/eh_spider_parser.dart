import 'dart:collection';
import 'dart:convert';
import 'dart:ui';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/model/eh_raw_tag.dart';
import 'package:jhentai/src/model/gallery_archive.dart';
import 'package:jhentai/src/model/gallery_comment.dart';
import 'package:jhentai/src/model/gallery_count.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_hh_archive.dart';
import 'package:jhentai/src/model/gallery_hh_info.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_note.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_stats.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_torrent.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/profile.dart';
import 'package:jhentai/src/model/tag_set.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/utils/color_util.dart';
import 'package:jhentai/src/utils/string_uril.dart';

import '../config/ui_config.dart';
import '../consts/eh_consts.dart';
import '../database/database.dart';
import '../exception/eh_parse_exception.dart';
import '../exception/eh_site_exception.dart';
import '../model/archive_unlock_result.dart';
import '../model/detail_page_info.dart';
import '../model/gallery.dart';
import '../model/gallery_metadata.dart';
import 'byte_util.dart';
import 'check_util.dart';
import '../service/log.dart';

typedef HtmlParser<T> = T Function(Headers headers, dynamic data);

typedef RanklistPageInfo = ({List<Gallery> galleries, int pageCount, int? prevPageIndex, int? nextPageIndex, Map<Gallery, int> ranks});

HtmlParser<String> simpleParser = (headers, data) => data as String;

class EHSpiderParser {
  static Map<String, dynamic> loginPage2UserInfoOrErrorMsg(Headers headers, dynamic data) {
    Map<String, dynamic> map = {};

    /// if login success, cookieHeaders's length = 4or5, otherwise 1.
    List<String>? cookieHeaders = headers['set-cookie'];
    bool success = cookieHeaders != null && cookieHeaders.length > 2;
    if (success) {
      map['ipbMemberId'] = int.parse(
        RegExp(r'ipb_member_id=(\d+);').firstMatch(cookieHeaders.firstWhere((header) => header.contains('ipb_member_id')))!.group(1)!,
      );
      map['ipbPassHash'] = RegExp(r'ipb_pass_hash=(\w+);').firstMatch(cookieHeaders.firstWhere((header) => header.contains('ipb_pass_hash')))!.group(1)!;
    } else {
      map['errorMsg'] = _parseLoginErrorMsg(data);
    }
    return map;
  }

  static GalleryPageInfo galleryPage2GalleryPageInfo(Headers headers, dynamic data) {
    return _galleryPageDocument2GalleryPageInfo(parse(data as String));
  }

  static GalleryPageInfo searchCursorPage2GalleryPageInfo(Headers headers, dynamic data) {
    final document = parse(data as String);
    _rejectSearchLogin(document);
    return _galleryPageDocument2GalleryPageInfo(document);
  }

  static GalleryPageInfo resumeSearchPage2GalleryPageInfo(Headers headers, dynamic data) {
    final html = data as String;
    final document = parse(html);
    _rejectSearchLogin(document);
    final page = _galleryPageDocument2GalleryPageInfo(document);
    const fatalMessage = 'Page load has been aborted due to a fatal error';
    if (page.galleries.isNotEmpty && !html.contains(fatalMessage)) {
      return page;
    }
    final listing = document.querySelector('.itg.gltm, .itg.gltc, .itg.glte, .itg.gld');
    final emptyNotice = document.querySelectorAll('p, .itg, .searchtext').any((element) => _emptySearchNotice.hasMatch(element.text.trim()));
    final emptyListing = listing != null && listing.text.trim().isEmpty && document.querySelector('.searchnav') != null;
    if (page.galleries.isNotEmpty || emptyListing) {
      listing?.remove();
    }
    for (final element in document.querySelectorAll('script, style, template, textarea, select')) {
      element.remove();
    }
    final bodyText = document.body!.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final fatalFailure = bodyText.contains(fatalMessage);
    if (!fatalFailure && (page.galleries.isNotEmpty || emptyNotice || _emptySearchNotice.hasMatch(bodyText))) {
      return page;
    }
    if (_expiredSearchCursor.hasMatch(bodyText)) {
      throw const SearchCursorExpired();
    }
    if (!fatalFailure && emptyListing) {
      // Some layouts return an empty results table and navigation without the no-hits message.
      for (final element in document.querySelectorAll('.searchnav, .nosel, a#ufirst, a#uprev, a#unext, a#ulast, a#dfirst, a#dprev, a#dnext, a#dlast')) {
        element.remove();
      }
      if (document.body!.text.trim().isEmpty) {
        return page;
      }
    }
    throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
  }

  static void _rejectSearchLogin(Document document) {
    if (_isLoginPage(document)) {
      throw EHSiteException(type: EHSiteExceptionType.internalError, message: 'needLoginToOperate'.tr, shouldPauseAllDownloadTasks: false);
    }
  }

  static bool _isLoginPage(Document document) => document.querySelector('input[type="password"], form[name="ipb_login_form"]') != null;

  static final _expiredSearchCursor = RegExp(
    r'^(?:(?:invalid|expired) (?:(?:search|page) )?cursor|(?:the )?(?:(?:search|page) )?cursor (?:has expired|is expired|is invalid)|'
    r'(?:the )?(?:search )?page (?:has )?expired)[.!]?$',
    caseSensitive: false,
  );
  static final _emptySearchNotice = RegExp(r'^No hits found[.!]?$', caseSensitive: false);

  static bool isExpiredSearchCursor(String? data, {required bool gone}) {
    final raw = data?.trim() ?? '';
    if (gone && (raw.isEmpty || raw == 'Gone' || raw == '410 Gone')) {
      return true;
    }
    final document = parse(raw);
    return !_isLoginPage(document) && _expiredSearchCursor.hasMatch(document.body!.text.trim().replaceAll(RegExp(r'\s+'), ' '));
  }

  static GalleryPageInfo favoriteGalleryPage2GalleryPageInfo(Headers headers, dynamic data) {
    final document = parse(data as String);
    // A signed-out redirect can return login HTML with status 200 and no cursors.
    if (document.querySelector('.nosel > .fp') == null) {
      final needsLogin = _isLoginPage(document);
      throw EHSiteException(
        type: EHSiteExceptionType.internalError,
        message: (needsLogin ? 'needLoginToOperate' : 'ehServerError').tr,
        shouldPauseAllDownloadTasks: false,
      );
    }
    return _galleryPageDocument2GalleryPageInfo(document);
  }

  static GalleryPageInfo _galleryPageDocument2GalleryPageInfo(Document document) {
    if (document.querySelector('.itg.gltm') != null) {
      return _minimalGalleryPageDocument2GalleryPageInfo(document);
    }
    if (document.querySelector('.itg.gltc') != null) {
      return _compactGalleryPageDocument2GalleryPageInfo(document);
    }
    if (document.querySelector('.itg.glte') != null) {
      return _extendedGalleryPageDocument2GalleryListAndPageInfo(document);
    }
    if (document.querySelector('.itg.gld') != null) {
      return _thumbnailGalleryPageDocument2GalleryListAndPageInfo(document);
    }

    return _compactGalleryPageDocument2GalleryPageInfo(document);
  }

  static GalleryPageInfo _minimalGalleryPageDocument2GalleryPageInfo(Document document) {
    List<Element> galleryListElements = document.querySelectorAll('.itg.gltm > tbody > tr');
    String? sortOrderText = document.querySelector('.searchnav > div > select > option[selected]')?.text;

    return GalleryPageInfo(
      galleries: galleryListElements

          /// remove ad and table header
          .where((element) => element.children.length != 1 && element.querySelector('th') == null)
          .map(_parseMinimalGallery)
          .toList(),
      prevGid: _galleryPageDocument2Cursor(document, 'prev'),
      nextGid: _galleryPageDocument2Cursor(document, 'next'),
      lastGid: _galleryPageDocument2Cursor(document, 'last'),
      favoriteSortOrder: sortOrderText == 'Published Time'
          ? FavoriteSortOrder.publishedTime
          : sortOrderText == 'Favorited Time'
              ? FavoriteSortOrder.favoritedTime
              : null,
      totalCount: _galleryPageDocument2TotalCount(document),
    );
  }

  static GalleryPageInfo _extendedGalleryPageDocument2GalleryListAndPageInfo(Document document) {
    List<Element> galleryListElements = document.querySelectorAll('.itg.glte > tbody > tr');
    String? sortOrderText = document.querySelector('.searchnav > div > select > option[selected]')?.text;

    return GalleryPageInfo(
      galleries: galleryListElements

          /// remove ad
          .where((element) => element.children.length != 1)
          .map(_parseExtendedGallery)
          .toList(),
      prevGid: _galleryPageDocument2Cursor(document, 'prev'),
      nextGid: _galleryPageDocument2Cursor(document, 'next'),
      lastGid: _galleryPageDocument2Cursor(document, 'last'),
      favoriteSortOrder: sortOrderText == 'Published Time'
          ? FavoriteSortOrder.publishedTime
          : sortOrderText == 'Favorited Time'
              ? FavoriteSortOrder.favoritedTime
              : null,
      totalCount: _galleryPageDocument2TotalCount(document),
    );
  }

  static GalleryPageInfo _compactGalleryPageDocument2GalleryPageInfo(Document document) {
    List<Element> galleryListElements = document.querySelectorAll('.itg.gltc > tbody > tr');
    String? sortOrderText = document.querySelector('.searchnav > div > select > option[selected]')?.text;

    return GalleryPageInfo(
      galleries: galleryListElements

          /// remove ad and table header
          .where((element) => element.children.length != 1 && element.querySelector('th') == null)
          .map(_parseCompactGallery)
          .toList(),
      prevGid: _galleryPageDocument2Cursor(document, 'prev'),
      nextGid: _galleryPageDocument2Cursor(document, 'next'),
      lastGid: _galleryPageDocument2Cursor(document, 'last'),
      favoriteSortOrder: sortOrderText == 'Published Time'
          ? FavoriteSortOrder.publishedTime
          : sortOrderText == 'Favorited Time'
              ? FavoriteSortOrder.favoritedTime
              : null,
      totalCount: _galleryPageDocument2TotalCount(document),
    );
  }

  static GalleryPageInfo _thumbnailGalleryPageDocument2GalleryListAndPageInfo(Document document) {
    List<Element> galleryListElements = document.querySelectorAll('.itg.gld > div');
    String? sortOrderText = document.querySelector('.searchnav > div > select > option[selected]')?.text;

    return GalleryPageInfo(
      galleries: galleryListElements.map(_parseThumbnailGallery).toList(),
      prevGid: _galleryPageDocument2Cursor(document, 'prev'),
      nextGid: _galleryPageDocument2Cursor(document, 'next'),
      lastGid: _galleryPageDocument2Cursor(document, 'last'),
      favoriteSortOrder: sortOrderText == 'Published Time'
          ? FavoriteSortOrder.publishedTime
          : sortOrderText == 'Favorited Time'
              ? FavoriteSortOrder.favoritedTime
              : null,
      totalCount: _galleryPageDocument2TotalCount(document),
    );
  }

  static String? _galleryPageDocument2Cursor(Document document, String direction) {
    final parameter = direction == 'last' ? 'prev' : direction;
    for (final link in document.querySelectorAll('a#u$direction[href], a#d$direction[href]')) {
      final uri = Uri.tryParse(link.attributes['href']!.trim());
      if (uri == null || (direction == 'last' && !_isGalleryIndexLink(uri))) {
        continue;
      }

      try {
        final cursor = validGalleryPageCursor(uri.queryParametersAll[parameter]?.singleOrNull);
        if (cursor != null) {
          return cursor;
        }
      } on FormatException {
        // The other navigation bar may still contain a usable link.
        continue;
      }
    }
    return null;
  }

  // A Last link supplies a cursor only. The request still uses the submitted search and its filters.
  static bool _isGalleryIndexLink(Uri uri) {
    if (uri.path.isNotEmpty && uri.path != '/') {
      return false;
    }
    if (!uri.hasAuthority) {
      return !uri.hasScheme;
    }
    return (uri.scheme.isEmpty || uri.scheme == 'https') &&
        uri.userInfo.isEmpty &&
        (!uri.hasPort || uri.port == 443) &&
        (uri.host == 'e-hentai.org' || uri.host == 'exhentai.org');
  }

  static GalleryCount? _galleryPageDocument2TotalCount(Document document) {
    /// null when No hits found
    /// Found 1,465,200 results.
    /// Found 702 results.
    /// Found about 232,805 results.
    /// Found 50,000+ results.
    /// Found hundreds of results.
    /// Found thousands of results.
    String? text = document.querySelector('.searchtext')?.text;
    if (text == null) {
      return null;
    }

    if (text.contains('hundreds of')) {
      return const GalleryCount(type: GalleryCountType.hundreds);
    }
    if (text.contains('thousands of')) {
      return const GalleryCount(type: GalleryCountType.thousands);
    }

    String? count = RegExp(r'([\d,\\+]+)').firstMatch(text)?.group(1);
    if (count == null) {
      return null;
    }
    return GalleryCount(type: GalleryCountType.accurate, count: count);
  }

  static List<dynamic> ranklistPage2GalleryPageInfo(Headers headers, dynamic data) {
    final page = _parseRanklistPage(data as String, includeRanks: false);
    return [page.galleries, page.pageCount, page.prevPageIndex, page.nextPageIndex];
  }

  static RanklistPageInfo ranklistPageWithRanks(Headers headers, dynamic data) => _parseRanklistPage(data as String, includeRanks: true);

  static HtmlParser<RanklistPageInfo> ranklistParserFor(int period, int pageIndex) =>
      (_, data) => _parseRanklistPage(data as String, includeRanks: true, period: period, pageIndex: pageIndex);

  static RanklistPageInfo _parseRanklistPage(String html, {required bool includeRanks, int? period, int? pageIndex}) {
    final document = parse(html);
    final table = document.querySelector('table.itg.gltc');
    if (table == null) {
      throw _invalidRanklistPage();
    }
    final galleries = <Gallery>[];
    final ranks = includeRanks ? <Gallery, int>{} : const <Gallery, int>{};

    for (final row in table.querySelectorAll('tbody > tr')) {
      // Ignore the table header and ads.
      if (row.children.length <= 1 || row.querySelector('th') != null) {
        continue;
      }

      final rankCell = row.children.first;
      if (rankCell.classes.contains('gl1c') || row.querySelector('.gl1c') == null) {
        throw _invalidRanklistPage();
      }
      final Gallery gallery;
      try {
        gallery = _parseCompactGallery(row);
      } catch (_) {
        throw _invalidRanklistPage();
      }
      galleries.add(gallery);
      if (includeRanks) {
        // The first cell has separate paragraphs for the rank and the score.
        final text = rankCell.children.firstOrNull?.text.trim() ?? '';
        final rank = text.startsWith('#') ? int.tryParse(text.substring(1).replaceAll(',', '')) : null;
        if (rank != null && rank > 0) {
          ranks[gallery] = rank;
        }
      }
    }

    final pagination = document.querySelector('.ptt > tbody > tr')?.children;
    final countCell = switch (pagination?.length ?? 0) {
      1 => pagination!.single,
      >= 3 => pagination![pagination.length - 2],
      _ => null,
    };
    final countLink = countCell?.querySelector('a');
    final pageCount = countLink != null || countCell?.classes.contains('ptds') == true ? int.tryParse(countCell!.text.trim()) ?? -1 : -1;
    if (pageCount >= 0 && (pageCount == 0 || (countLink != null && _ranklistPageIndex(countLink, period) != pageCount - 1))) {
      throw _invalidRanklistPage();
    }
    final selected = pagination?.where((cell) => cell.classes.contains('ptds')).toList();
    if (selected != null && selected.isNotEmpty) {
      final index = int.tryParse(selected.first.text.trim());
      final link = selected.first.querySelector('a');
      if (selected.length != 1 ||
          index == null ||
          index < 1 ||
          (pageCount > 0 && index > pageCount) ||
          (link != null && _ranklistPageIndex(link, period) != index - 1) ||
          (pageIndex != null && index != pageIndex + 1)) {
        throw _invalidRanklistPage();
      }
    }

    int? cursor(Element? cell) {
      final link = cell?.querySelector('a');
      return link == null || cell!.classes.contains('ptdd') ? null : _ranklistPageIndex(link, period);
    }

    final prev = pagination != null && pagination.length >= 3 ? cursor(pagination.first) : null;
    final next = pagination != null && pagination.length >= 3 ? cursor(pagination.last) : null;
    final confirmsEmptyPage = pageIndex == null || selected?.isNotEmpty == true || pageCount == 1 || prev == pageIndex - 1 || next == pageIndex + 1;
    if ((pageCount > 0 && [pageIndex, prev, next].nonNulls.any((index) => index >= pageCount)) ||
        (pageIndex != null && ((prev != null && prev >= pageIndex) || (next != null && next <= pageIndex))) ||
        (galleries.isEmpty && (pageCount < 0 || !confirmsEmptyPage))) {
      throw _invalidRanklistPage();
    }
    return (
      galleries: galleries,
      pageCount: pageCount,
      prevPageIndex: prev,
      nextPageIndex: next,
      ranks: ranks,
    );
  }

  static int _ranklistPageIndex(Element link, int? period) {
    final href = link.attributes['href'];
    final uri = href == null ? null : Uri.tryParse(href);
    if (uri == null ||
        (uri.hasAuthority && uri.host != 'e-hentai.org') ||
        (uri.hasScheme && uri.scheme != 'https') ||
        (uri.path.isNotEmpty && uri.path != '/toplist.php' && uri.path != 'toplist.php')) {
      throw _invalidRanklistPage();
    }
    final params = uri.queryParametersAll;
    final type = params['tl'];
    final indexes = [...?params['p'], ...?params['page']];
    final index = indexes.isEmpty && type != null ? 0 : int.tryParse(indexes.singleOrNull ?? '');
    if (index == null || index < 0 || (type != null && (type.length != 1 || (period != null && type.single != '$period')))) {
      throw _invalidRanklistPage();
    }
    return index;
  }

  static EHSiteException _invalidRanklistPage() =>
      EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);

  // In some page like favorite page or ranklist page, infos like uploader, pageCount, favorited info, rated info is
  // missing. So we need to extract these infos in details page.
  static ({GalleryDetail galleryDetails, String apikey}) detailPage2GalleryAndDetailAndApikey(Headers headers, dynamic data) {
    Document document = parse(data as String);

    GalleryUrl galleryUrl = GalleryUrl.parse(document.querySelector('#gd5 > p > a')!.attributes['href']!.split('?')[0]);
    String rawTitle = document.querySelector('#gn')!.text;
    String japaneseTitle = document.querySelector('#gj')!.text;
    String coverStyle = document.querySelector('#gd1 > div')?.attributes['style'] ?? '';
    RegExpMatch coverMatch = RegExp(r'width:(\d+)px.*height:(\d+)px.*url\((.*)\)').firstMatch(coverStyle)!;
    GalleryImage cover = GalleryImage(
      url: coverMatch.group(3)!,
      height: double.parse(coverMatch.group(2)!),
      width: double.parse(coverMatch.group(1)!),
    );
    String category = document.querySelector('#gdc > .cs')!.text;
    int pageCount = int.parse((document.querySelector('#gdd > table > tbody > tr:nth-child(5) > .gdt2')?.text ?? '').split(' ')[0]);
    double rating = _parseGalleryRating(document.querySelector('#grt2')!);
    int? favoriteTagIndex = _parseFavoriteTagIndexByOffset(document);
    String? favoriteTagName = document.querySelector('#fav > .i')?.attributes['style'] == null ? null : document.querySelector('#favoritelink')?.text;
    LinkedHashMap<String, List<GalleryTag>> tags = _detailPageDocument2Tags(document);
    String language = document.querySelector('#gdd > table > tbody')?.children[3].children[1].nodes[0].text?.trim() ?? '';
    String? uploader = document.querySelector('#gdn > a')?.text;
    String publishTime = document.querySelector('#gdd > table > tbody > tr > .gdt2')?.text ?? '';
    bool isExpunged = (document.querySelector('#gdd > table > tbody > tr:nth-child(2) > .gdt2')?.text ?? '').contains('Expunged');
    final preview = _thumbnailRange(document);

    GalleryDetail galleryDetail = GalleryDetail(
      galleryUrl: galleryUrl,
      rawTitle: rawTitle,
      japaneseTitle: isEmptyOrNull(japaneseTitle) ? null : japaneseTitle,
      category: category,
      cover: cover,
      pageCount: pageCount,
      rating: rating,
      realRating: _parseGalleryDetailsRealRating(document),
      hasRated: document.querySelector('#rating_image')!.attributes['class']!.split(' ').length > 1 ? true : false,
      favoriteTagIndex: favoriteTagIndex,
      favoriteTagName: favoriteTagName,
      language: language,
      uploader: uploader,
      publishTime: publishTime,
      isExpunged: isExpunged,
      tags: tags,
      ratingCount: int.parse(document.querySelector('#rating_count')?.text ?? '0'),
      size: document.querySelector('#gdd > table > tbody')?.children[4].children[1].text ?? '',
      favoriteCount: _parseGalleryDetailsFavoriteCount(document),
      torrentCount: RegExp(r'\d+').firstMatch(document.querySelector('#gd5')?.children[2].querySelector('a')?.text ?? '')?.group(0) ?? '0',
      torrentPageUrl: document.querySelector('#gd5')?.children[2].querySelector('a')?.attributes['onclick']?.split('\'')[1] ?? '',
      archivePageUrl: document.querySelector('#gd5')?.children[1].querySelector('a')?.attributes['onclick']?.split('\'')[1] ?? '',
      parentGalleryUrl: GalleryUrl.tryParse(document.querySelector('#gdd > table > tbody > tr:nth-child(1) > .gdt2 > a')?.attributes['href'] ?? ''),
      childrenGalleries: _detailPageDocument2ChildrenGalleries(document),
      comments: _parseGalleryDetailsComments(document.querySelectorAll('#cdiv > .c1')),
      thumbnails: _detailPageDocument2Thumbnails(document),
      thumbnailsPageCount: _detailPageDocument2ThumbnailsPageCount(document),
      previewRange: preview != null && preview.count == pageCount && preview.first == 0 && preview.last >= 0 && preview.last < pageCount
          ? (first: preview.first, last: preview.last)
          : null,
    );

    String script = document.querySelector('.gm')?.previousElementSibling?.previousElementSibling?.text ?? '';
    String apikey = RegExp(r'var apikey = "(\w+)"').firstMatch(script)?.group(1) ?? '';

    return (galleryDetails: galleryDetail, apikey: apikey);
  }

  static LinkedHashMap<String, List<GalleryTag>> _detailPageDocument2Tags(Document document) {
    LinkedHashMap<String, List<GalleryTag>> tags = LinkedHashMap();

    List<Element> trs = document.querySelectorAll('#taglist > table > tbody > tr').toList();
    for (Element tr in trs) {
      List<Element> tagDivs = tr.querySelectorAll('td:nth-child(1) > div').toList();
      for (Element tagDiv in tagDivs) {
        /// eg: language:english
        String pair = tagDiv.attributes['id'] ?? '';
        if (pair.isEmpty) {
          continue;
        }

        /// some tag doesn't has a type
        List<String> list = pair.split(':').toList();
        String namespace = list.length == 2 && list[0].isNotEmpty ? list[0].split('_')[1] : 'temp';
        String key = list.length == 1 ? list[0].substring(3).replaceAll('_', ' ') : list[1].replaceAll('_', ' ');

        String? tagClass = tagDiv.attributes['class'];
        EHTagStatus tagStatus = tagClass == 'gt'
            ? EHTagStatus.confidence
            : tagClass == 'gtl'
                ? EHTagStatus.skepticism
                : tagClass == 'gtw'
                    ? EHTagStatus.incorrect
                    : EHTagStatus.confidence;

        String? tagVoteClass = tagDiv.querySelector('a')?.attributes['class'];
        EHTagVoteStatus voteStatus = tagVoteClass == 'tup'
            ? EHTagVoteStatus.up
            : tagVoteClass == 'tdn'
                ? EHTagVoteStatus.down
                : EHTagVoteStatus.none;

        tags.putIfAbsent(namespace, () => []).add(
              GalleryTag(
                tagData: TagData(namespace: namespace, key: key),
                tagStatus: tagStatus,
                voteStatus: voteStatus,
              ),
            );
      }
    }
    return tags;
  }

  static List<GalleryThumbnail> detailPage2Thumbnails(Headers headers, dynamic data) {
    Document document = parse(data as String);
    return _detailPageDocument2Thumbnails(document);
  }

  static final _showingImages = RegExp(r'Showing (\d+) - (\d+) of (\d+) images');

  static ({int first, int last, int count})? _thumbnailRange(Document document) {
    final description = document.querySelector('.gtb > .gpc')?.text.replaceAll(',', '');
    final match = description == null ? null : _showingImages.firstMatch(description);
    return match == null ? null : (first: int.parse(match[1]!) - 1, last: int.parse(match[2]!) - 1, count: int.parse(match[3]!));
  }

  static DetailPageInfo detailPage2RangeAndThumbnails(Headers headers, dynamic data) {
    final document = parse(data as String);
    final range = _thumbnailRange(document);
    if (range == null) {
      throw const FormatException('Missing thumbnail range');
    }
    return DetailPageInfo(
      imageNoFrom: range.first,
      imageNoTo: range.last,
      imageCount: range.count,
      currentPageNo: int.parse(document.querySelector('.ptds > a')!.text),
      pageCount: _detailPageDocument2ThumbnailsPageCount(document),
      thumbnails: _detailPageDocument2Thumbnails(document),
    );
  }

  static List<GalleryThumbnail> _detailPageDocument2Thumbnails(Document document) {
    // 2024-10-15 update
    Element thumbNailRoot = document.querySelector('#gdt')!;
    if (thumbNailRoot.classes.isNotEmpty) {
      return _parseGalleryDetailsForNewThumbnails(thumbNailRoot);
    }

    List<Element> thumbNailElements = document.querySelectorAll('#gdt > .gdtm');
    if (thumbNailElements.isNotEmpty) {
      return _parseGalleryDetailsForOldSmallThumbnails(thumbNailElements);
    }
    thumbNailElements = document.querySelectorAll('#gdt > .gdtl');
    return _parseGalleryDetailsForOldLargeThumbnails(thumbNailElements);
  }

  static int _detailPageDocument2ThumbnailsPageCount(Document document) {
    Element? tr = document.querySelector('.ptt > tbody > tr');
    if (tr == null || tr.children.isEmpty) {
      return 0;
    }
    Element td = tr.children[tr.children.length - 2];
    return int.parse(td.querySelector('a')!.text);
  }

  static List<GalleryComment> detailPage2Comments(Headers headers, dynamic data) {
    Document document = parse(data as String);
    List<Element> commentElements = document.querySelectorAll('#cdiv > .c1');
    return _parseGalleryDetailsComments(commentElements);
  }

  static GalleryMetadata galleryMetadataJson2GalleryMetadata(Headers headers, dynamic data) =>
      _parseGalleryMetadata(_galleryMetadataEntries(data, allowEmpty: false).first as Map);

  static ({int filesize, int posted}) galleryMetadataJson2FileSizeAndPosted(Headers headers, dynamic data) {
    final map = _galleryMetadataEntries(data, allowEmpty: false).first as Map;
    return (filesize: map['filesize'] as int, posted: int.parse(map['posted']));
  }

  static List<GalleryMetadata> galleryMetadataJson2GalleryMetadatas(Headers headers, dynamic data) =>
      [for (final item in _galleryMetadataEntries(data, allowEmpty: false)) _parseGalleryMetadata(item as Map)];

  /// Index each unambiguous API entry independently. Null represents an error,
  /// invalid metadata, or more than one response for the same GID.
  static Map<int, GalleryMetadata?> galleryMetadataJson2GalleryMetadatasByGid(Headers headers, dynamic data) {
    final result = <int, GalleryMetadata?>{};
    for (final entry in _galleryMetadataEntries(data, allowEmpty: true)) {
      if (entry is! Map || entry['gid'] is! int) {
        continue;
      }
      final gid = entry['gid'] as int;
      final token = entry['token'];
      final count = entry['filecount'];
      if (result.containsKey(gid) ||
          entry.containsKey('error') ||
          token is! String ||
          !GalleryUrl.isValidToken(token) ||
          count is! String ||
          !_galleryPageCountPattern.hasMatch(count)) {
        result[gid] = null;
        continue;
      }

      try {
        final metadata = _parseGalleryMetadata(entry);
        result[gid] = metadata.pageCount > 0 && metadata.pageCount <= EHConsts.maxGalleryPageCount ? metadata : null;
      } on FormatException {
        result[gid] = null;
      } on TypeError {
        result[gid] = null;
      } on ArgumentError {
        result[gid] = null;
      }
    }
    return result;
  }

  static final _galleryPageCountPattern = RegExp(r'^[0-9]+$');

  static List _galleryMetadataEntries(Object? data, {required bool allowEmpty}) {
    final body = data is String ? json.decode(data) : data;
    final entries = body is Map ? body['gmetadata'] : null;
    if (entries is! List || (!allowEmpty && entries.isEmpty)) {
      throw EHParseException(type: EHParseExceptionType.getMetaDataFailed, message: 'getMetaDataFailed'.tr, shouldPauseAllDownloadTasks: false);
    }
    return entries;
  }

  static GalleryMetadata _parseGalleryMetadata(Map<Object?, Object?> item) {
    final filesize = item['filesize'] as num;
    if (!filesize.isFinite || filesize < 0) {
      throw const FormatException('Invalid gallery file size');
    }
    final tags = (item['tags'] as List).cast<String>().map((str) {
      final list = str.split(':');
      final namespace = list.length == 2 ? list[0] : 'temp';
      final key = list.length == 2 ? list[1] : list[0];
      return GalleryTag(tagData: TagData(namespace: namespace, key: key));
    });
    final tagsMap = LinkedHashMap.of(tags.groupListsBy((tag) => tag.tagData.namespace));
    final language = tagsMap['language']?.firstWhereOrNull((tag) => tag.tagData.key != 'translated')?.tagData.key;

    return GalleryMetadata(
      galleryUrl: GalleryUrl(isEH: true, gid: item['gid'] as int, token: item['token'] as String),
      title: item['title'] as String,
      japaneseTitle: item['title_jpn'] as String,
      category: item['category'] as String,
      cover: GalleryImage(url: item['thumb'] as String),
      pageCount: int.parse(item['filecount'] as String),
      rating: double.parse(item['rating'] as String),
      language: language ?? 'Japanese',
      uploader: item['uploader'] != '(Disowned)' ? item['uploader'] as String? : null,
      publishTime: DateTime.fromMillisecondsSinceEpoch(int.parse(item['posted'] as String) * 1000, isUtc: true).toString(),
      isExpunged: item['expunged'] as bool,
      size: byte2String(filesize.toDouble()),
      torrentCount: int.parse(item['torrentcount'] as String),
      tags: tagsMap,
    );
  }

  static String? forumPage2UserName(Headers headers, dynamic data) {
    Document document = parse(data as String);

    return document.querySelector('.home > b > a')?.text;
  }

  static Map<String, String?>? profilePage2UserInfo(Headers headers, dynamic data) {
    Document document = parse(data as String);

    /// cookie is wrong, not logged in
    if (document.querySelector('.pcen') != null) {
      return null;
    }

    String nickName = document.querySelector('#profilename')!.text;
    String userName = document.querySelector('.home > b > a')!.text;
    String? avatarImgUrl = document.querySelector('#profilename')?.nextElementSibling?.nextElementSibling?.querySelector('img')?.attributes['src'];

    return {'userName': userName, 'avatarImgUrl': avatarImgUrl, 'nickName': nickName};
  }

  static List<String> favoritePopup2FavoriteTagNames(Headers headers, dynamic data) {
    Document document = parse(data as String);
    List<Element> divs = document.querySelectorAll('.nosel > div');
    return divs.map((div) => div.querySelector('div:nth-child(5)')?.text ?? '').toList();
  }

  static GalleryNote favoritePopup2GalleryNote(Headers headers, dynamic data) {
    Document document = parse(data as String);

    String note = document.querySelector('#galpop > div > div:nth-child(3) > textarea')!.text;

    /// 1 / 1000 favorite note slots used. [?]
    String usedSlotDesc = document.querySelector('#galpop > div > div:nth-child(3) > div:nth-child(6)')!.text;

    return GalleryNote(note: note);
  }

  static Map<String, List> favoritePage2FavoriteTagsAndCounts(Headers headers, dynamic data) {
    String html = data as String;
    Document document = parse(html);
    List<Element> divs = document.querySelectorAll('.nosel > .fp');

    /// not favorite tag
    divs.removeLast();

    List<String> favoriteTagNames = [];
    List<int> favoriteCounts = [];

    for (Element div in divs) {
      String tagName = div.querySelector('div:last-child')?.text ?? '';
      int favoriteCount = int.parse(div.querySelector('div:first-child')?.text ?? '0');
      favoriteTagNames.add(tagName);
      favoriteCounts.add(favoriteCount);
    }

    if (favoriteTagNames.length < 10 || favoriteCounts.length < 10) {
      log.uploadError(
        Exception('Favorites parsed error!'),
        extraInfos: {
          'html': html,
          'favoriteTagNames': favoriteTagNames,
          'favoriteCounts': favoriteCounts,
        },
      );
    }

    return {
      'favoriteTagNames': favoriteTagNames,
      'favoriteCounts': favoriteCounts,
    };
  }

  static ({GalleryUrl gallery, int? pageNo, String? imageHash})? imagePage2LinkTarget(Headers headers, dynamic data) {
    final document = parse(data as String);
    final gallery = GalleryUrl.tryParse(document.querySelector('#i5 > .sb > a')?.attributes['href'] ?? '');
    final imageSource = document.querySelector('#img')?.attributes['src'];
    if (gallery == null || imageSource == null || imageSource.trim().isEmpty) {
      return null;
    }
    final pageNo = int.tryParse(document.querySelector('.sn > div > span')?.text.trim() ?? '');
    final hashLink = document.querySelector('#i6 a[href*="f_shash="]')?.attributes['href'];
    final imageHash = Uri.tryParse(hashLink ?? '')?.queryParameters['f_shash'];
    return (gallery: gallery, pageNo: pageNo, imageHash: imageHash);
  }

  static GalleryImage imagePage2GalleryImage(Headers headers, dynamic data) {
    String html = data as String;
    Document document = parse(html);
    Element? img = document.querySelector('#img');
    if (img == null && document.querySelector('#pane_images') != null) {
      throw EHParseException(type: EHParseExceptionType.unsupportedImagePageStyle, message: 'unsupportedImagePageStyle'.tr);
    }

    /// height: 1600px; width: 1124px;
    String style = img!.attributes['style']!;
    String url = img.attributes['src']!;
    if (url == EHConsts.EH509ImageUrl || url == EHConsts.EX509ImageUrl) {
      throw EHParseException(type: EHParseExceptionType.exceedLimit, message: 'exceedImageLimits'.tr);
    }
    double height = double.parse(RegExp(r'height:(\d+)px').firstMatch(style)!.group(1)!);
    double width = double.parse(RegExp(r'width:(\d+)px').firstMatch(style)!.group(1)!);

    Element hashElement = document.querySelector('#i6 div a')!;
    String imageHash = RegExp(r'f_shash=(\w+)').firstMatch(hashElement.attributes['href']!)!.group(1)!;

    Element? originalImg = document.querySelector('#i6 a[id]')?.parent?.nextElementSibling?.querySelector('a');
    String? originalImgHref = originalImg?.attributes['href'];
    RegExpMatch? originalImgWidthAndHeight = RegExp(r'(\d+) x (\d+)').firstMatch(originalImg?.text ?? '');
    double? originalImgWidth = double.tryParse(originalImgWidthAndHeight?.group(1) ?? '');
    double? originalImgHeight = double.tryParse(originalImgWidthAndHeight?.group(2) ?? '');

    /// return nl('WZG-474997')
    Element reloadKeyElement = document.querySelector('#loadfail')!;
    String reloadKey = RegExp(r"return nl\('(.*)'\)").firstMatch(reloadKeyElement.attributes['onclick']!)!.group(1)!;

    return GalleryImage(
      url: url,
      height: height,
      width: width,
      originalImageUrl: originalImgHref,
      originalImageWidth: originalImgWidth,
      originalImageHeight: originalImgHeight,
      reloadKey: reloadKey,
      imageHash: imageHash,
    );
  }

  static String? sendComment2ErrorMsg(Headers headers, dynamic data) {
    if (data?.isEmpty ?? true) {
      return null;
    }
    Document document = parse(data);
    return document.querySelector('p.br')?.text;
  }

  static List<GalleryTorrent> torrentPage2GalleryTorrent(Headers headers, dynamic data) {
    Document document = parse(data as String);

    List<Element> torrentForms = document.querySelectorAll('#torrentinfo > div > form');

    /// expunged
    torrentForms.removeWhere((form) => form.querySelector('div > table > tbody > tr:nth-child(4) > td > a') == null);

    return torrentForms.map(
      (form) {
        List<Element> trs = form.querySelectorAll('div > table > tbody > tr');
        return GalleryTorrent(
          title: trs[2].querySelector('td > a')!.text,
          postTime: trs[0].querySelector('td:nth-child(1) > span:nth-child(2)')!.text,
          size: trs[0].querySelector('td:nth-child(3)')!.text.substring(6),
          seeds: int.parse(trs[0].querySelector('td:nth-child(7)')!.text.substring(7)),
          peers: int.parse(trs[0].querySelector('td:nth-child(9)')!.text.substring(7)),
          downloads: int.parse(trs[0].querySelector('td:nth-child(11)')!.text.substring(11)),
          uploader: trs[1].querySelector('td:nth-child(1)')!.text.substring(10),
          torrentUrl: trs[2].querySelector('td > a')!.attributes['href']!,
          magnetUrl: 'magnet:?xt=urn:btih:${trs[2].querySelector('td > a')!.attributes['href']!.split('.')[1].split('/').last}',
          outdated: trs[0].querySelector('td:nth-child(1) > span:nth-child(2)')!.attributes['style']?.contains('color:red') ?? false,
        );
      },
    ).toList();
  }

  static ({
    bool preferJapaneseTitle,
    List<Profile> profiles,
    FrontPageDisplayType frontPageDisplayType,
    bool isLargeThumbnail,
    int thumbnailRows,
  }) settingPage2SiteSetting(Headers headers, dynamic data) {
    Document document = parse(data as String);
    List<Element> items = document.querySelectorAll('.optouter');

    List<Element> profileElements = document.querySelectorAll('#profile_form > select > option');
    List<Profile> profiles = profileElements
        .map((e) => Profile(
              number: int.parse(e.attributes['value']!),
              name: e.text,
              selected: e.attributes['selected'] != null,
            ))
        .toList();

    Element frontPageSetting = items[8];
    String type = frontPageSetting.querySelector('div > p > label > input[checked=checked]')!.parent!.text;

    FrontPageDisplayType frontPageDisplayType;
    switch (type) {
      case ' Minimal':
        frontPageDisplayType = FrontPageDisplayType.minimal;
        break;
      case ' Minimal+':
        frontPageDisplayType = FrontPageDisplayType.minimalPlus;
        break;
      case ' Compact':
        frontPageDisplayType = FrontPageDisplayType.compact;
        break;
      case ' Extended':
        frontPageDisplayType = FrontPageDisplayType.extended;
        break;
      case ' Thumbnail':
        frontPageDisplayType = FrontPageDisplayType.thumbnail;
        break;
      default:
        frontPageDisplayType = FrontPageDisplayType.minimal;
    }

    bool preferJapaneseTitle = document.querySelector('#tl_1')?.attributes['checked'] != null;
    // 2024-10-15 update
    bool isNewThumbnailSizeSetting = document.querySelectorAll('#tssel > div').length > 2;
    String? thumbnailSize = document.querySelector('#tssel > div > label > input[checked=checked]')?.parent?.text;
    bool isLargeThumbnail = isNewThumbnailSizeSetting ? thumbnailSize != ' Small' : thumbnailSize == ' Large';
    int thumbnailRows = int.parse(document.querySelector('#trsel > div > label > input[checked=checked]')?.parent?.text ?? '4');

    return (
      preferJapaneseTitle: preferJapaneseTitle,
      profiles: profiles,
      frontPageDisplayType: frontPageDisplayType,
      isLargeThumbnail: isLargeThumbnail,
      thumbnailRows: thumbnailRows,
    );
  }

  static ({bool isDonator, int? currentConsumption, int? totalLimit, int? resetCost}) homePage2ImageLimit(Headers headers, dynamic data) {
    Document document = parse(data as String);

    bool isDonator = document.querySelector('.stuffbox > .homebox > form > p > input[value="Reset Quota"]') != null;
    if (!isDonator) {
      return (
        isDonator: isDonator,
        currentConsumption: null,
        totalLimit: null,
        resetCost: null,
      );
    }

    return (
      isDonator: isDonator,
      currentConsumption: int.parse(document.querySelector('.stuffbox > .homebox > p > strong:nth-child(1)')!.text.replaceAll(',', '')),
      totalLimit: int.parse(document.querySelector('.stuffbox > .homebox > p > strong:nth-child(3)')!.text.replaceAll(',', '')),
      resetCost: int.parse(document.querySelector('.stuffbox > .homebox > p:nth-child(3) > strong')!.text.replaceAll(',', '')),
    );
  }

  static ({List<({int number, String name})> tagSets, bool tagSetEnable, Color? tagSetBackgroundColor, List<WatchedTag> tags, String apikey})
      myTagsPage2TagSetNamesAndTagSetsAndApikey(Headers headers, dynamic data) {
    Document document = parse(data as String);

    List<Element> options = document.querySelectorAll('#tagset_outer > div > select > option');
    List<({int number, String name})> tagSets = options.map((o) => (number: int.parse(o.attributes['value']!), name: o.text)).toList();

    bool tagSetEnable = document.querySelector('#tagset_enable[checked]') != null;
    Color? tagSetBackgroundColor = aRGBString2Color(document.querySelector('#tagcolor')?.attributes['value']);

    List<Element> tagDivs = document.querySelectorAll('#usertags_outer > div');
    List<WatchedTag> tags = tagDivs.where((element) => element.id != 'usertag_0').map(
      (div) {
        String tagId = div.id!.replaceFirst('usertag_', '');
        String title = div.querySelector('#tagpreview_$tagId')?.attributes['title'] ?? '';
        List<String> list = title.split(':').toList();
        String namespace = list.length == 2 && list[0].isNotEmpty ? list[0] : 'temp';
        String key = list.length == 2 ? list[1] : list[0];
        TagData tagData = TagData(namespace: namespace, key: key);

        return WatchedTag(
          tagId: int.parse(tagId),
          tagData: tagData,
          watched: div.querySelector('#tagwatch_$tagId[checked]') != null,
          hidden: div.querySelector('#taghide_$tagId[checked]') != null,
          backgroundColor: aRGBString2Color(div.querySelector('#tagcolor_$tagId')?.attributes['value']),
          weight: int.tryParse(div.querySelector('#tagweight_$tagId')?.attributes['value'] ?? '0') ?? 0,
        );
      },
    ).toList();

    String apikey = RegExp(r'apikey = \"(.*)\"').firstMatch(document.querySelector('#outer > script:nth-child(1)')!.text)!.group(1)!;

    return (
      tagSets: tagSets,
      tagSetEnable: tagSetEnable,
      tagSetBackgroundColor: tagSetBackgroundColor,
      tags: tags,
      apikey: apikey,
    );
  }

  static GalleryStats statPage2GalleryStats(Headers headers, dynamic data) {
    Document document = parse(data as String);

    /// Ranking is only available for owner
    Element? rankScoreTbody = document.querySelector('.stuffbox > table > tbody');
    List<Element> graphs = document.querySelectorAll('#graphs > div');
    Element yearlyStatTbody = graphs[2].querySelector('table > tbody')!;
    Element monthlyStatTbody = graphs[1].querySelector('table > tbody')!;
    Element dailyStatTbody = graphs[0].querySelector('table > tbody')!;

    return GalleryStats(
      totalVisits: int.parse(document.querySelector('.stuffbox > p > strong')!.text.replaceAll(',', '')),
      allTimeRanking: int.tryParse(rankScoreTbody?.querySelector('tr:nth-child(2) > td:nth-child(4)')?.text.replaceAll(',', '') ?? ''),
      allTimeScore: int.tryParse(rankScoreTbody?.querySelector('tr:nth-child(2) > td:nth-child(5)')?.text.replaceAll(',', '') ?? ''),
      yearRanking: int.tryParse(rankScoreTbody?.querySelector('tr:nth-child(4) > td:nth-child(4)')?.text.replaceAll(',', '') ?? ''),
      yearScore: int.tryParse(rankScoreTbody?.querySelector('tr:nth-child(4) > td:nth-child(5)')?.text.replaceAll(',', '') ?? ''),
      monthRanking: int.tryParse(rankScoreTbody?.querySelector('tr:nth-child(6) > td:nth-child(4)')?.text.replaceAll(',', '') ?? ''),
      monthScore: int.tryParse(rankScoreTbody?.querySelector('tr:nth-child(6) > td:nth-child(5)')?.text.replaceAll(',', '') ?? ''),
      dayRanking: int.tryParse(rankScoreTbody?.querySelector('tr:nth-child(8) > td:nth-child(4)')?.text.replaceAll(',', '') ?? ''),
      dayScore: int.tryParse(rankScoreTbody?.querySelector('tr:nth-child(8) > td:nth-child(5)')?.text.replaceAll(',', '') ?? ''),
      yearlyStats: _parseStats(yearlyStatTbody),
      monthlyStats: _parseStats(monthlyStatTbody),
      dailyStats: _parseStats(dailyStatTbody),
    );
  }

  static ({String? dawnInfo, String? hvUrl}) newsPage2Event(Headers headers, dynamic data) {
    Document document = parse(data as String);

    Element? eventPane = document.querySelector('#eventpane');
    if (eventPane == null) {
      return (dawnInfo: null, hvUrl: null);
    }

    String? hvUrl = eventPane.querySelector('div > a')?.attributes['href'];

    /// You gain 30 EXP, 2,100 Credits , 2,000 GP and 76 Hath!
    String? dawnInfo = eventPane.querySelector('div > p:nth-child(2)')?.text;

    return (dawnInfo: dawnInfo, hvUrl: hvUrl);
  }

  static String imageLookup2RedirectUrl(Headers headers, dynamic data) {
    return headers['Location']!.first;
  }

  static ArchiveUnlockResult unlockArchivePage2DownloadArchivePageUrl(Headers headers, dynamic data) {
    String str = data as String;
    if (str.startsWith('You do not have enough funds to download this archive. Obtain some Credits or GP and try again.')) {
      return ArchiveUnlockResult(success: false, msg: str);
    }

    Document document = parse(str);
    return ArchiveUnlockResult(success: true, msg: 'success', url: document.querySelector('#continue > a')?.attributes['href']);
  }

  static String downloadArchivePage2DownloadUrl(Headers headers, dynamic data) {
    Document document = parse(data as String);

    return document.querySelector('#db > p > a')!.attributes['href']!;
  }

  static Map<String, dynamic> galleryRatingResponse2RatingInfo(Headers headers, dynamic data) {
    Map<String, dynamic> respMap = jsonDecode(data as String);

    return {
      'rating_usr': double.parse(respMap['rating_usr'].toString()),
      'rating_cnt': respMap['rating_cnt'],
      'rating_avg': double.parse(respMap['rating_avg'].toString()),
    };
  }

  static String? voteTagResponse2ErrorMessage(Headers headers, dynamic data) {
    Map<String, dynamic> respMap = jsonDecode(data as String);

    if (respMap['error'] != null) {
      return respMap['error'];
    }

    return null;
  }

  static int? votingCommentResponse2Score(Headers headers, dynamic data) {
    int? score = jsonDecode(data)['comment_score'];

    CheckUtil.build(() => score != null, errorMsg: "Voting comment result score shouldn't be null!").withUploadParam(data).check();

    return score;
  }

  static void addTagSetResponse2Result(Headers headers, dynamic data) {
    if (data is String && data.contains('No more tags can be added to this tagset')) {
      throw EHParseException(
        type: EHParseExceptionType.tagSetExceedLimit,
        message: 'tagSetExceedLimit'.tr,
        shouldPauseAllDownloadTasks: false,
      );
    }
  }

  static String _parseLoginErrorMsg(String html) {
    if (html.contains('The captcha was not entered correctly')) {
      return 'needCaptcha';
    }
    return 'userNameOrPasswordMismatch';
  }

  static GalleryArchive archivePage2Archive(Headers headers, dynamic data) {
    Document document = parse(data as String);
    return GalleryArchive(
      gpCount: int.tryParse(
        RegExp(r'([\d,]+) GP').firstMatch(document.querySelector('#db > p:nth-child(4)')?.text ?? '')?.group(1)?.replaceAll(',', '') ?? '',
      ),
      creditCount: int.tryParse(
        RegExp(r'([\d,]+) Credits').firstMatch(document.querySelector('#db > p:nth-child(4)')?.text ?? '')?.group(1)?.replaceAll(',', '') ?? '',
      ),
      originalCost: document.querySelector('#db > div > div > div > strong')!.text.replaceAll(',', ''),
      originalSize: document.querySelector('#db > div > div > p > strong')!.text,
      downloadOriginalHint: document.querySelector('#db > div > div > form > div > input')!.attributes['value']!,
      resampleCost: document.querySelector('#db > div > div:nth-child(3) > div > strong')?.text.replaceAll(',', '') ?? '',
      resampleSize: document.querySelector('#db > div > div:nth-child(3) > p > strong')?.text,
      downloadResampleHint: document.querySelector('#db > div > div:nth-child(3) > form > div > input')!.attributes['value']!,
    );
  }

  static GalleryHHInfo archivePage2HHInfo(Headers headers, dynamic data) {
    Document document = parse(data as String);

    List<Element> tds = document.querySelectorAll('table > tbody > tr > td');

    List<GalleryHHArchive> archives = tds
        .map(
          (td) => GalleryHHArchive(
            resolutionDesc: td.querySelector('p:nth-child(1)')!.text,
            resolution: RegExp(r"'(\w+)'").firstMatch(td.querySelector('p:nth-child(1) > a')?.attributes['onclick'] ?? '')?.group(1),
            size: td.querySelector('p:nth-child(3)')!.text,
            cost: td.querySelector('p:nth-child(5)')!.text,
          ),
        )
        .toList();

    return GalleryHHInfo(
      gpCount: int.tryParse(
        RegExp(r'([\d,]+) GP').firstMatch(document.querySelector('#db > p:nth-child(4)')?.text ?? '')?.group(1)?.replaceAll(',', '') ?? '',
      ),
      creditCount: int.tryParse(
        RegExp(r'([\d,]+) Credits').firstMatch(document.querySelector('#db > p:nth-child(4)')?.text ?? '')?.group(1)?.replaceAll(',', '') ?? '',
      ),
      archives: archives,
    );
  }

  static String downloadHHPage2Result(Headers headers, dynamic data) {
    Document document = parse(data as String);

    return document.querySelector('#db > p')?.text ?? '';
  }

  static List<EHRawTag> tagSuggestion2TagList(Headers headers, dynamic data, {bool checkErrors = false}) {
    final resp = (data is String ? jsonDecode(data) : data) as Map;
    if (checkErrors && resp['error'] != null) {
      throw const FormatException('Tag suggestion API error');
    }
    if (resp['tags'] is! Map) {
      return [];
    }
    Map tags = resp['tags'];
    return tags.values.map((e) => EHRawTag(namespace: e['ns'], key: e['tn'])).toList();
  }

  static String? a404Page2GalleryDeletedHint(Headers headers, dynamic data) {
    Document document = parse(data as String);

    List<Node>? nodes = document.querySelector('.d > p')?.nodes;
    if (nodes == null || nodes.isEmpty) {
      return null;
    }

    String? detailPageHint = nodes.first.text;
    if (isEmptyOrNull(detailPageHint)) {
      return null;
    }

    if (detailPageHint!.contains('This gallery has been removed')) {
      return 'invisibleHints'.tr;
    }

    Match match = RegExp(r'This gallery is unavailable due to a copyright claim by (.*).$').firstMatch(detailPageHint)!;
    String copyRighter = match.group(1)!;
    return 'copyRightHints'.tr + copyRighter;
  }

  static Map<String, String> exchangePage2Assets(Headers headers, dynamic data) {
    Document document = parse(data as String);

    String? creditDesc = document.querySelector('#buyform')?.parent?.nextElementSibling?.text;
    String? gpCreditDesc = document.querySelector('#sellform')?.parent?.nextElementSibling?.text;

    String? credit = RegExp(r'([\d,k ]+)Credits').firstMatch(creditDesc ?? '')?.group(1);
    String? gp = RegExp(r'([\d,k ]+)GP').firstMatch(gpCreditDesc ?? '')?.group(1);

    return {'credit': credit?.trim() ?? '-1', 'gp': gp?.trim() ?? '-1'};
  }

  static String? hathPage2Hath(Headers headers, dynamic data) {
    Document document = parse(data as String);

    List<Element> ps = document.querySelectorAll('.stuffbox > div > p');
    String? hath = ps.length >= 4 ? RegExp(r'You currently have ([\d,.]+) Hath').firstMatch(ps[3].text)?.group(1) : null;

    return hath?.trim();
  }

  static String githubReleasePage2LatestVersion(Headers headers, dynamic data) {
    List releases = data;
    Map latestRelease = releases[0];
    return latestRelease['tag_name'];
  }

  static String latestReleaseResponse2Tag(Headers headers, dynamic data) {
    return (headers['Location'] as List<String>).first.split('/').last;
  }

  static Gallery _parseMinimalGallery(Element tr) {
    GalleryImage? cover = _parseMinimalGalleryCover(tr);

    Gallery gallery = Gallery(
      galleryUrl: GalleryUrl.parse(tr.querySelector('.gl3m.glname > a')?.attributes['href'] ?? ''),
      title: tr.querySelector('.glink')?.text ?? '',
      category: tr.querySelector('.gl1m.glcat > div')?.text ?? '',
      cover: cover!,
      pageCount: null,
      rating: _parseGalleryRating(tr),
      hasRated: tr.querySelector('.gl4m > .ir')!.attributes['class']!.split(' ').length > 1 ? true : false,
      favoriteTagIndex: _parseMinimalGalleryFavoriteTagIndex(tr),
      favoriteTagName: tr.querySelector('.gl2m > div:nth-child(2) > [id][style]')?.attributes['title'],
      tags: LinkedHashMap<String, List<GalleryTag>>(),
      uploader: tr.querySelector('.gl5m.glhide > div > a')?.text,
      publishTime: tr.querySelector('.gl2m > div:nth-child(2)')?.text ?? '',
      isExpunged: tr.querySelector('.gl2m > div:nth-child(2) > s') != null,
    );

    return gallery;
  }

  static Gallery _parseCompactGallery(Element tr) {
    LinkedHashMap<String, List<GalleryTag>> tags = _parseCompactGalleryTags(tr);
    GalleryImage? cover = _parseCompactGalleryCover(tr);

    Gallery gallery = Gallery(
      galleryUrl: GalleryUrl.parse(tr.querySelector('.gl3c.glname > a')?.attributes['href'] ?? ''),
      title: tr.querySelector('.glink')?.text ?? '',
      category: tr.querySelector('.cn')?.text ?? '',
      cover: cover!,
      pageCount: _parseCompactGalleryPageCount(tr),
      rating: _parseGalleryRating(tr),
      hasRated: tr.querySelector('.gl2c > div:nth-child(2) > .ir')!.attributes['class']!.split(' ').length > 1 ? true : false,
      favoriteTagIndex: _parseCompactGalleryFavoriteTagIndex(tr),
      favoriteTagName: tr.querySelector('.gl2c > div:nth-child(2) > [id][style]')?.attributes['title'],
      tags: tags,
      language: tags['language']?[0].tagData.key,
      uploader: tr.querySelector('.gl4c.glhide > div > a')?.text,
      publishTime: tr.querySelector('.gl2c > div:nth-child(2) > [id]')?.text ?? '',
      isExpunged: tr.querySelector('.gl2c > div:nth-child(2) > [id] > s') != null,
    );

    return gallery;
  }

  static Gallery _parseExtendedGallery(Element tr) {
    LinkedHashMap<String, List<GalleryTag>> tags = _parseExtendedGalleryTags(tr);
    GalleryImage? cover = _parseExtendedGalleryCover(tr);

    Gallery gallery = Gallery(
      galleryUrl: GalleryUrl.parse(tr.querySelector('.gl1e > div > a')?.attributes['href'] ?? ''),
      title: tr.querySelector('.glink')?.text ?? '',
      category: tr.querySelector('.cn')?.text ?? '',
      cover: cover!,
      pageCount: _parseExtendedGalleryPageCount(tr),
      rating: _parseGalleryRating(tr),
      hasRated: tr.querySelector('.gl3e > .ir')!.attributes['class']!.split(' ').length > 1 ? true : false,
      favoriteTagIndex: _parseExtendedGalleryFavoriteTagIndex(tr),
      favoriteTagName: tr.querySelector('.gl3e > [id][style]')?.attributes['title'],
      tags: tags,
      language: tags['language']?[0].tagData.key,
      uploader: tr.querySelector('.gl3e > div > a')?.text,
      publishTime: tr.querySelector('.gl3e > div[id]')?.text ?? '',
      isExpunged: tr.querySelector('.gl3e > div[id] > s') != null,
    );

    return gallery;
  }

  static Gallery _parseThumbnailGallery(Element div) {
    GalleryImage? cover = _parseThumbnailGalleryCover(div);

    Gallery gallery = Gallery(
      galleryUrl: GalleryUrl.parse(div.querySelector('a')?.attributes['href'] ?? ''),
      title: div.querySelector('.glink')?.text ?? '',
      category: div.querySelector('.cs')?.text ?? '',
      cover: cover!,
      pageCount: _parseThumbnailGalleryPageCount(div),
      rating: _parseGalleryRating(div),
      hasRated: div.querySelector('.gl5t > div > .ir')!.attributes['class']!.split(' ').length > 1 ? true : false,
      favoriteTagIndex: _parseThumbnailGalleryFavoriteTagIndex(div),
      favoriteTagName: div.querySelector('.gl5t > div > [id][style]')?.attributes['title'],
      tags: LinkedHashMap(),
      publishTime: div.querySelector('.gl5t > div > div[id]')?.text ?? '',
      isExpunged: div.querySelector('.gl5t > div > div[id] > s') != null,
    );

    return gallery;
  }

  static LinkedHashMap<String, List<GalleryTag>> _parseExtendedGalleryTags(Element tr) {
    LinkedHashMap<String, List<GalleryTag>> tags = LinkedHashMap();
    List<Element> tagDivs = tr.querySelectorAll('.gl2e > div > a > div > div:nth-child(1) > table > tbody > tr > td > div').toList();
    for (Element tagDiv in tagDivs) {
      /// eg: language:english
      String pair = tagDiv.attributes['title'] ?? '';
      if (pair.isEmpty) {
        continue;
      }

      /// some tag doesn't has a namespace
      List<String> list = pair.split(':').toList();
      String namespace = list[0].isNotEmpty ? list[0] : 'temp';
      String key = list[1];
      TagData tagData = TagData(namespace: namespace, key: key);

      String style = tagDiv.attributes['style'] ?? '';
      String? color = RegExp(r'color:#(.*?);').firstMatch(style)?.group(1);
      String? backgroundColor = RegExp(r'background:radial-gradient\(#.*,#(.*)\)').firstMatch(style)?.group(1);

      tags.putIfAbsent(namespace, () => []).add(GalleryTag(
            tagData: tagData,
            color: color == null ? null : Color(int.parse('FF$color', radix: 16)),
            backgroundColor: backgroundColor == null ? null : Color(int.parse('FF$backgroundColor', radix: 16)),
          ));
    }
    return tags;
  }

  static LinkedHashMap<String, List<GalleryTag>> _parseCompactGalleryTags(Element tr) {
    LinkedHashMap<String, List<GalleryTag>> tags = LinkedHashMap();
    List<Element> tagDivs = tr.querySelectorAll('.gt').toList();
    for (Element tagDiv in tagDivs) {
      /// eg: language:english
      String pair = tagDiv.attributes['title'] ?? '';
      if (pair.isEmpty) {
        continue;
      }

      /// some tag doesn't has a namespace
      List<String> list = pair.split(':').toList();
      String namespace = list[0].isNotEmpty ? list[0] : 'temp';
      String key = list[1];
      TagData tagData = TagData(namespace: namespace, key: key);

      String style = tagDiv.attributes['style'] ?? '';
      String? color = RegExp(r'color:#(.*?);').firstMatch(style)?.group(1);
      String? backgroundColor = RegExp(r'background:radial-gradient\(#.*,#(.*)\)').firstMatch(style)?.group(1);

      tags.putIfAbsent(namespace, () => []).add(GalleryTag(
            tagData: tagData,
            color: color == null ? null : Color(int.parse('FF$color', radix: 16)),
            backgroundColor: backgroundColor == null ? null : Color(int.parse('FF$backgroundColor', radix: 16)),
          ));
    }
    return tags;
  }

  static GalleryImage? _parseMinimalGalleryCover(Element tr) {
    Element? img = tr.querySelector('.gl2m > .glthumb > div > img');
    if (img == null) {
      return null;
    }
    String coverUrl = img.attributes['data-src'] ?? img.attributes['src'] ?? '';

    /// eg: height:296px;width:250px
    String? style = img.attributes['style'];
    if (style == null) {
      return null;
    }
    RegExp sizeReg = RegExp(r'(\d+)');
    List<RegExpMatch> sizes = sizeReg.allMatches(style).toList();

    String? height = sizes[0].group(0);
    String? width = sizes[1].group(0);
    if (height == null || width == null) {
      return null;
    }
    return GalleryImage(
      url: coverUrl,
      height: double.parse(height),
      width: double.parse(width),
    );
  }

  static GalleryImage? _parseCompactGalleryCover(Element tr) {
    Element? img = tr.querySelector('.gl2c > .glthumb > div > img');
    if (img == null) {
      return null;
    }
    String coverUrl = img.attributes['data-src'] ?? img.attributes['src'] ?? '';

    /// eg: height:296px;width:250px
    String? style = img.attributes['style'];
    if (style == null) {
      return null;
    }
    RegExp sizeReg = RegExp(r'(\d+)');
    List<RegExpMatch> sizes = sizeReg.allMatches(style).toList();

    String? height = sizes[0].group(0);
    String? width = sizes[1].group(0);
    if (height == null || width == null) {
      return null;
    }
    return GalleryImage(
      url: coverUrl,
      height: double.parse(height),
      width: double.parse(width),
    );
  }

  static GalleryImage? _parseExtendedGalleryCover(Element tr) {
    Element? img = tr.querySelector('.gl1e > div > a > img');
    if (img == null) {
      return null;
    }
    String coverUrl = img.attributes['data-src'] ?? img.attributes['src'] ?? '';

    /// eg: height:296px;width:250px
    String? style = img.attributes['style'];
    if (style == null) {
      return null;
    }
    RegExp sizeReg = RegExp(r'(\d+)');
    List<RegExpMatch> sizes = sizeReg.allMatches(style).toList();

    String? height = sizes[0].group(0);
    String? width = sizes[1].group(0);
    if (height == null || width == null) {
      return null;
    }
    return GalleryImage(
      url: coverUrl,
      height: double.parse(height),
      width: double.parse(width),
    );
  }

  static GalleryImage? _parseThumbnailGalleryCover(Element div) {
    Element? img = div.querySelector('.gl3t > a > img');
    if (img == null) {
      return null;
    }
    String coverUrl = img.attributes['data-src'] ?? img.attributes['src'] ?? '';

    /// eg: height:296px;width:250px
    String? style = img.attributes['style'];
    if (style == null) {
      return null;
    }
    RegExp sizeReg = RegExp(r'(\d+)');
    List<RegExpMatch> sizes = sizeReg.allMatches(style).toList();

    String? height = sizes[0].group(0);
    String? width = sizes[1].group(0);
    if (height == null || width == null) {
      return null;
    }
    return GalleryImage(
      url: coverUrl,
      height: double.parse(height),
      width: double.parse(width),
    );
  }

  static int? _parseCompactGalleryPageCount(Element tr) {
    List<Element> divs = tr.querySelectorAll('.gl4c.glhide > div');

    /// favorite page
    if (divs.isEmpty) {
      return null;
    }

    /// eg: '66 pages'
    String pageCountDesc = divs[1].text;
    return int.parse(pageCountDesc.split(' ')[0]);
  }

  static int? _parseExtendedGalleryPageCount(Element tr) {
    List<Element> divs = tr.querySelectorAll('.gl3e > div');

    /// favorite page
    if (divs.isEmpty) {
      return null;
    }

    /// eg: '66 pages'
    String pageCountDesc = divs[4].text;
    return int.parse(pageCountDesc.split(' ')[0]);
  }

  static int? _parseThumbnailGalleryPageCount(Element div) {
    List<Element> divs = div.querySelectorAll('.gl5t > div:nth-child(1) > div');

    /// favorite page
    if (divs.isEmpty) {
      return null;
    }

    /// eg: '66 pages'
    String pageCountDesc = divs[1].text;
    return int.parse(pageCountDesc.split(' ')[0]);
  }

  static double _parseGalleryRating(Element tr) {
    /// eg: style="background-position:-16px -1px;opacity:1"
    String style = tr.querySelector('.ir')?.attributes['style'] ?? '';
    if (style.isEmpty) {
      return 0;
    }

    RegExp offsetsReg = RegExp(r'-*(\d+)+px');
    List<RegExpMatch> offsets = offsetsReg.allMatches(style).toList();

    /// eg: '0px'  '-16px'  '-32px'
    String? xOffset = offsets[0].group(0);

    /// eg: '-1px'  '-21px'
    String? yOffset = offsets[1].group(0);

    if (xOffset == null || yOffset == null) {
      return 0;
    }

    int xOffsetInt = int.parse(xOffset.replaceAll('px', ''));
    int yOffsetInt = int.parse(yOffset.replaceAll('px', ''));

    double initValue = 5;
    initValue -= -xOffsetInt / 16;
    initValue -= yOffsetInt == -21 ? 0.5 : 0;

    return initValue;
  }

  static int? _parseMinimalGalleryFavoriteTagIndex(Element tr) {
    String? style = tr.querySelector('.gl2m > div:nth-child(2) > [id][style]')?.attributes['style'];
    if (style == null) {
      return null;
    }
    final String color = RegExp(r'border-color:#(\w{3});').firstMatch(style)?.group(1) ?? '';
    return UIConfig.favoriteTagIndex[color]!;
  }

  static int? _parseCompactGalleryFavoriteTagIndex(Element tr) {
    String? style = tr.querySelector('.gl2c > div:nth-child(2) > [id][style]')?.attributes['style'];
    if (style == null) {
      return null;
    }
    final String color = RegExp(r'border-color:#(\w{3});').firstMatch(style)?.group(1) ?? '';
    return UIConfig.favoriteTagIndex[color]!;
  }

  static int? _parseExtendedGalleryFavoriteTagIndex(Element tr) {
    String? style = tr.querySelector('.gl3e > [id][style]')?.attributes['style'];
    if (style == null) {
      return null;
    }
    final String color = RegExp(r'border-color:#(\w{3});').firstMatch(style)?.group(1) ?? '';
    return UIConfig.favoriteTagIndex[color]!;
  }

  static int? _parseThumbnailGalleryFavoriteTagIndex(Element div) {
    String? style = div.querySelector('.gl5t > div > [id][style]')?.attributes['style'];
    if (style == null) {
      return null;
    }
    final String color = RegExp(r'border-color:#(\w{3});').firstMatch(style)?.group(1) ?? '';
    return UIConfig.favoriteTagIndex[color]!;
  }

  static int? _parseFavoriteTagIndexByOffset(Document document) {
    String? style = document.querySelector('#fav > .i')?.attributes['style'];
    if (style == null) {
      return null;
    }
    int offset = int.parse(RegExp(r'background-position:0px -(\d+)px').firstMatch(style)!.group(1)!);
    return (offset - 2) ~/ 19;
  }

  static double _parseGalleryDetailsRealRating(Document document) {
    /// eg: 'Average: 4.76' 'Not Yet Rated'
    String raw = document.querySelector('#rating_label')?.text ?? '';
    return double.parse(RegExp(r'Average: (\d+.\d+\d+)').firstMatch(raw)?.group(1) ?? '0');
  }

  static int _parseGalleryDetailsFavoriteCount(Document document) {
    String? count = document.querySelector('#favcount')?.text;
    if (count == null || count == 'Never') {
      return 0;
    } else if (count == 'Once') {
      return 1;
    } else {
      return int.parse(count.split(' ')[0]);
    }
  }

  static List<({GalleryUrl galleryUrl, String title, String updateTime})> _detailPageDocument2ChildrenGalleries(Document document) {
    List<({GalleryUrl galleryUrl, String title, String updateTime})> result = [];

    List<Node>? nodes = document.querySelector('#gnd')?.nodes;
    if (nodes?.isEmpty ?? true) {
      return result;
    }

    RegExp regExp = RegExp(r'added (\d\d\d\d-\d\d-\d\d \d\d:\d\d)');
    for (int i = 0; i < nodes!.length; i++) {
      if (nodes[i] is Element && (nodes[i] as Element).localName == 'a') {
        String href = nodes[i].attributes['href'] ?? '';
        String title = nodes[i].text ?? '';
        String updateTime = regExp.firstMatch((nodes[i + 1] as Text).data)?.group(1) ?? '';
        result.add((galleryUrl: GalleryUrl.tryParse(href)!, title: title, updateTime: updateTime));
      }
    }

    return result;
  }

  static List<GalleryComment> _parseGalleryDetailsComments(List<Element> commentElements) {
    return commentElements
        .map(
          (element) => GalleryComment(
            id: int.parse(element.querySelector('.c6')?.attributes['id']?.split('_')[1] ?? ''),
            username: element.querySelector('.c2 > .c3 > a')?.text,

            /// https://forums.e-hentai.org/index.php?showuser=7806074
            userId: int.tryParse(
                RegExp(r'showuser=(\d+)').firstMatch(element.querySelector('.c2 > .c3 > a:nth-child(3)')?.attributes['href'] ?? '')?.group(1) ?? ''),
            score: element.querySelector('.c2 > .c5.nosel > span')?.text ?? '',
            scoreDetails: element.querySelector('.c7')?.text.split(',').map((detail) => detail.trim()).toList() ?? [],
            content: element.querySelector('.c6')!,
            time: _parsePostedLocalTime(element),
            lastEditTime: _parsePostedEditedTime(element),
            fromMe: element.querySelector('.c2 > .c4.nosel > a')?.text == 'Edit',
            votedUp: element.querySelector('.c2 > .c4.nosel > a[style="color:blue"]:nth-child(1)') != null,
            votedDown: element.querySelector('.c2 > .c4.nosel > a[style="color:blue"]:nth-child(3)') != null,
          ),
        )
        .toList();
  }

  static String _parsePostedLocalTime(Element element) {
    /// eg: 'Posted on 10 March 2022, 03:49[ by: hibiki]'
    String postedTimeDesc = element.querySelector('.c2 > .c3')?.text ?? '';

    /// eg: '10 March 2022, 03:49'
    String postedTimeString = RegExp(r'Posted on (.+, .+)( by:)?').firstMatch(postedTimeDesc)?.group(1) ?? '';
    return DateFormat('yyyy-MM-dd HH:mm').format(DateFormat('dd MMMM yyyy, HH:mm', 'en_US').parse(postedTimeString));
  }

  static String? _parsePostedEditedTime(Element element) {
    /// eg: '10 March 2022, 03:49'
    String? postedTimeString = element.querySelector('.c8 > strong')?.text;
    if (postedTimeString == null) {
      return null;
    }

    return DateFormat('yyyy-MM-dd HH:mm').format(DateFormat('dd MMMM yyyy, HH:mm', 'en_US').parse(postedTimeString));
  }

  static List<GalleryThumbnail> _parseGalleryDetailsForNewThumbnails(Element thumbNailRoot) {
    List<Element> thumbNailElements = thumbNailRoot.querySelectorAll('a');

    return thumbNailElements.map((element) {
      String href = element.attributes['href'] ?? '';
      Element? div = element.querySelector('div[style]');

      String? originImageHash = div?.attributes['data-orghash'];

      /// EX small : width: 100px; height: 150px; background: url("https://zoycbewnml.hath.network/cm/t30qzjudaml2zw3khn/3101655-0.jpg") 0px 0px no-repeat transparent;
      /// EX normal: width: 200px; height: 300px; background: url("https://s.exhentai.org/t/7d/d6/7dd69bdafbbee70c842e83ba22ef13b51dd9e0b4-707631-960-1440-jpg_l.jpg") 0px 0px no-repeat transparent
      String style = div?.attributes['style'] ?? '';
      String thumbUrl = RegExp(r'url\((.+)\)').firstMatch(style)!.group(1)!;
      if (thumbUrl.startsWith('/')) {
        final page = Uri.tryParse(href);
        if (page != null && page.scheme == 'https' && (page.host == 'e-hentai.org' || page.host == 'exhentai.org')) {
          thumbUrl = page.resolve(thumbUrl).toString();
        }
      }
      double? offset = double.tryParse(RegExp(r'\) -(\d+)?px ').firstMatch(style)?.group(1) ?? '');
      return GalleryThumbnail(
        href: href,
        thumbUrl: thumbUrl,
        isLarge: offset == null,
        thumbWidth: double.parse(RegExp(r'width:(\d+)?px').firstMatch(style)?.group(1) ?? '0'),
        thumbHeight: double.parse(RegExp(r'height:(\d+)?px').firstMatch(style)?.group(1) ?? '0') - 1,
        offSet: offset,
        originImageHash: originImageHash,
      );
    }).toList();
  }

  static List<GalleryThumbnail> _parseGalleryDetailsForOldSmallThumbnails(List<Element> thumbNailElements) {
    return thumbNailElements.map((element) {
      String href = element.querySelector('div > a')?.attributes['href'] ?? '';
      String style = element.querySelector('div')?.attributes['style'] ?? '';

      return GalleryThumbnail(
        href: href,
        thumbUrl: RegExp(r'url\((.+)\)').firstMatch(style)?.group(1) ?? '',
        isLarge: false,
        thumbWidth: double.parse(RegExp(r'width:(\d+)?px').firstMatch(style)?.group(1) ?? '0'),
        thumbHeight: double.parse(RegExp(r'height:(\d+)?px').firstMatch(style)?.group(1) ?? '0') - 1,
        offSet: double.parse(RegExp(r'\) -(\d+)?px ').firstMatch(style)?.group(1) ?? '0'),
      );
    }).toList();
  }

  static List<GalleryThumbnail> _parseGalleryDetailsForOldLargeThumbnails(List<Element> thumbNailElements) {
    return thumbNailElements.map((element) {
      String thumbUrl = element.querySelector('a > img')?.attributes['src'] ?? '';
      List<String> parts = thumbUrl.split('-');
      return GalleryThumbnail(
        href: element.querySelector('a')?.attributes['href'] ?? '',
        thumbUrl: thumbUrl,
        isLarge: true,
        thumbWidth: double.parse(parts[2]),
        thumbHeight: double.parse(parts[3]),
      );
    }).toList();
  }

  static List<VisitStat> _parseStats(Element tbody) {
    List<String> periods = tbody.querySelectorAll('tr:nth-child(4) > .stdk').map((e) => e.text).toList();
    List<String> visits = tbody.querySelectorAll('tr:nth-child(6) > .stdv').map((e) => e.text).toList();
    List<String> hits = tbody.querySelectorAll('tr:nth-child(8) > .stdv').map((e) => e.text).toList();

    double _parseNumber(String s) {
      if (s.endsWith('K')) {
        return double.parse(s.substring(0, s.length - 1)) * 1000;
      }
      if (s.endsWith('M')) {
        return double.parse(s.substring(0, s.length - 1)) * 1000 * 1000;
      }
      return double.parse(s);
    }

    List<VisitStat> stats = periods
        .mapIndexed(
          (index, period) => VisitStat(
            period: period,
            visits: _parseNumber(visits[index]),
            hits: _parseNumber(hits[index]),
          ),
        )
        .toList();

    /// remove empty data
    int beginIndex = stats.indexWhere((stat) => stat.visits > 0);
    return beginIndex == -1 ? [] : stats.sublist(beginIndex);
  }
}
