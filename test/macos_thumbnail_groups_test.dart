import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/thumbnail_group.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/details/thumbnails/thumbnails_page.dart';
import 'package:jhentai/src/pages/details/thumbnails/thumbnails_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/eh_thumbnail.dart';

const _imageCount = 160;
const _groupCount = 5;
const _gallery = GalleryUrl(isEH: true, gid: 71, token: '0123456789');
final _mac = TargetPlatformVariant.only(TargetPlatform.macOS);

List<int> _pages(int first, int last, [Set<int> missing = const {}]) => [
      for (var i = first; i <= last; i++)
        if (!missing.contains(i)) i
    ];

final _groups = [
  _pages(1, 17),
  _pages(25, 47, {30}),
  _pages(46, 77, {50, 59}),
  _pages(90, 125),
  <int>[]
];
int _height(int page) => const [52, 107, 184, 272, 81][page % 5];
String _url(int page) => 'https://thumbnail.invalid/$page.png';
String _href(int page) => 'https://e-hentai.org/s/123456789a/71-$page';

String _html(int index) {
  final pages = _groups[index];
  return '''
    <div class="gtb"><div class="gpc">Showing ${pages.firstOrNull ?? 0} - ${pages.lastOrNull ?? 0} of $_imageCount images</div></div>
    <table class="ptt"><tr><td/><td class="ptds"><a>${index + 1}</a></td><td><a>$_groupCount</a></td><td/></tr></table>
    <div id="gdt" class="gdt">
    ${pages.map((p) => '<a href="${_href(p)}"><div style="width:100px; height:${_height(p) + 1}px; background:url(${_url(p)}) 0px 0px"></div></a>').join()}
    </div>''';
}

class _Request {
  final int index;
  final CancelToken? token;
  final result = Completer<String>();
  _Request(this.index, this.token);
  void succeed() => result.complete(_html(index));
}

class _Server extends EHRequest {
  final List<_Request> requests = [];

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    expect(galleryUrl, _gallery.url);
    final req = _Request(thumbnailsPageIndex, cancelToken);
    requests.add(req);
    // Deliver even a cancelled response to exercise the route/window check.
    return parser(Headers(), await req.result.future);
  }

  List<int> get indices => [for (final r in requests) r.index];
  _Request pending(int index) => requests.singleWhere((r) => r.index == index && !r.result.isCompleted);
}

class _DetailsLogic extends DetailsPageLogic {
  final List<int?> opened = [];
  _DetailsLogic() {
    state.galleryUrl = _gallery;
    state.apikey = 'fixture';
    state.galleryDetails = GalleryDetail(
      galleryUrl: _gallery,
      rawTitle: 'Thumbnail fixture',
      category: 'Misc',
      cover: GalleryImage(url: _url(1)),
      pageCount: _imageCount,
      rating: 0,
      realRating: 0,
      hasRated: false,
      ratingCount: 0,
      favoriteCount: 0,
      language: '',
      publishTime: '',
      isExpunged: false,
      tags: LinkedHashMap<String, List<GalleryTag>>(),
      size: '',
      torrentCount: '',
      torrentPageUrl: '',
      archivePageUrl: '',
      comments: [],
      thumbnails: [],
      thumbnailsPageCount: _groupCount,
    );
  }
  @override
  Future<void> goToReadPage([int? forceIndex, List<NumberedThumbnail>? thumbnails]) async {
    expect(thumbnails!.singleWhere((entry) => entry.imageIndex == forceIndex).thumbnail.href, _href(forceIndex! + 1));
    opened.add(forceIndex);
  }
}

// Exercise the product details overflow menu and jump dialog without loading its unrelated comments and tags.
class _DetailsEntry extends DetailsPage {
  final bool showPreview;
  _DetailsEntry(_DetailsLogic controller, {this.showPreview = false}) : super.preview() {
    logic = controller;
    state = controller.state;
  }
  @override
  Widget build(BuildContext context) => Scaffold(appBar: buildAppBar(context), body: showPreview ? CustomScrollView(slivers: [buildThumbnails()]) : null);
}

class _Log extends LogService {
  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}

class _ImageStream extends OneFrameImageStreamCompleter {
  int listeners = 0;
  _ImageStream(ui.Image image) : super(SynchronousFuture(ImageInfo(image: image)));
  @override
  void addListener(ImageStreamListener listener) {
    listeners++;
    super.addListener(listener);
  }
}

