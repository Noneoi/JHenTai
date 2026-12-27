import 'dart:async';
import 'dart:ui' as ui;

import 'package:blur/blur.dart';
import 'package:extended_image/extended_image.dart' show ExtendedImage, ExtendedNetworkImageProvider, ExtendedRawImage;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart' show TagData;
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/pages/base/mac_gallery_selection_picker.dart';
import 'package:jhentai/src/pages/favorite/favorite_page_logic.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_gallery_collection.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/widget/eh_tag.dart';

import 'fixtures/gallery_selection.dart';

const _frame = Key('card-frame');

Widget _page(Widget child) => MaterialApp(
      home: Scaffold(body: Align(alignment: Alignment.topLeft, child: SizedBox(width: 422, child: child))),
    );

// Populate the actual provider key before mounting. Control delivery without IO.
Completer<ImageInfo> _pending(Gallery gallery) {
  final key = ExtendedNetworkImageProvider(gallery.cover.url, cache: true);
  final load = Completer<ImageInfo>();
  imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(load.future));
  addTearDown(() => imageCache.evict(key));
  return load;
}

Future<void> _deliver(WidgetTester tester, Completer<ImageInfo> load) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawColor(Colors.indigo, BlendMode.src)
    ..drawRect(const Rect.fromLTWH(112, 0, 3, 672), Paint()..color = Colors.amber);
  final picture = recorder.endRecording();
  load.complete(ImageInfo(image: picture.toImageSync(448, 672)));
  picture.dispose();
  await tester.pump(Duration.zero); // Build the decoded image.
  await tester.pump(Duration.zero); // Start any deferred fades at the same timestamp.
}

double _opacity(WidgetTester tester, {bool includeCard = true}) {
  var alpha = 1.0;
  tester.element(find.byType(ExtendedRawImage, skipOffstage: false)).visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is Opacity) {
      alpha *= widget.opacity;
    }
    if (widget is FadeTransition) {
      alpha *= widget.opacity.value;
    }
    return widget is! EHGalleryListCard && (includeCard || widget is! EHImage);
  });
  return alpha;
}