Future<Map<int, _ImageStream>> _seedImages(WidgetTester tester) async {
  final variants = <int, ui.Image>{};
  for (int page = 1; page <= 5; page++) {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(Colors.blue, ui.BlendMode.src);
    final picture = recorder.endRecording();
    final height = _height(page);
    variants[height] = (await tester.runAsync(() => picture.toImage(100, height)))!;
    picture.dispose();
  }
  final streams = <int, _ImageStream>{};
  final cache = PaintingBinding.instance.imageCache;
  for (int page = 1; page <= _imageCount; page++) {
    final stream = streams[page] = _ImageStream(variants[_height(page)]!.clone());
    cache.putIfAbsent(ExtendedNetworkImageProvider(_url(page), cache: true), () => stream);
  }
  for (final image in variants.values) {
    image.dispose();
  }
  return streams;
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> _jump(WidgetTester tester, int oneBased, {bool fromDetails = false}) async {
  if (fromDetails) {
    await tester.tap(find.byType(PopupMenuButton<int>));
    await _frames(tester);
    await tester.tap(find.text('jump'.tr));
  } else {
    await tester.tap(find.byTooltip('jumpPageTo'.tr));
  }
  await _frames(tester);
  await tester.enterText(find.byType(TextField), '$oneBased');
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await _frames(tester);
}

Future<void> _mount(WidgetTester tester, _DetailsLogic details, Size size, {bool rightPane = false, bool showPreview = false}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final route = Routes.pages.singleWhere((p) => p.name == Routes.thumbnails);
  if (rightPane) {
    styleSetting.actualLayout = LayoutMode.desktop;
  }
  await tester.pumpWidget(GetMaterialApp(
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    translations: LocaleText(),
    home: rightPane
        ? Row(children: [
            const SizedBox(width: 200),
            Expanded(
                child: Navigator(
              key: Get.nestedKey(right),
              observers: [GetObserver(null, rightRouting)],
              onGenerateInitialRoutes: (_, __) => [GetPageRoute(settings: const RouteSettings(name: Routes.details), page: () => _DetailsEntry(details))],
              onGenerateRoute: (settings) {
                Get.routing.args = settings.arguments;
                return GetPageRoute(settings: settings, page: route.page);
              },
            )),
          ])
        : _DetailsEntry(details, showPreview: showPreview),
    getPages: [route],
  ));
  await _frames(tester);
}

Future<void> _open(WidgetTester tester, _DetailsLogic details, int group, Size size, {bool rightPane = false}) async {
  await _mount(tester, details, size, rightPane: rightPane);
  await _jump(tester, group, fromDetails: true);
}

ScrollController _scroll(WidgetTester tester) => tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;

typedef _Anchor = ({int page, Offset offset, Element image});
_Anchor _firstVisibleImage(WidgetTester tester) {
  final viewport = tester.getRect(find.byType(CustomScrollView));
  final hits = <_Anchor>[];
  for (final image in find.byType(ExtendedRawImage).evaluate()) {
    final bounds = tester.getRect(find.byWidget(image.widget));
    if (!bounds.overlaps(viewport)) {
      continue;
    }
    final tile = image.findAncestorWidgetOfExactType<InkWell>()!;
    hits.add((page: (tile.key as ValueKey<int>).value + 1, offset: bounds.topLeft - viewport.topLeft, image: image));
  }
  hits.sort((a, b) => a.page.compareTo(b.page));
  return hits.first;
}

void _sameAnchor(WidgetTester tester, _Anchor before) {
  final after = _firstVisibleImage(tester);
  expect(after.page, before.page);
  expect((after.offset - before.offset).distance, lessThan(0.01));
  expect(after.image, same(before.image));
  debugPrint('thumbnail anchor page ${after.page}, y ${before.offset.dy.toStringAsFixed(2)} -> ${after.offset.dy.toStringAsFixed(2)} px');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Server server;
  late _DetailsLogic details;
  setUp(() {
    final oldRequest = ehRequest;
    final oldLog = log;
    final oldStyle = styleSetting;
    final oldDownloads = galleryDownloadService;
    final oldArchives = archiveDownloadService;
    styleSetting = StyleSetting()..actualLayout = LayoutMode.mobileV2;
    ehRequest = server = _Server();
    log = _Log();
    galleryDownloadService = Get.put(GalleryDownloadService(), permanent: true);
    archiveDownloadService = Get.put(ArchiveDownloadService(), permanent: true);
    details = _DetailsLogic();
    addTearDown(() {
      details.onDelete();
      Get.reset();
      ehRequest = oldRequest;
      log = oldLog;
      styleSetting = oldStyle;
      galleryDownloadService = oldDownloads;
      archiveDownloadService = oldArchives;
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    });
  });

  for (final waterfall in [false, true]) {
    testWidgets('${waterfall ? "waterfall" : "grid"} prepends one group and keeps the visible decoded image anchored', (tester) async {
      final streams = await _seedImages(tester);
      styleSetting.listMode.value = waterfall ? ListMode.waterfallFlowMedium : ListMode.listWithTags;
      await _open(tester, details, 3, const Size(790, 510));
      expect(server.indices, [2]);
      server.pending(2).succeed();
      await _frames(tester);
      final scroll = _scroll(tester);
      scroll.jumpTo(145.25);
      await _frames(tester);
      final prev = find.text('上一组');
      await tester.tap(prev);
      await tester.tap(prev);
      expect(server.indices, [2, 1]);
      // Resizing while the response is in flight changes columns and image heights.
      tester.view.physicalSize = const Size(410, 510);
      styleSetting.crossAxisCountInDetailPage.value = 3;
      await _frames(tester);
      final before = _firstVisibleImage(tester);
      final firstTile = tester.getSize(find.byKey(const ValueKey(45)));
      final secondTile = tester.getSize(find.byKey(const ValueKey(46)));
      expect(firstTile.height == secondTile.height, !waterfall);
      final oldListeners = {for (final p in _groups[2]) p: streams[p]!.listeners};
      server.pending(1).succeed();
      await _frames(tester);
      _sameAnchor(tester, before);
      expect({for (final p in _groups[2]) p: streams[p]!.listeners}, oldListeners);
      expect(server.indices, [2, 1]);

      // A real mouse-wheel event must be able to cross the initially selected group's zero offset.
      await tester.sendEventToBinding(PointerScrollEvent(position: tester.getCenter(find.byType(CustomScrollView)), scrollDelta: const Offset(0, -500)));
      await _frames(tester);
      expect(scroll.offset, lessThan(0));
      scroll.jumpTo(scroll.position.minScrollExtent + 114.5);
      await _frames(tester);
      final earlier = _firstVisibleImage(tester);
      expect(earlier.page, lessThan(before.page));
      Focus.of(tester.element(prev)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(server.indices, [2, 1, 0]);
      server.pending(0).succeed();
      await _frames(tester);
      _sameAnchor(tester, earlier);
      expect(prev, findsNothing);
      expect(server.indices, [2, 1, 0]);
      final tile = find.byKey(ValueKey(earlier.page - 1));
      final visible = tester.getRect(tile).intersect(tester.getRect(find.byType(CustomScrollView)));
      await tester.tapAt(visible.center, kind: PointerDeviceKind.mouse);
      expect(details.opened, [earlier.page - 1]);
      final groups = tester.widget<GetBuilder<ThumbnailsPageLogic>>(find.byType(GetBuilder<ThumbnailsPageLogic>)).init!.state.groups;
      final numbers = [
        for (final group in groups)
          for (final i in group.images) i.imageIndex + 1
      ];
      expect(numbers, orderedEquals({..._groups[0], ..._groups[1], ..._groups[2]}));
      expect(tester.takeException(), isNull);
    }, variant: _mac);
  }

  testWidgets('forward and previous requests are independent, retryable and scoped to a jump or route', (tester) async {
    await _seedImages(tester);
    await _open(tester, details, 3, const Size(700, 480));
    server.pending(2).succeed();
    await _frames(tester);
    final ctrl = _scroll(tester);
    ctrl.jumpTo(ctrl.position.maxScrollExtent);
    await _frames(tester);
    expect(server.indices, [2, 3]);
    final prev = find.text('上一组');
    await tester.tap(prev);
    expect(server.indices, [2, 3, 1]);
    server.pending(3).succeed();
    server.pending(1).result.completeError(StateError('offline'));
    await _frames(tester);
    expect(prev, findsOneWidget);
    await tester.tap(prev);
    expect(server.indices, [2, 3, 1, 1]);
    server.pending(1).succeed();
    await _frames(tester);

    await tester.tap(prev); // stale group zero
    final old = server.pending(0);
    await _jump(tester, 4); // Already loaded, replace the window without a second fetch.
    final page = tester.widget<GetBuilder<ThumbnailsPageLogic>>(find.byType(GetBuilder<ThumbnailsPageLogic>)).init!;
    expect(page.state.groups.map((g) => g.index), [3]);
    expect(ctrl.offset, 0);
    expect(old.token!.isCancelled, isTrue);
    old.succeed();
    await _frames(tester);
    expect(page.state.groups.map((g) => g.index), [3]);
    expect(server.indices, [2, 3, 1, 1, 0]);
    await _jump(tester, 0);
    await _jump(tester, _groupCount + 1);
    expect(server.indices, [2, 3, 1, 1, 0]);

    // Two fast activations after a jump reveal only the preceding group, even on a synchronous cache hit.
    await tester.tap(prev);
    await tester.tap(prev);
    await _frames(tester);
    expect(page.state.groups.map((g) => g.index), [2, 3]);
    expect(server.indices, [2, 3, 1, 1, 0]);
    await tester.tap(prev);
    await _frames(tester);
    expect(page.state.groups.map((g) => g.index), [1, 2, 3]);
    expect(server.indices, [2, 3, 1, 1, 0]);

    ctrl.jumpTo(ctrl.position.maxScrollExtent);
    await _frames(tester);
    server.pending(4).succeed();
    await _frames(tester);
    expect(find.text('noMoreData'.tr), findsOneWidget);
    await _jump(tester, 5);
    expect(find.text('noData'.tr), findsOneWidget);
    expect(find.text('上一组'), findsNothing);
    expect(server.indices, [2, 3, 1, 1, 0, 4]);

    await _jump(tester, 1);
    final afterPop = server.pending(0);
    Get.back<void>();
    await _frames(tester);
    expect(afterPop.token!.isCancelled, isTrue);
    afterPop.result.completeError(StateError('late offline'));
    await _frames(tester);
    expect(find.byType(ThumbnailsPage), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: _mac);

  testWidgets('a previous response can arrive before an append, and a closed route cannot seed its cache', (tester) async {
    await _seedImages(tester);
    await _open(tester, details, 3, const Size(700, 480));
    server.pending(2).succeed();
    await _frames(tester);
    final scroll = _scroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await _frames(tester);
    final previous = find.text('上一组');
    await tester.tap(previous);
    expect(server.indices, [2, 3, 1]);
    final original = tester.widget<GetBuilder<ThumbnailsPageLogic>>(find.byType(GetBuilder<ThumbnailsPageLogic>)).init!;
    server.pending(1).succeed();
    await _frames(tester);
    expect(original.state.groups.map((group) => group.index), [1, 2]);
    server.pending(3).succeed();
    await _frames(tester);
    expect(original.state.groups.map((group) => group.index), [1, 2, 3]);

    await tester.tap(previous);
    final stale = server.pending(0);
    Get.back<void>();
    expect(stale.token!.isCancelled, isTrue);
    stale.succeed();
    await _frames(tester);
    await _jump(tester, 3, fromDetails: true);
    await tester.tap(previous);
    await _frames(tester);
    expect(server.indices, [2, 3, 1, 0]);
    await tester.tap(previous);
    expect(server.indices, [2, 3, 1, 0, 0]);
    server.pending(0).succeed();
    await _frames(tester);
    expect(previous, findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: _mac);

  testWidgets('a mismatched group and a failed append can each retry the same group', (tester) async {
    await _seedImages(tester);
    await _open(tester, details, 3, const Size(410, 510));
    server.pending(2).result.complete(_html(0).replaceFirst('<a>$_groupCount</a>', '<a>3</a>'));
    await _frames(tester);
    final retry = find.text("${'failToGetThumbnails'.tr} · ${'reload'.tr}");
    await tester.tap(retry);
    expect(server.indices, [2, 2]);
    server.pending(2).succeed();
    await _frames(tester);
    final ctrl = _scroll(tester);
    ctrl.jumpTo(ctrl.position.maxScrollExtent);
    await _frames(tester);
    expect(server.indices, [2, 2, 3]);
    server.pending(3).result.completeError(StateError('offline'));
    await _frames(tester);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    expect(server.indices, [2, 2, 3, 3]);
    server.pending(3).succeed();
    await _frames(tester);
    final page = tester.widget<GetBuilder<ThumbnailsPageLogic>>(find.byType(GetBuilder<ThumbnailsPageLogic>)).init!;
    expect(page.state.groups.map((group) => group.index), [2, 3]);
    expect(tester.takeException(), isNull);
  }, variant: _mac);

  testWidgets('group zero reuses the detail preview and a single group stays within its bounds', (tester) async {
    await _seedImages(tester);
    details.state.galleryDetails!
      ..thumbnailsPageCount = 1
      ..thumbnails = [
        for (final n in _groups.first) GalleryThumbnail(href: _href(n), isLarge: true, thumbUrl: _url(n), thumbWidth: 100, thumbHeight: _height(n).toDouble())
      ];
    await _open(tester, details, 1, const Size(360, 480));
    expect(server.indices, isEmpty);
    expect(find.text('上一组'), findsNothing);
    final scroll = _scroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await _frames(tester);
    expect(find.text('noMoreData'.tr), findsOneWidget);
    expect(server.indices, isEmpty);
    await _jump(tester, 2);
    expect(server.indices, isEmpty);
  }, variant: _mac);

  testWidgets('the desktop right pane reuses every group already fetched by the detail preview', (tester) async {
    await _seedImages(tester);
    details.state.galleryDetails!
      ..thumbnailsPageCount = 3
      ..thumbnails = EHSpiderParser.detailPage2Thumbnails(Headers(), _html(0));
    final appendPreview = details.loadMoreThumbnails();
    server.pending(1).succeed();
    await appendPreview;
    await _open(tester, details, 3, const Size(900, 480), rightPane: true);
    expect(server.indices, [1, 2]);
    server.pending(2).succeed();
    await _frames(tester);
    final previous = find.text('上一组');
    await tester.tap(previous);
    await tester.tap(previous); // Both activations belong to the same cached target.
    await _frames(tester);
    expect(previous, findsOneWidget);
    expect(server.indices, [1, 2]);
    await tester.tap(previous);
    await _frames(tester);
    expect(previous, findsNothing);
    final scroll = _scroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await _frames(tester);
    expect(find.text('noMoreData'.tr), findsOneWidget);
    expect(server.indices, [1, 2]);
  }, variant: _mac);

  testWidgets('inline and grouped previews open the original page beyond a shorter local copy', (tester) async {
    await _seedImages(tester);
    galleryDownloadService.galleryDownloadInfos[_gallery.gid] = GalleryDownloadInfo(
      gid: _gallery.gid,
      token: _gallery.token,
      galleryUrl: _gallery.url,
      title: 'Local copy',
      category: 'Misc',
      pageCount: 3,
      thumbnailsCountPerPage: 20,
      tasks: [],
      cancelToken: CancelToken(),
      downloadProgress: GalleryDownloadProgress(curCount: 0, totalCount: 3, downloadStatus: DownloadStatus.paused),
      imageHrefs: [],
      images: [null, null, null],
      priority: 4,
      sortOrder: 1,
      group: 'Fixture',
      downloadOriginalImage: false,
      tags: '',
      tagRefreshTime: null,
      publishTime: '',
      insertTime: '',
      onSpeedUpdate: () {},
    );
    details.state.galleryDetails!
      ..thumbnailsPageCount = 1
      ..thumbnails = [
        for (final n in [1, 2, 9, 12]) GalleryThumbnail(href: _href(n), isLarge: true, thumbUrl: _url(n))
      ];
    await _mount(tester, details, const Size(790, 510), showPreview: true);
    await tester.tap(find.byWidgetPredicate((widget) => widget is EHThumbnail && widget.thumbnail.href == _href(9)));
    expect(details.opened, [8]);
    await _jump(tester, 1, fromDetails: true);
    await tester.tap(find.byKey(const ValueKey(8)));
    expect(details.opened, [8, 8]);
    expect(server.indices, isEmpty);
  }, variant: _mac);

  testWidgets('selecting an image cancels a pending group without changing the window on return', (tester) async {
    await _seedImages(tester);
    await _open(tester, details, 3, const Size(790, 510));
    await _jump(tester, 3);
    expect(server.indices, [2]);
    server.pending(2).succeed();
    await _frames(tester);
    await tester.tap(find.text('上一组'));
    final previous = server.pending(1);
    await tester.tap(find.byKey(const ValueKey(45)));
    expect(details.opened, [45]);
    expect(previous.token!.isCancelled, isTrue);
    previous.succeed();
    await _frames(tester);
    final page = tester.widget<GetBuilder<ThumbnailsPageLogic>>(find.byType(GetBuilder<ThumbnailsPageLogic>)).init!;
    expect(page.state.groups.map((g) => g.index), [2]);
    await tester.tap(find.text('上一组'));
    expect(server.indices, [2, 1, 1]);
    server.pending(1).succeed();
    await _frames(tester);
    expect(page.state.groups.map((g) => g.index), [1, 2]);
  }, variant: _mac);
}