Future<Uint8List> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late Gallery row;

  setUp(() {
    final oldStyle = styleSetting;
    final oldAdvanced = advancedSetting;
    styleSetting = StyleSetting()..actualLayout = LayoutMode.desktop;
    advancedSetting = AdvancedSetting();
    row = selectionGallery(42);
    addTearDown(() {
      styleSetting = oldStyle;
      advancedSetting = oldAdvanced;
    });
  });

  EHGalleryListCard card({bool saved = false}) => EHGalleryListCard(
        gallery: row,
        listMode: ListMode.listWithTags,
        downloaded: false,
        savedSource: saved ? const Text('Saved') : null,
        handleTapCard: (_) {},
      );

  testWidgets('a cold saved cover fades with its card and settles to the exact warm pixels', (tester) async {
    row.tags['other'] = [for (var i = 0; i < 7; i++) GalleryTag(tagData: TagData(namespace: 'other', key: 't$i'))];
    final load = _pending(row);
    Widget page() => _page(RepaintBoundary(key: _frame, child: EHGalleryListItem(card: card(saved: true))));
    await tester.pumpWidget(page());
    final slot = tester.getRect(find.byType(EHImage));
    expect(slot.size, const Size(112, 168));
    expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
    await _deliver(tester, load);
    expect(_opacity(tester), 0);
    await tester.pump(const Duration(milliseconds: 40));
    expect(_opacity(tester), inExclusiveRange(0, .9));
    await tester.pump(const Duration(milliseconds: 50));
    expect(_opacity(tester), greaterThanOrEqualTo(.9));
    await tester.pump(const Duration(milliseconds: 20));
    expect(_opacity(tester), 1);
    expect(tester.getRect(find.byType(EHImage)), slot);
    expect(find.byType(EHTag), findsNWidgets(7));
    final raw = tester.widget<ExtendedRawImage>(find.byType(ExtendedRawImage));
    expect((raw.image!.width, raw.image!.height, raw.fit), (448, 672, BoxFit.fitWidth));
    final cold = await _pixels(tester);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page());
    expect(_opacity(tester, includeCard: false), 1);
    await tester.pump(Duration.zero);
    await tester.pump(const Duration(milliseconds: 40));
    expect(_opacity(tester), inExclusiveRange(0, 1));
    await tester.pump(const Duration(milliseconds: 70));
    expect(_opacity(tester), 1);
    expect(listEquals(cold, await _pixels(tester)), isTrue);
  }, variant: mac);

  testWidgets('compact saved rows fade in without the surrounding card even in a mobile layout', (tester) async {
    styleSetting.actualLayout = LayoutMode.mobileV2;
    final load = _pending(row);
    await tester.pumpWidget(_page(Builder(
      builder: (context) => Center(child: card(saved: true).buildGalleryCardCover(context, width: 64, height: 96)),
    )));
    await _deliver(tester, load);
    expect(find.byType(Hero), findsNothing);
    expect(tester.getSize(find.byType(EHImage)), const Size(64, 96));
    await tester.pump(const Duration(milliseconds: 40));
    expect(_opacity(tester), inExclusiveRange(0, .9));
    await tester.pump(const Duration(milliseconds: 70));
    expect(_opacity(tester), 1);
  }, variant: mac);

  testWidgets('the favorite cover opens normally and a late fade leaves the selection overlay in control', (tester) async {
    final load = _pending(row);
    final logic = FavoritePageLogic()..state.galleries.add(row);
    addTearDown(logic.onClose);
    final opened = <Gallery>[];
    await tester.pumpWidget(_page(MacGallerySelectionPicker(
      logic: logic,
      results: (decorate) => Builder(
        builder: (context) => CustomScrollView(slivers: [
          EHGalleryCollection(
            context: context,
            galleries: logic.visibleGalleries,
            listMode: ListMode.listWithTags,
            loadingState: logic.state.loadingState,
            handleTapCard: opened.add,
            decorateCard: decorate,
          ),
        ]),
      ),
    )));
    await tester.pump(Duration.zero);
    await tester.pump(const Duration(milliseconds: 110));
    // FlutterSliverList omits its rows from debugVisitOnstageChildren.
    final cover = find.byType(EHImage, skipOffstage: false);
    await tester.tap(cover.hitTestable(), kind: ui.PointerDeviceKind.mouse);
    expect(opened, [row]);
    await tester.tap(find.byKey(const ValueKey('gallery-download-select')));
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump(const Duration(milliseconds: 160));
    final slot = tester.getRect(cover);
    expect(slot.size, const Size(85, 125));
    expect(tester.widget<EHImage>(cover).heroTag, same(row.cover));
    expect(find.byType(Hero, skipOffstage: false), findsNothing);
    expect(find.byKey(const ValueKey('gallery-download-row-0-42'), skipOffstage: false).hitTestable(), findsOneWidget);
    await _deliver(tester, load);
    await tester.pump(const Duration(milliseconds: 40));
    expect(_opacity(tester), closeTo(Curves.easeOut.transform(.4), .001));
    await tester.tapAt(slot.center, kind: ui.PointerDeviceKind.mouse);
    await tester.pump();
    await tester.pump(Duration.zero);
    expect(find.byIcon(Icons.check_box, skipOffstage: false), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 70));
    expect(_opacity(tester), 1);
    expect(tester.getRect(cover), slot);
    await tester.tapAt(slot.center, kind: ui.PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_box_outline_blank, skipOffstage: false), findsOneWidget);
    expect(opened, [row]);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mac);

  testWidgets('no-image mode removes the pending cover and keeps its slot when the frame arrives', (tester) async {
    final load = _pending(row);
    await tester.pumpWidget(_page(card()));
    final slot = tester.getRect(find.byType(EHImage));
    advancedSetting.inNoImageMode.value = true;
    await tester.pumpWidget(_page(card()));
    await _deliver(tester, load);
    await tester.pumpAndSettle();
    expect(find.byType(ExtendedImage), findsNothing);
    expect(find.byType(ExtendedRawImage), findsNothing);
    expect(tester.getRect(find.byType(EHImage)), slot);
  }, variant: mac);

  for (final (label, platform, layout, blocked) in [
    ('Hero', TargetPlatform.macOS, LayoutMode.mobileV2, false),
    ('filtered', TargetPlatform.macOS, LayoutMode.desktop, true),
    ('Android', TargetPlatform.android, LayoutMode.desktop, false),
  ]) {
    testWidgets('$label cards keep the normal network image transition', (tester) async {
      styleSetting.actualLayout = layout;
      row.blockedByLocalRules = blocked;
      final load = _pending(row);
      await tester.pumpWidget(_page(card()));
      await _deliver(tester, load);
      if (styleSetting.isInMobileLayout) {
        expect(tester.widget<Hero>(find.byType(Hero)).tag, same(row.cover));
      }
      if (blocked) {
        expect(find.byType(Blur), findsOneWidget);
        expect(find.byType(Hero), findsNothing);
      }
      await tester.pump(const Duration(milliseconds: 100));
      expect(_opacity(tester, includeCard: false), closeTo(Curves.easeOut.transform(.2), .001));
      await tester.pumpAndSettle();
      expect(_opacity(tester), 1);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('ordinary images and forced fades on cache hits keep their original transition', (tester) async {
    final load = _pending(row);
    await tester.pumpWidget(_page(EHImage(galleryImage: row.cover, containerWidth: 112, containerHeight: 168)));
    await _deliver(tester, load);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_opacity(tester), closeTo(Curves.easeOut.transform(.2), .001));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_page(EHImage(
      galleryImage: row.cover,
      containerWidth: 112,
      containerHeight: 168,
      forceFadeIn: true,
      asyncFadeInDuration: const Duration(milliseconds: 100),
    )));
    await tester.pump(Duration.zero);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_opacity(tester), closeTo(Curves.easeOut.transform(.2), .001));
    await tester.pumpAndSettle();
    expect(_opacity(tester), 1);
  }, variant: mac);
}
