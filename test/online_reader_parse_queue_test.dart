import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:jhentai/src/enum/loading_state.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/online_reader_limits.dart';
import 'package:jhentai/src/pages/read/layout/base/online_reader_body.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart' show HtmlParser;
import 'package:jhentai/src/widget/loading_state_indicator.dart' show LoadingStateIndicator;
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'fixtures/gallery_selection.dart' show GallerySelectionFixture;
import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

const _count = 20;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _Site site;

  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final previousSite = ehRequest;
    final previousLog = log;
    ehRequest = site = _Site();
    log = _Log();
    addTearDown(() {
      ehRequest = previousSite;
      log = previousLog;
    });
  });

  _UnitReader open({String host = 'one.invalid', String token = '0123456789', bool serial = true}) {
    final reader = _UnitReader(_info(host: host, token: token));
    _seed(reader, serial: serial);
    reader.onInit();
    addTearDown(() async {
      reader.closeOnlineReader();
      site.release();
      await reader.closeExecutor();
      reader.state.dispose();
    });
    return reader;
  }

  group('online lookup ownership across page turns', () {
    setUp(() {
      final previousUser = userSetting;
      final previousSettings = ehSetting;
      userSetting = UserSetting()..ipbMemberId.value = 42;
      ehSetting = EHSetting();
      addTearDown(() {
        userSetting = previousUser;
        ehSetting = previousSettings;
      });
    });

    // Mirror the original's idle-only build, including overlapping list copies.
    void mount(ReadPageLogic reader) {
      final state = reader.state;
      void build() {
        if (state.images[6] == null && state.parseImageUrlStates[6] == LoadingState.idle) {
          reader.beginToParseImageUrl(6, false);
        }
      }

      addTearDown(reader.addListenerId('${reader.onlineImageId}::6', build));
      addTearDown(reader.addListenerId('${reader.parseImageUrlStateId}::6', () {}));
      build();
    }

    for (final change in ['cookie revision', 'same member login', 'site round trip', 'request replacement', 'gallery source', 'image href', 'origin hash']) {
      for (final completed in [false, true]) {
        test('$change invalidates an offscreen URL ${completed ? 'after success' : 'before completion'}', () async {
          final reader = open();
          final state = reader.state;
          // Only the gallery address names a site. All image hrefs are .invalid.
          state.readPageInfo.galleryUrl = 'https://exhentai.org/g/42/0123456789/';
          state.updateVisibleImageIndices([6]);
          mount(reader);
          await site.started.future;
          state.updateVisibleImageIndices([7]);
          if (completed) {
            site.release();
            await reader.executor.join(withWaiting: true);
            expect(state.images[6], isNotNull);
          }

          switch (change) {
            case 'cookie revision':
              site.ranklistAccountRevision.value++;
            case 'same member login':
              userSetting.ipbMemberId.value = null;
              site.favoriteSessionRevision.value++;
              userSetting.ipbMemberId.value = 42;
              site.favoriteSessionRevision.value++;
            case 'site round trip':
              ehSetting.site.value = 'EX';
              ehSetting.site.value = 'EH';
            case 'request replacement':
              ehRequest = _Site()..release();
            case 'gallery source':
              state.readPageInfo.galleryUrl = 'https://e-hentai.org/g/42/0123456789/';
            case 'image href':
              state.thumbnails[6]!.href = 'https://one.invalid/new/6';
            case 'origin hash':
              state.thumbnails[6]!.originImageHash = '0123456789abcdef0123456789abcdef01234567';
          }
          if (!completed) {
            site.release();
            await reader.executor.join(withWaiting: true);
            expect(state.images[6], isNull);
            expect(state.parseImageUrlStates[6], LoadingState.idle);
          }
          final current = ehRequest as _Site;
          current.cached = List.generate(_count, (i) => GalleryImage(url: 'https://new.invalid/$i'));
          state.updateVisibleImageIndices([6]);
          expect(state.images[6], isNull);
          await reader.executor.join(withWaiting: true);
          expect(current.indices, identical(site, current) ? [6, 6] : [6]);
          expect(current.calls.last.cache, isFalse);
          expect(current.calls.last.reload, isNull);
          expect(state.images[6]?.url, 'https://new.invalid/6');
          expect(state.parseImageUrlStates[6], LoadingState.success);
        });
      }
    }

    test('a replacement can complete before the old reply under the production queue limits', () async {
      final reader = open(serial: false);
      final state = reader.state;
      state.updateVisibleImageIndices([6]);
      mount(reader);
      mount(reader);
      await site.started.future;
      state.updateVisibleImageIndices([7]);
      final current = _Site()..cached = List.generate(_count, (i) => GalleryImage(url: 'https://replacement.invalid/$i'));
      ehRequest = current;
      current.release();
      final ready = Completer<void>();
      addTearDown(reader.addListenerId('${reader.onlineImageId}::6', () {
        if (state.images[6] != null && !ready.isCompleted) {
          ready.complete();
        }
      }));
      state.updateVisibleImageIndices([6]);
      expect(site.calls.single.token.isCancelled, isTrue);
      await ready.future.timeout(const Duration(seconds: 3));
      final published = state.images[6];
      expect(published?.url, 'https://replacement.invalid/6');
      site.release();
      await reader.executor.join(withWaiting: true);
      expect(current.indices, [6]);
      expect(state.images[6], same(published));
      expect(reader.executor.scheduledCount, 0);
    });

    Future<void> checkCookieChange({required bool changePassword}) async {
      // The fixture seeds a private cookie jar and disables system proxies.
      // Only the cookie callback is real. The image reply is a local future.
      final fixture = await GallerySelectionFixture.create();
      addTearDown(fixture.close);
      userSetting.ipbMemberId.value = 1234;
      userSetting.ipbPassHash.value = 'synthetic-test-hash';
      await fixture.withLoopback((_, __) async => fail('Unexpected HTTP request'), () async {
        expect(ehSetting.site.value, 'EH');
        expect(ehRequest.matchesCurrentAccount, isTrue);
        final revisions = (ehRequest.ranklistAccountRevision.value, ehRequest.favoriteSessionRevision.value);
        final reader = _HeldImageReader()..onInit();
        reader.state.thumbnails[6] = GalleryThumbnail(href: 'https://one.invalid/6', thumbUrl: '', isLarge: true);
        addTearDown(() async {
          reader.closeOnlineReader();
          reader.release();
          await reader.closeExecutor();
          reader.state.dispose();
        });
        reader.state.updateVisibleImageIndices([6]);
        mount(reader);
        await reader.started.future;
        reader.state.updateVisibleImageIndices([7]);
        if (changePassword) {
          await ehRequest.storeEHCookies([Cookie('ipb_pass_hash', 'synthetic-replacement')]);
          expect(ehRequest.matchesCurrentAccount, isFalse);
          await ehRequest.storeEHCookies([Cookie('ipb_pass_hash', 'synthetic-test-hash')]);
          expect(ehRequest.ranklistAccountRevision.value, greaterThan(revisions.$1));
          expect(ehRequest.favoriteSessionRevision.value, greaterThan(revisions.$2));
        } else {
          await ehRequest.storeEHCookies([Cookie('igneous', 'synthetic-replacement')]);
          expect((ehRequest.ranklistAccountRevision.value, ehRequest.favoriteSessionRevision.value), revisions);
        }
        expect(ehRequest.matchesCurrentAccount, isTrue);
        reader.release();
        await reader.executor.join(withWaiting: true);
        expect(reader.state.images[6], isNull);
        expect(reader.state.parseImageUrlStates[6], LoadingState.idle);
      });
    }

    test('an EX access change invalidates a held EX lookup even with EH selected', () => checkCookieChange(changePassword: false), skip: !Platform.isMacOS);
    test('changing and restoring the same member credential invalidates a held lookup', () => checkCookieChange(changePassword: true), skip: !Platform.isMacOS);

    testWidgets('a stale owner cannot start a body between return and widget attachment', (tester) async {
      final reader = open();
      reader.state.updateVisibleImageIndices([6]);
      mount(reader);
      await tester.pump();
      reader.state.updateVisibleImageIndices([7]);
      site.release();
      await tester.pump();
      final image = reader.state.images[6]!;
      reader.state.updateVisibleImageIndices([6]);
      site.favoriteSessionRevision.value++;
      // Attach during build, so the reader's post-frame refresh can run.
      await tester.pumpWidget(OnlineReaderBody(
        reader: reader,
        index: 6,
        image: image,
        builder: (load) {
          expect(load.isCancelled, isTrue);
          expect(reader.state.images[6], isNull);
          return const SizedBox.shrink();
        },
      ));
      expect(tester.takeException(), isNull);
      await tester.pump();
      expect(site.indices, [6, 6]);
      expect(site.calls.last.cache, isFalse);
      expect(reader.state.images[6], isNotNull);
      expect(reader.state.images[6], isNot(same(image)));
    });

    test('a change while queued prevents obsolete prefetch from using a replacement client', () async {
      final reader = open();
      reader.state.updateVisibleImageIndices([6]);
      reader.beginToParseImageUrl(6, false);
      await site.started.future;
      reader.beginToParseImageUrl(7, false);
      final replacement = _Site()..release();
      ehRequest = replacement;
      site.release();
      await reader.executor.join(withWaiting: true);
      expect(site.indices, [6]);
      expect(replacement.calls, isEmpty);
      expect(reader.state.parseImageUrlStates[7], LoadingState.idle);
      reader.state.updateVisibleImageIndices([7]);
      reader.beginToParseImageUrl(7, false);
      await reader.executor.join(withWaiting: true);
      expect(replacement.indices, [7]);
      expect(replacement.calls.single.cache, isFalse);
    });

    test('returning after a covered route cannot reuse the previous member key', () async {
      final reader = open();
      final state = reader.state;
      state.updateVisibleImageIndices([6]);
      mount(reader);
      await site.started.future;
      state.updateVisibleImageIndices([7]);
      site.release();
      await reader.executor.join(withWaiting: true);
      state.images[6]!.reloadKey = 'previous';
      reader.setOnlineRouteCurrent(false);
      userSetting.ipbMemberId.value = 43;
      state.updateVisibleImageIndices([6]);
      expect(site.indices, [6]);
      reader.setOnlineRouteCurrent(true);
      await reader.executor.join(withWaiting: true);
      expect(site.indices, [6, 6]);
      expect(site.calls.last.cache, isFalse);
      expect(site.calls.last.reload, isNull);
      expect(state.images[6]?.reloadKey, isNull);
    });

    test('closing with two retained originals rejects a late response and drains the queue', () async {
      final reader = open();
      reader.state.updateVisibleImageIndices([6]);
      mount(reader);
      mount(reader);
      await site.started.future;
      reader.state.updateVisibleImageIndices([7]);
      expect(site.calls.single.token.isCancelled, isFalse);
      reader.closeOnlineReader();
      expect(site.calls.single.token.isCancelled, isTrue);
      site.release();
      await reader.executor.join(withWaiting: true);
      reader.state.updateVisibleImageIndices([6]);
      reader.reloadImage(6);
      expect(reader.state.images[6], isNull);
      expect(reader.state.parseImageUrlStates[6], LoadingState.idle);
      expect(site.indices, [6]);
      expect(reader.executor.scheduledCount, 0);
    });

    test('a manual refresh after a session change cannot send the old reload key', () async {
      final reader = open();
      reader.state.updateVisibleImageIndices([6]);
      mount(reader);
      await site.started.future;
      site.release();
      await reader.executor.join(withWaiting: true);
      reader.state.images[6]!.reloadKey = 'previous';
      site.favoriteSessionRevision.value++;
      reader.reloadCurrentOnlinePage();
      reader.reloadCurrentOnlinePage();
      await reader.executor.join(withWaiting: true);
      expect(site.indices, [6, 6]);
      expect(site.calls.last.reload, isNull);
      expect(site.calls.last.cache, isFalse);
      expect(reader.state.parseImageUrlStates[6], LoadingState.success);
    });

    testWidgets('a visible transport error still gets three attempts and an explicit retry', (tester) async {
      final reader = open();
      reader.state.updateVisibleImageIndices([6]);
      final replies = List.generate(3, (_) => Completer<void>());
      site.replies = replies;
      site.release();
      mount(reader);
      for (var attempt = 1; attempt <= 3; attempt++) {
        // The next response stays gated even if a pump spans several retries.
        await tester.pump(const Duration(seconds: 2));
        expect(site.calls, hasLength(attempt));
        replies[attempt - 1].completeError(DioException(requestOptions: RequestOptions(path: 'https://one.invalid/6')));
      }
      await tester.pump();
      expect(reader.state.parseImageUrlStates[6], LoadingState.error);
      expect(reader.state.parseImageUrlErrorMsg[6], isNotEmpty);
      reader.beginToParseImageUrl(6, true);
      await tester.pump();
      expect(site.indices, [6, 6, 6, 6]);
      expect(site.calls.last.cache, isFalse);
      expect(reader.state.parseImageUrlStates[6], LoadingState.success);
      expect(reader.state.parseImageUrlErrorMsg[6], isNull);
    });

    for (final failure in ['parse', 'transport', 'unexpected']) {
      test('a suspended $failure failure waits for one visible lookup across two mounts', () async {
        final reader = open();
        final state = reader.state;
        state.updateVisibleImageIndices([6]);
        mount(reader);
        mount(reader);
        await site.started.future;
        state.updateVisibleImageIndices([7]);
        if (failure == 'parse') {
          site.failPage = 6;
        } else if (failure == 'transport') {
          site.unexpected = DioException(requestOptions: RequestOptions(path: 'https://one.invalid/6'));
        } else {
          site.unexpected = StateError('fixture');
        }
        site.release();
        await reader.executor.join(withWaiting: true);
        expect(site.indices, [6]);
        expect(state.parseImageUrlStates[6], LoadingState.idle);
        expect(state.parseImageUrlErrorMsg[6], isNull);
        reader.update(['${reader.onlineImageId}::6']);
        expect(reader.executor.scheduledCount, 0);
        state.updateVisibleImageIndices([6]);
        await reader.executor.join(withWaiting: true);
        expect(site.indices, [6, 6]);
        expect(site.calls.last.cache, failure != 'parse');
        expect(state.parseImageUrlStates[6], LoadingState.success);
        expect(state.images[6], isNotNull);
      });
    }

    testWidgets('a change during retry backoff cannot replay the old request with a new identity', (tester) async {
      final reader = open();
      reader.state.updateVisibleImageIndices([6]);
      site.unexpected = DioException(requestOptions: RequestOptions(path: 'https://one.invalid/6'));
      site.release();
      mount(reader);
      await tester.pump();
      expect(site.indices, [6]);
      expect(reader.executor.runningCount, 1);
      reader.state.updateVisibleImageIndices([7]);
      site.favoriteSessionRevision.value++;
      await tester.pump(const Duration(seconds: 2));
      expect(site.indices, [6]);
      expect(reader.executor.scheduledCount, 0);
      reader.state.updateVisibleImageIndices([6]);
      await tester.pump();
      expect(site.indices, [6, 6]);
      expect(site.calls.last.cache, isFalse);
      expect(reader.state.parseImageUrlStates[6], LoadingState.success);
    });

    test('a missing href shared with an open strip retries fresh only when the original returns', () async {
      final reader = open();
      final state = reader.state;
      state.thumbnails[0] = null;
      state.isMenuOpen = true;
      state.updateVisibleImageIndices([0]);
      final id = '${reader.onlineImageId}::0';
      void build() {
        if (state.thumbnails[0] == null && state.parseImageHrefsStates[0] == LoadingState.idle) {
          reader.beginToParseImageHref(0);
        }
      }
      addTearDown(reader.addListenerId(id, build));
      addTearDown(reader.addListenerId(id, build));
      addTearDown(reader.addListenerId('${reader.parseImageHrefsStateId}::0', () {}));
      build();
      await site.started.future;
      state.updateVisibleImageIndices([1]);
      state.parseImageHrefErrorMsg = 'Another visible page';
      site.release();
      await reader.executor.join(withWaiting: true);
      expect(state.thumbnails[0], isNull);
      expect(state.parseImageHrefsStates[0], LoadingState.idle);
      expect(state.parseImageHrefErrorMsg, 'Another visible page');
      reader.update([id]);
      expect(reader.executor.scheduledCount, 0);
      site.includeFirst = true;
      state.updateVisibleImageIndices([0]);
      await reader.executor.join(withWaiting: true);
      expect(site.groupCacheReads, [true, false]);
      expect(state.thumbnails[0]?.href, '/s/0123456789/42-1');
    });
  });

  test('the first slot follows saved progress and a waiting neighbor can take priority without a new request', () async {
    final reader = open();
    for (final page in [3, 4, 5, 6, 7, 8, 9]) {
      reader.beginToParseImageUrl(page, false);
    }
    await site.started.future;
    expect(site.indices, [6]);
    reader.state.updateVisibleImageIndices([6]);
    reader.state.updateVisibleImageIndices([8, 9]);
    reader.beginToParseImageUrl(8, false);
    expect(site.calls.first.token.isCancelled, isFalse);
    expect(reader.executor.waitingCount, 6);

    site.release();
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6, 8, 9, 7, 5, 4, 3]);
    expect(reader.state.images[6], isNotNull);
    expect(reader.state.images[8], isNotNull);
    expect(reader.executor.scheduledCount, 0);
  });

  test('a rapid reversal rejoins the sent lookup without reserving another slot', () async {
    final reader = open();
    reader.state.updateVisibleImageIndices([6]);
    for (final page in [6, 7, 8, 9]) {
      reader.beginToParseImageUrl(page, false);
    }
    await site.started.future;
    for (final page in [7, 8, 9, 8, 7, 6]) {
      reader.state.updateVisibleImageIndices([page]);
      reader.beginToParseImageUrl(page, false);
    }
    expect(site.calls.single.token.isCancelled, isFalse);
    expect(reader.executor.waitingCount, 0);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6]);
    expect(site.calls.last.token.isCancelled, isFalse);
    expect(reader.state.parseImageUrlStates[6], LoadingState.success);
    expect(reader.state.parseImageUrlStates.skip(7), everyElement(LoadingState.idle));
  });

  test('a mounted original can finish its in-flight lookup on a quick turn without starting a suspended body', () async {
    final reader = open();
    reader.state.updateVisibleImageIndices([6]);
    var refreshes = 0;
    final original = reader.addListenerId('${reader.onlineImageId}::6', () => refreshes++);
    final indicator = reader.addListenerId('${reader.parseImageUrlStateId}::6', () {});
    reader.beginToParseImageUrl(6, false);
    await site.started.future;
    reader.state.updateVisibleImageIndices([7]);
    expect(site.calls.single.token.isCancelled, isFalse);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(reader.state.images[6], isNotNull);
    expect(refreshes, 0);
    reader.state.updateVisibleImageIndices([6]);
    expect(refreshes, 1);
    expect(site.indices, [6]);
    indicator();
    original();
  });

  for (final completed in [false, true]) {
    test('unmount and return reuse a ${completed ? 'completed' : 'pending'} page without fetching its suspended body', () async {
      final reader = open();
      reader.state.updateVisibleImageIndices([6]);
      final remove = reader.addListenerId('${reader.parseImageUrlStateId}::6', () {});
      reader.beginToParseImageUrl(6, false);
      await site.started.future;
      reader.state.updateVisibleImageIndices([]);
      remove();
      reader.state.updateVisibleImageIndices([12]);
      if (completed) {
        site.release();
        await reader.executor.join(withWaiting: true);
        expect(reader.state.parseImageUrlStates[6], LoadingState.success);
        expect(reader.attachOnlineBody(6, reader.state.images[6]!).isCancelled, isTrue);
      }
      reader.state.updateVisibleImageIndices([6]);
      reader.beginToParseImageUrl(6, false);
      reader.beginToParseImageUrl(6, false);
      expect(reader.executor.waitingCount, 0);
      site.release();
      await reader.executor.join(withWaiting: true);
      expect(site.indices, [6]);
      expect(site.calls.single.token.isCancelled, isFalse);
      expect(reader.attachOnlineBody(6, reader.state.images[6]!).isCancelled, isFalse);
    });
  }

  for (final exit in ['hide', 'reload']) {
    test('a late URL cannot publish after $exit while turning away from a mounted page', () async {
      final reader = open();
      reader.state.updateVisibleImageIndices([6]);
      final preview = reader.addListenerId('${reader.onlineImageId}::6', () {});
      final indicator = reader.addListenerId('${reader.parseImageUrlStateId}::6', () {});
      if (exit == 'reload') {
        reader.reloadCurrentOnlinePage();
      } else {
        reader.beginToParseImageUrl(6, false);
      }
      await site.started.future;
      reader.state.updateVisibleImageIndices([7]);
      if (exit == 'hide') {
        reader.setOnlineRouteCurrent(false);
      }
      expect(site.calls.single.token.isCancelled, isTrue);
      site.release();
      await reader.executor.join(withWaiting: true);
      expect(reader.state.images[6], isNull);
      expect(reader.state.parseImageUrlStates[6], LoadingState.idle);
      indicator();
      preview();
    });
  }

  test('a sent prefetch can finish for the reader after its last original leaves the preload window', () async {
    final reader = open();
    reader.state.updateVisibleImageIndices([6]);
    final id = '${reader.parseImageUrlStateId}::7';
    final first = reader.addListenerId(id, () {});
    final second = reader.addListenerId(id, () {});
    final preview = reader.addListenerId('${reader.onlineImageId}::7', () {});
    reader.beginToParseImageUrl(7, false);
    await site.started.future;
    first();
    expect(site.calls.single.token.isCancelled, isFalse);
    second();
    expect(site.calls.single.token.isCancelled, isFalse);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(reader.state.images[7], isNotNull);
    expect(reader.state.parseImageUrlStates[7], LoadingState.success);
    expect(reader.attachOnlineBody(7, reader.state.images[7]!).isCancelled, isTrue);
    preview();
  });

  test('only the last URL placeholder withdraws prefetch, including between admission and execution', () async {
    final reader = open();
    reader.state.updateVisibleImageIndices([6]);
    final id = '${reader.parseImageUrlStateId}::7';
    final first = reader.addListenerId(id, () {});
    final second = reader.addListenerId(id, () {});
    final thumbnail = reader.addListenerId('${reader.onlineImageId}::7', () {});
    reader.beginToParseImageUrl(7, false);
    reader.beginToParseImageUrl(6, false);
    thumbnail();
    first();
    first();
    expect(reader.state.parseImageUrlStates[7], LoadingState.loading);
    second();
    expect(reader.state.parseImageUrlStates[7], LoadingState.idle);
    expect(reader.executor.waitingCount, 0);
    await site.started.future;
    expect(site.indices, [6]);

    reader.beginToParseImageUrl(7, false);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6, 7]);
    expect(reader.state.images[7], isNotNull);
  });

  test('a replacement can use an admitted slot when every previous owner leaves before the callback', () async {
    final reader = open();
    final release = reader.addListenerId('${reader.parseImageUrlStateId}::5', () {});
    reader.beginToParseImageUrl(5, false);
    release();
    reader.state.updateVisibleImageIndices([6]);
    reader.beginToParseImageUrl(6, false);
    expect(reader.executor.scheduledCount, 1);
    expect(reader.executor.waitingCount, 0);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6]);
    expect(reader.state.parseImageUrlStates[5], LoadingState.idle);
  });

  test('unmounting before the reload indicator builds withdraws the URL and preserves the refresh key on return', () async {
    final reader = open();
    reader.state.updateVisibleImageIndices([6]);
    reader.beginToParseImageUrl(6, false);
    await site.started.future;
    final original = reader.addListenerId('${reader.onlineImageId}::7', () {});
    reader.state.images[7] = GalleryImage(url: 'https://one.invalid/old', reloadKey: 'same-page');
    reader.reloadImage(7);
    expect(reader.executor.waitingCount, 1);
    original();
    expect(reader.executor.waitingCount, 0);
    expect(reader.state.parseImageUrlStates[7], LoadingState.idle);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6]);
    reader.state.updateVisibleImageIndices([7]);
    reader.beginToParseImageUrl(7, false);
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6, 7]);
    expect(site.calls.last.cache, isFalse);
    expect(site.calls.last.reload, 'same-page');
  });

  test('a visible discovery outranks an image prefetch and satisfies other waiting href owners in its group', () async {
    final reader = open();
    final state = reader.state;
    state.thumbnails.fillRange(0, 4, null);
    state.updateVisibleImageIndices([2]);
    final key = '${reader.onlineImageId}::1';
    final original = reader.addListenerId(key, () {});
    var updates = 0;
    final preview = reader.addListenerId(key, () => updates++);
    final obsolete = reader.addListenerId('${reader.onlineImageId}::3', () {});
    reader.beginToParseImageUrl(4, false);
    reader.beginToParseImageHref(1);
    reader.beginToParseImageHref(2);
    reader.beginToParseImageHref(3);
    original();
    obsolete();
    expect(state.parseImageHrefsStates[3], LoadingState.idle);
    expect(state.parseImageHrefsStates[1], LoadingState.loading);

    await site.started.future;
    expect(site.calls, isEmpty);
    expect(site.groups, [0]);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(state.thumbnails[1]?.href, '/s/0123456789/42-2');
    expect(state.thumbnails[2]?.href, '/s/0123456789/42-3');
    expect(state.parseImageHrefsStates, everyElement(LoadingState.idle));
    expect(updates, 1);
    expect(site.groups, [0]);
    expect(site.indices, [4]);
    preview();
  });

  test('a thumbnail still owns a shared href after a page turn, but cannot keep the hidden reader running', () async {
    final reader = open();
    final state = reader.state;
    state.thumbnails[1] = null;
    state.updateVisibleImageIndices([1]);
    final key = '${reader.onlineImageId}::1';
    final original = reader.addListenerId(key, () {});
    final placeholder = reader.addListenerId('${reader.parseImageHrefsStateId}::1', () {});
    final thumbnail = reader.addListenerId(key, () {});
    reader.beginToParseImageHref(1);
    await site.started.future;
    state.updateVisibleImageIndices([2]);
    expect(site.groupToken!.isCancelled, isFalse);
    placeholder();
    original();
    expect(state.parseImageHrefsStates[1], LoadingState.loading);
    reader.setOnlineRouteCurrent(false);
    expect(site.groupToken!.isCancelled, isTrue);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(state.thumbnails[1], isNull);
    expect(state.parseImageHrefsStates[1], LoadingState.idle);
    thumbnail();
  });

  test('returning to an open menu restores a mounted preview without starting its suspended body', () async {
    final reader = open();
    final state = reader.state;
    state.isMenuOpen = true;
    state.thumbnails[1] = null;
    state.updateVisibleImageIndices([6]);
    final preview = reader.addListenerId('${reader.onlineImageId}::1', () {
      if (state.thumbnails[1] == null) {
        reader.beginToParseImageHref(1);
      } else {
        reader.beginToParseImageUrl(1, false);
      }
    });
    reader.beginToParseImageHref(1);
    await site.started.future;
    reader.setOnlineRouteCurrent(false);
    expect(site.groupToken!.isCancelled, isTrue);
    reader.didChangeAppLifecycleState(AppLifecycleState.hidden);
    reader.setOnlineRouteCurrent(true);
    expect(reader.executor.waitingCount, 0);
    reader.didChangeAppLifecycleState(AppLifecycleState.resumed);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(site.groups, [0, 0]);
    expect(state.thumbnails[1]?.href, '/s/0123456789/42-2');
    expect(site.calls, isEmpty);
    preview();
  });

  test('a queued reload keeps its key across suspension and failure, then retries without using cached metadata', () async {
    final reader = open();
    reader.state.updateVisibleImageIndices([6]);
    reader.beginToParseImageUrl(6, false);
    await site.started.future;
    reader.state.images[7] = GalleryImage(url: 'https://one.invalid/old', reloadKey: 'fresh');
    reader.state.updateVisibleImageIndices([7]);
    reader.beginToParseImageUrl(8, false);
    reader.reloadCurrentOnlinePage();
    reader.reloadCurrentOnlinePage();
    expect(reader.executor.waitingCount, 2);
    reader.didChangeAppLifecycleState(AppLifecycleState.hidden);
    expect(reader.executor.waitingCount, 0);
    reader.setOnlineRouteCurrent(false);
    reader.didChangeAppLifecycleState(AppLifecycleState.resumed);
    reader.beginToParseImageUrl(7, false);
    expect(reader.executor.waitingCount, 0);
    reader.setOnlineRouteCurrent(true);
    reader.beginToParseImageUrl(7, false);
    site.failPage = 7;
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(reader.state.parseImageUrlStates[7], LoadingState.error);
    expect(reader.state.parseImageUrlErrorMsg[7], isNotEmpty);

    reader.beginToParseImageUrl(7, true);
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6, 7, 7]);
    expect(site.calls.skip(1).map((c) => (c.cache, c.reload)), [(false, 'fresh'), (false, 'fresh')]);
    expect(reader.state.parseImageUrlStates[7], LoadingState.success);
    expect(reader.state.parseImageUrlErrorMsg[7], isNull);
    expect(reader.state.images[8], isNull);
  });

  test('a zero preload admits only visible lookups, explicit reloads and the open preview strip', () async {
    final previous = readSetting;
    readSetting = ReadSetting();
    addTearDown(() => readSetting = previous);
    readSetting.preloadDistance.value = 0;
    readSetting.preloadPageCount.value = 0;
    final reader = open();
    reader.state.updateVisibleImageIndices([6]);
    reader.state.thumbnails[1] = null;
    reader.beginToParseImageHref(1);
    reader.beginToParseImageUrl(7, false);
    expect(reader.executor.scheduledCount, 0);
    reader.beginToParseImageUrl(6, false);
    await site.started.future;
    reader.state.isMenuOpen = true;
    final preview = reader.addListenerId('${reader.onlineImageId}::1', () {});
    reader.beginToParseImageHref(1);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6]);
    expect(site.groups, [0]);
    expect(reader.state.thumbnails[1], isNotNull);
    reader.beginToParseImageUrl(1, false);
    reader.reloadCurrentOnlinePage();
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6, 6]);
    expect(site.calls.last.cache, isFalse);
    preview();
  });

  testWidgets('a strip shares one transport retry budget and can repair a failed visible original', (tester) async {
    final reader = open();
    final state = reader.state;
    state.thumbnails.fillRange(0, 3, null);
    state.updateVisibleImageIndices([0]);
    var repaired = 0;
    final id = reader.onlineImageId;
    addTearDown(reader.addListenerId('$id::0', () {
      if (state.thumbnails[0] != null) {
        repaired++;
      }
    }));
    addTearDown(reader.addListenerId('${reader.parseImageHrefsStateId}::0', () {}));
    site.groupError = const FormatException('Invalid thumbnail page');
    site.release();
    reader.beginToParseImageHref(0);
    await tester.pump();
    expect(state.parseImageHrefsStates[0], LoadingState.error);

    state.isMenuOpen = true;
    site.groupError = DioException(requestOptions: RequestOptions());
    for (final page in [1, 2]) {
      addTearDown(reader.addListenerId('$id::$page', () {}));
      reader.beginPreview(page);
    }
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(reader.executor.scheduledCount, 0);
    expect(site.groups, [0, 0, 0, 0]);
    expect(state.parseImageHrefsStates.take(3), everyElement(LoadingState.error));
    expect(repaired, 0);

    site.groupError = null;
    site.includeFirst = true;
    reader.beginPreview(2);
    await tester.pump();
    expect(site.groups, [0, 0, 0, 0, 0]);
    expect(state.parseImageHrefsStates.take(3), everyElement(LoadingState.idle));
    expect(state.thumbnails[0]?.href, '/s/0123456789/42-1');
    expect(repaired, 1);
    expect(site.calls, isEmpty);
  });

  for (final stable in [true, false]) {
    testWidgets('the strip follows one access change without publishing the old group, stable=$stable', (tester) async {
      final reader = open();
      final state = reader.state;
      state.isMenuOpen = true;
      state.thumbnails.fillRange(0, 3, null);
      state.updateVisibleImageIndices([6]);
      for (final page in [1, 2]) {
        addTearDown(reader.addListenerId('${reader.onlineImageId}::$page', () {}));
        addTearDown(reader.addListenerId(reader.previewStateId(page), () {}));
        reader.beginPreview(page);
      }
      await tester.pump();
      expect(site.groups, [0]);
      // Only the retired client supplies the first page.
      site.includeFirst = true;
      final replacement = _Site()
        ..changeAccess = !stable
        ..release();
      ehRequest = replacement;
      site.release();
      await tester.pump();
      expect(reader.executor.scheduledCount, 0);
      expect(replacement.groups, [0]);
      expect(state.thumbnails[0], isNull);
      if (!stable) {
        expect(state.thumbnails.sublist(1, 3), everyElement(isNull));
        expect(state.parseImageHrefsStates.sublist(1, 3), everyElement(LoadingState.error));
        replacement.changeAccess = false;
        reader.beginPreview(2, retry: true);
        await tester.pump();
        expect(replacement.groups, [0, 0]);
      }
      expect(state.thumbnails.sublist(1, 3), everyElement(isNotNull));
      expect([...site.calls, ...replacement.calls], isEmpty);
    });
  }

  test('a thumbnail restriction stops the group, adjacent lookups and pending retries', () async {
    final reader = open();
    reader.state.updateVisibleImageIndices([1, 6]);
    reader.state.thumbnails[1] = null;
    site.groupError = EHSiteException(type: EHSiteExceptionType.exceedLimit, message: 'quota');
    reader.beginToParseImageHref(1);
    await site.started.future;
    reader.beginToParseImageUrl(6, false);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(site.indices, isEmpty);
    expect(site.groups, [0]);
    expect(reader.readerLimits.until, isNotNull);
    expect(reader.state.parseImageHrefsStates[1], LoadingState.error);
    expect(reader.state.parseImageUrlStates[6], LoadingState.error);
  });

  test('the latest valid deadline wins, expires without a timer and ignores quotes and invalid headers', () {
    final start = DateTime.utc(2026, 1, 1);
    var now = start;
    final limits = OnlineReaderLimits(now: () => now);
    expect(limits.observeHeaders(503, ['-1', 'not a date']), isFalse);
    expect(limits.observeWarning('Your IP address has changed. Please reload the image.'), isFalse);
    expect(limits.observeWarning('<h1>You have exceeded your image limit</h1><blockquote>You are opening pages too fast.</blockquote>'), isFalse);
    expect(limits.observeWarning('<h1>You are opening pages too fast</h1><div id="cdiv">Your IP address is temporarily banned</div>'), isFalse);
    expect(limits.until, isNull);
    final end = start.add(const Duration(minutes: 3));
    expect(limits.observeHeaders(503, ['0', HttpDate.format(end)]), isTrue);
    expect(limits.observeHeaders(429, ['15']), isTrue);
    expect(limits.until, end);
    now = end;
    expect(limits.until, isNull);
    expect(limits.observeWarning('Your IP address is temporarily banned. Your ban expires in 42 minutes.'), isTrue);
    expect(limits.until, end.add(const Duration(minutes: 42)));
    final quota = OnlineReaderLimits(now: () => now);
    expect(quota.observeWarning('<html><img id="img" src="https://exhentai.org/img/509.gif"></html>'), isTrue);
    expect(quota.until, now.add(const Duration(minutes: 5)));
  });

  for (final restriction in ['429', 'retry-after', 'quota', 'ban', '509 page', 'warning']) {
    test('a $restriction response blocks queued hrefs, URLs, reloads and reopens on the same site only', () async {
      final reader = open();
      final request = RequestOptions(path: '/page');
      site.unexpected = switch (restriction) {
        'quota' => EHSiteException(type: EHSiteExceptionType.exceedLimit, message: 'quota'),
        'ban' => EHSiteException(type: EHSiteExceptionType.banned, message: 'Your IP address is temporarily banned'),
        '509 page' => EHParseException(type: EHParseExceptionType.exceedLimit, message: 'quota'),
        _ => DioException.badResponse(
            statusCode: restriction == '429' ? 429 : 503,
            requestOptions: request,
            response: Response<String>(
              requestOptions: request,
              statusCode: restriction == '429' ? 429 : 503,
              headers: Headers.fromMap({if (restriction == 'retry-after') HttpHeaders.retryAfterHeader: ['45']}),
              data: restriction == 'warning' ? '<p>You are opening pages too fast</p>' : '',
            ),
          ),
      };
      reader.state.updateVisibleImageIndices([6, 7]);
      reader.beginToParseImageUrl(6, false);
      await site.started.future;
      reader.beginToParseImageUrl(7, false);
      reader.state.thumbnails[1] = null;
      reader.beginToParseImageHref(1);
      site.release();
      await reader.executor.join(withWaiting: true);
      expect(reader.readerLimits.until, isNotNull);
      expect(reader.state.parseImageUrlStates[6], LoadingState.error);
      expect(reader.state.parseImageUrlStates[7], LoadingState.error);
      reader.reloadCurrentOnlinePage();
      reader.beginToParseImageUrl(7, true);
      await reader.executor.join(withWaiting: true);
      reader.closeOnlineReader();
      final again = open();
      again.state.updateVisibleImageIndices([6]);
      again.beginToParseImageUrl(6, false);
      await again.executor.join(withWaiting: true);
      expect(site.indices, [6]);
      expect(site.groups, isEmpty);
      final other = open(host: 'two.invalid');
      other.state.updateVisibleImageIndices([6]);
      other.beginToParseImageUrl(6, false);
      await other.executor.join(withWaiting: true);
      expect(site.indices, [6, 6]);
      expect(site.calls.last.href, contains('two.invalid'));
    });
  }

  test('same-source discovery remains shared when the first original leaves', () async {
    final reader = open(serial: false);
    reader.executor.rate = null;
    reader.state.thumbnails.fillRange(0, 3, null);
    reader.state.updateVisibleImageIndices([1, 2]);
    reader.beginToParseImageHref(1);
    await site.started.future;
    reader.beginToParseImageHref(2);
    await Future<void>.delayed(Duration.zero);
    reader.state.updateVisibleImageIndices([2]);
    expect(site.groupToken!.isCancelled, isFalse);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect(site.groups, [0]);
    expect(reader.state.thumbnails[2]?.href, endsWith('42-3'));
    expect(reader.state.thumbnails[1]?.href, endsWith('42-2'));
  });

  test('an invalid page address leaves a recoverable indicator without scheduling a GET', () async {
    final reader = open();
    reader.state.updateVisibleImageIndices([6]);
    final thumbnail = reader.state.thumbnails[6]!;
    final valid = thumbnail.href;
    thumbnail.href = 'https://[invalid/6';
    reader.beginToParseImageUrl(6, false);
    expect(reader.state.parseImageUrlStates[6], LoadingState.error);
    expect(reader.executor.scheduledCount, 0);
    thumbnail.href = valid;
    site.release();
    reader.beginToParseImageUrl(6, true);
    await reader.executor.join(withWaiting: true);
    expect(site.indices, [6]);
    expect(reader.state.images[6], isNotNull);
  });

  test('closing immediately drains reserved and waiting slots without invoking the site', () async {
    final reader = open(serial: false);
    for (final page in [4, 5, 6, 7]) {
      reader.beginToParseImageUrl(page, false);
    }
    reader.closeOnlineReader();
    await reader.closeExecutor();
    expect(site.calls, isEmpty);
    expect(reader.state.parseImageUrlStates, everyElement(LoadingState.idle));
    expect(reader.executor.scheduledCount, 0);
  });

  test('an unexpected parse failure is reported and leaves the next request runnable', () async {
    final reader = open();
    reader.state.updateVisibleImageIndices([6]);
    site.unexpected = StateError('fixture');
    reader.beginToParseImageUrl(6, false);
    reader.beginToParseImageUrl(7, false);
    site.release();
    await reader.executor.join(withWaiting: true);
    expect((log as _Log).errors, [isA<StateError>()]);
    expect(reader.state.parseImageUrlStates[6], LoadingState.error);
    expect(reader.state.parseImageUrlErrorMsg[6], isNotEmpty);
    expect(reader.state.images[7], isNotNull);
    expect(reader.executor.scheduledCount, 0);
  });

  test('the same page index in different gallery tokens and sites has independent ownership', () async {
    final first = open();
    final otherEdition = open(token: 'abcdef0123');
    final otherSite = open(host: 'two.invalid');
    for (final reader in [first, otherEdition, otherSite]) {
      reader.state.updateVisibleImageIndices([6]);
      reader.beginToParseImageUrl(6, false);
    }
    await Future<void>.delayed(Duration.zero);
    expect(site.calls.map((c) => c.href), [
      'https://one.invalid/0123456789/6',
      'https://one.invalid/abcdef0123/6',
      'https://two.invalid/0123456789/6',
    ]);
    first.closeOnlineReader();
    expect(site.calls.map((c) => c.token.isCancelled), [true, false, false]);
    site.release();
    for (final reader in [first, otherEdition, otherSite]) {
      await reader.executor.join(withWaiting: true);
    }
    expect(first.state.images[6], isNull);
    expect(otherEdition.state.images[6]?.url, contains('one.invalid/abcdef0123'));
    expect(otherSite.state.images[6]?.url, contains('two.invalid/0123456789'));
  });

  group('mounted online originals', () {
    final fixture = ReaderWorkflowFixture(42, _count);
    setUp(fixture.install);

    testWidgets('a rejected strip group goes quiet until a new menu demand', (tester) async {
      readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
      readSetting.preloadPageCount.value = 0;
      readSetting.showThumbnails.value = true;
      site.cached = fixture.images;
      site.groupError = const FormatException('Invalid thumbnail page');
      final info = _info()
        ..initialIndex = 0
        ..currentImageIndex = 0;
      final reader = ReadPageLogic(readPageInfo: info);
      _seed(reader, cached: fixture.images);
      final state = reader.state;
      state.images[0] = GalleryImage(url: fixture.images.first.url);
      state.thumbnails.fillRange(1, 3, null);
      try {
        await tester.pumpWidget(GetMaterialApp(
          home: const Scaffold(),
          getPages: [
            GetPage(name: '/reader', page: () => const ReadPage(), binding: BindingsBuilder(() => Get.put<ReadPageLogic>(reader))),
          ],
        ));
        Get.toNamed<void>('/reader', arguments: info);
        await pumpUntil(tester, () => state.imageContainerSizes[0] != null);
        reader.toggleMenu();
        await pumpUntil(tester, () => site.groups.isNotEmpty && reader.executor.waitingCount > 0);
        await tester.pump(const Duration(milliseconds: 600));
        expect(state.parseImageHrefsStates[1], LoadingState.loading);
        expect(binding.transientCallbackCount, greaterThan(0));
        site.release();
        await pumpUntil(tester, () => reader.executor.scheduledCount == 0 && binding.imageCache.pendingImageCount == 0);
        reader.update([reader.thumbnailNoId]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(state.parseImageHrefsStates.sublist(1, 3), everyElement(LoadingState.error));
        expect(site.groups, [0]);
        expect(binding.transientCallbackCount, 0);
        expect(binding.hasScheduledFrame, isFalse);
        final retry = find.byTooltip('parsePageFailed'.tr).hitTestable();
        expect(retry, findsNWidgets(2));
        await tester.tap(retry.first);
        await pumpUntil(tester, () => site.groups.length == 2 && reader.executor.scheduledCount == 0);
        expect(state.visibleImageIndices.value, [0]);
        reader.toggleMenu();
        await tester.pump();
        site.groupError = null;
        reader.toggleMenu();
        await pumpUntil(tester, () => state.thumbnails[1] != null && state.thumbnails[2] != null);
        expect(site.groups, [0, 0, 0]);
        expect(state.parseImageHrefsStates.sublist(1, 3), everyElement(LoadingState.idle));
        expect(site.calls, isEmpty);
      } finally {
        site.release();
        await fixture.close(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

    for (final outcome in ['visible error', 'offscreen error', 'same session', 'changed session']) {
      testWidgets('the original widget handles $outcome without duplicating a lookup', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(960, 650);
        addTearDown(tester.view.reset);
        readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
        readSetting.preloadPageCount.value = 1;
        readSetting.enablePageTurnAnime.value = false;
        readSetting.showThumbnails.value = false;
        site.cached = List.of(fixture.images);
        if (outcome.endsWith('error')) {
          site.failPage = 6;
        }
        late ReadPageLogic reader;
        try {
          await tester.pumpWidget(GetMaterialApp(
            locale: const Locale('en', 'US'),
            translations: LocaleText(),
            home: const Scaffold(),
            getPages: [
              GetPage(
                name: '/reader',
                page: () => const ReadPage(),
                binding: BindingsBuilder(() {
                  reader = ReadPageLogic(readPageInfo: Get.arguments as ReadPageInfo);
                  _seed(reader, cached: fixture.images);
                  Get.put<ReadPageLogic>(reader);
                }),
              ),
            ],
          ));
          Get.toNamed<void>('/reader', arguments: _info());
          await pumpUntil(tester, () => site.calls.isNotEmpty && reader.isOnlinePageVisible(6));
          await tester.pump(const Duration(milliseconds: 400));
          expect(site.indices, [6]);
          final state = reader.state;
          final error = find.text('Synthetic failure').hitTestable();
          if (outcome == 'visible error') {
            site.release();
            await pumpUntil(tester, () => error.evaluate().isNotEmpty);
            expect(state.parseImageUrlStates[6], LoadingState.error);
            expect(site.indices.where((i) => i == 6), hasLength(1));
            await tester.tap(error);
          } else {
            reader.jump2ImageIndex(7);
            await pumpUntil(tester, () => reader.isOnlinePageVisible(7));
            expect(site.calls.single.token.isCancelled, isFalse);
            site.release();
            await pumpUntil(tester, () => state.imageContainerSizes[7] != null);
            expect(state.parseImageUrlStates[6], outcome == 'offscreen error' ? LoadingState.idle : LoadingState.success);
            expect(site.indices.where((i) => i == 6), hasLength(1));
            if (outcome == 'changed session') {
              site.favoriteSessionRevision.value++;
              site.cached![6] = fixture.images.first;
            }
            reader.jump2ImageIndex(6);
          }
          await pumpUntil(tester, () => reader.isOnlinePageVisible(6) && state.imageContainerSizes[6] != null);
          expect(error, findsNothing);
          expect(state.images[6]?.url, site.cached![6].url);
          final calls = site.calls.where((c) => c.href.endsWith('/6'));
          expect(calls.map((c) => c.cache), outcome == 'same session' ? [true] : [true, false]);
          await tester.pump(const Duration(milliseconds: 350));
          expect(tester.takeException(), isNull);
        } finally {
          site.release();
          await fixture.close(tester);
        }
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
    }

    for (final (direction, preload, action, target) in [
      (ReadDirection.left2rightList, 1, 'idle URL', 10),
      (ReadDirection.top2bottomList, 0, 'idle href', 5),
      (ReadDirection.right2leftList, 1, 'withdrawn queue', 8),
      (ReadDirection.top2bottomList, 1, 'offscreen completion', 6),
      (ReadDirection.left2rightList, 0, 'route cover', 8),
    ]) {
      testWidgets('mounted placeholders stop ticking after $action and resume on demand', (tester) async {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(2000, 1200);
        addTearDown(tester.view.reset);
        readSetting.readDirection.value = direction;
        readSetting.preloadDistance.value = preload;
        readSetting.enablePageTurnAnime.value = false;
        readSetting.showThumbnails.value = true;
        site.cached = fixture.images;
        late ReadPageLogic reader;
        Future<void> settled() async {
          final state = reader.state;
          await pumpUntil(tester, () =>
              reader.executor.scheduledCount == 0 &&
              binding.imageCache.pendingImageCount == 0 &&
              state.visibleImageIndices.value.isNotEmpty &&
              state.visibleImageIndices.value.every((i) => state.imageContainerSizes[i] != null));
          // Let the fitted layout and the finite image fades finish.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          await tester.pump(const Duration(milliseconds: 600));
          await tester.pump();
          expect(binding.transientCallbackCount, 0);
          expect(binding.hasScheduledFrame, isFalse);
        }

        try {
          await tester.pumpWidget(GetMaterialApp(
            home: const Scaffold(),
            getPages: [
              GetPage(
                name: '/reader',
                page: () => const ReadPage(),
                binding: BindingsBuilder(() {
                  reader = ReadPageLogic(readPageInfo: Get.arguments as ReadPageInfo);
                  _seed(reader, cached: fixture.images);
                  if (action == 'idle href') {
                    reader.state.thumbnails[3] = null;
                  }
                  Get.put<ReadPageLogic>(reader);
                }),
              ),
            ],
          ));
          Get.toNamed<void>('/reader', arguments: _info());
          await pumpUntil(tester, () => site.calls.isNotEmpty && reader.isOnlinePageVisible(6));
          await tester.pump(const Duration(milliseconds: 600));
          expect(site.indices, [6]);
          final spinner = find.descendant(
            of: find.byWidgetPredicate((w) => w is ReaderPageRegion && w.index == 6),
            matching: find.byType(LoadingStateIndicator),
          );
          expect(tester.widget<LoadingStateIndicator>(spinner).loadingState, LoadingState.loading);
          expect(binding.transientCallbackCount, greaterThan(0));
          if (action == 'route cover') {
            reader.setOnlineRouteCurrent(false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 600));
            expect(site.calls.single.token.isCancelled, isTrue);
            expect(binding.transientCallbackCount, 0);
            reader.setOnlineRouteCurrent(true);
            await tester.pump();
            expect(tester.widget<LoadingStateIndicator>(spinner).loadingState, LoadingState.loading);
            expect(binding.transientCallbackCount, greaterThan(0));
          } else if (action == 'withdrawn queue') {
            final waiting = reader.executor.waitingCount;
            readSetting.preloadDistance.value = 0;
            await tester.pump();
            expect(reader.executor.waitingCount, lessThan(waiting));
          } else if (action == 'offscreen completion') {
            reader.jump2ImageIndex(7);
            await pumpUntil(tester, () => reader.isOnlinePageVisible(7) && !reader.isOnlinePageVisible(6));
            expect(site.calls.single.token.isCancelled, isFalse);
          }
          site.release();
          await settled();
          final state = reader.state;
          final mounted = tester.widgetList<ReaderPageRegion>(find.byType(ReaderPageRegion, skipOffstage: false)).map((page) => page.index).toSet();
          if (action == 'idle href') {
            expect(mounted, contains(3));
            expect(site.groups, isEmpty);
          }
          expect(mounted, contains(target));
          expect(reader.isOnlinePageVisible(target), isFalse);
          reader.jump2ImageIndex(target);
          await pumpUntil(tester, () => reader.isOnlinePageVisible(target) && state.imageContainerSizes[target] != null);
          await settled();
          expect(site.indices.where((i) => i == target), hasLength(1));
        } finally {
          site.release();
          await fixture.close(tester);
        }
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
    }

    for (final size in [const Size(960, 650), const Size(650, 960)]) {
      testWidgets('horizontal three-screen preloading respects both layout and network extents at $size', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        readSetting.readDirection.value = ReadDirection.left2rightList;
        readSetting.preloadDistance.value = 3;
        readSetting.showThumbnails.value = false;
        site.cached = fixture.images;
        late ReadPageLogic reader;
        try {
          await tester.pumpWidget(GetMaterialApp(
            home: const Scaffold(),
            getPages: [
              GetPage(
                name: '/reader',
                page: () => const ReadPage(),
                binding: BindingsBuilder(() {
                  reader = ReadPageLogic(readPageInfo: Get.arguments as ReadPageInfo);
                  _seed(reader, cached: fixture.images);
                  Get.put<ReadPageLogic>(reader);
                }),
              ),
            ],
          ));
          Get.toNamed<void>('/reader', arguments: _info());
          await pumpUntil(tester, () => site.calls.isNotEmpty && reader.isOnlinePageVisible(6));
          await tester.pump(const Duration(milliseconds: 400));
          final list = tester.widget<ScrollablePositionedList>(find.byType(ScrollablePositionedList).first);
          expect(list.minCacheExtent, 3 * size.height);
          final frame = tester.getRect(find.byKey(reader.readerViewport.key));
          final within = <int>{};
          final mounted = find.byType(ReaderPageRegion, skipOffstage: false).evaluate();
          for (final element in mounted) {
            final box = element.renderObject! as RenderBox;
            if (frame.inflate(3 * frame.width).overlaps(box.localToGlobal(Offset.zero) & box.size)) {
              within.add((element.widget as ReaderPageRegion).index);
            }
          }
          if (size.width < size.height) {
            expect(mounted.length, greaterThan(within.length));
          }
          expect(within.length, greaterThan(reader.state.visibleImageIndices.value.length));
          site.release();
          await reader.executor.join(withWaiting: true);
          expect(site.indices, unorderedEquals(within));
        } finally {
          site.release();
          await fixture.close(tester);
        }
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
    }

    for (final direction in [
      ReadDirection.left2rightSinglePage,
      ReadDirection.right2leftDoubleColumn,
      ReadDirection.left2rightList,
      ReadDirection.right2leftList,
      ReadDirection.top2bottomList,
    ]) {
      testWidgets('$direction drops obsolete queued lookups and starts visible originals before retained prefetch', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(960, 650);
        addTearDown(tester.view.reset);
        readSetting.readDirection.value = direction;
        readSetting.preloadPageCount.value = 3;
        readSetting.enablePageTurnAnime.value = false;
        readSetting.showThumbnails.value = false;
        site.cached = fixture.images;
        late ReadPageLogic reader;
        Set<int> mountedPages() => tester
            .widgetList<ReaderPageRegion>(find.byType(ReaderPageRegion, skipOffstage: false))
            .map((page) => page.index)
            .toSet();

        try {
          await tester.pumpWidget(GetMaterialApp(
            locale: const Locale('en', 'US'),
            translations: LocaleText(),
            home: const Scaffold(),
            getPages: [
              GetPage(
                name: '/reader',
                page: () => const ReadPage(),
                binding: BindingsBuilder(() {
                  reader = ReadPageLogic(readPageInfo: Get.arguments as ReadPageInfo);
                  _seed(reader, cached: fixture.images);
                  Get.put<ReadPageLogic>(reader);
                }),
              ),
            ],
          ));
          Get.toNamed<void>('/reader', arguments: _info());
          await pumpUntil(tester, () => site.calls.isNotEmpty && reader.isOnlinePageVisible(6));
          expect(reader.state.visibleImageIndices.value, contains(site.indices.single));
          expect(reader.executor.waitingCount, greaterThan(0));
          reader.jump2ImageIndex(16);
          await pumpUntil(tester, () => reader.isOnlinePageVisible(16) && !mountedPages().contains(6));
          if (direction == ReadDirection.left2rightSinglePage) {
            readSetting.showThumbnails.value = true;
            reader.toggleMenu();
            await tester.pump();
            readSetting.preloadPageCount.value = 1;
            await pumpUntil(tester, () => mountedPages().length == 3 && reader.isOnlinePageVisible(16));
            expect(mountedPages(), unorderedEquals([15, 16, 17]));
            reader.toggleMenu();
          }
          await tester.pump();
          final visible = reader.state.visibleImageIndices.value;
          final mounted = mountedPages();
          expect(visible, contains(16));
          expect(mounted.length, greaterThan(visible.length));
          final sent = site.indices.single;
          expect(site.calls.single.token.isCancelled, isFalse);
          final window = <int>{...visible};
          if (reader.isInListReadDirection) {
            final frame = tester.getRect(find.byKey(reader.readerViewport.key));
            final distance = direction == ReadDirection.top2bottomList ? frame.height : frame.width;
            for (final element in find.byType(ReaderPageRegion, skipOffstage: false).evaluate()) {
              final box = element.renderObject! as RenderBox;
              if (frame.inflate(distance).overlaps(box.localToGlobal(Offset.zero) & box.size)) {
                window.add((element.widget as ReaderPageRegion).index);
              }
            }
          } else {
            window.addAll(mounted.where((i) => visible.any((page) => (page - i).abs() <= readSetting.preloadPageCount.value)));
          }
          expect(window.length, greaterThan(visible.length));
          expect(reader.executor.waitingCount, window.length);
          final states = reader.state.parseImageUrlStates;
          expect([for (var i = 0; i < _count; i++) if (states[i] == LoadingState.loading) i], unorderedEquals({...window, sent}));

          // A settings change takes effect even when the physical cache
          // remains mounted. No sent request is restarted.
          if (reader.isInListReadDirection || reader.isInDoubleColumnReadDirection) {
            readSetting.preloadDistance.value = 0;
            readSetting.preloadPageCount.value = 0;
            await tester.pump();
            expect(reader.executor.waitingCount, visible.length);
            expect(site.indices, [sent]);
            readSetting.preloadDistance.value = 1;
            readSetting.preloadPageCount.value = 3;
            await tester.pump();
            expect(reader.executor.waitingCount, window.length);
          }

          // Hold the sent first call until the new layout has settled.
          // Drain metadata before the next frame can change fitted sizes.
          site.release();
          await reader.executor.join(withWaiting: true);
          expect(site.indices.skip(1).take(visible.length), unorderedEquals(visible));
          expect(site.indices.skip(1), unorderedEquals(window));
          expect(reader.executor.scheduledCount, 0);
          await pumpUntil(tester, () => reader.state.imageContainerSizes[16] != null);
          expect(reader.state.images[16]?.url, fixture.images[16].url);
          await tester.pump(const Duration(milliseconds: 350));
          expect(tester.takeException(), isNull);
        } finally {
          site.release();
          await fixture.close(tester);
        }
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
    }
  });
}

ReadPageInfo _info({String host = 'one.invalid', String token = '0123456789'}) => ReadPageInfo(
      mode: ReadMode.online,
      gid: 42,
      token: token,
      galleryTitle: 'Queue fixture',
      initialIndex: 6,
      pageCount: _count,
      galleryUrl: 'https://$host/$token',
      readProgressRecordStorageKey: 'online-queue',
      useSuperResolution: false,
    );

void _seed(ReadPageLogic reader, {List<GalleryImage>? cached, bool serial = true}) {
  // A single gated request makes every queue transition deterministic.
  if (serial) {
    reader.executor.concurrency = 1;
    reader.executor.rate = null;
  }
  for (var index = 0; index < _count; index++) {
    reader.state.thumbnails[index] = GalleryThumbnail(
      href: '${reader.state.readPageInfo.galleryUrl}/$index',
      isLarge: true,
      thumbUrl: cached?[index].url ?? '',
    );
  }
}

class _UnitReader extends ReadPageLogic {
  _UnitReader(ReadPageInfo info) : super(readPageInfo: info);

  Future<void>? _closing;
  Future<void> closeExecutor() => _closing ??= executor.close().then<void>((_) {});

  @override
  void onReady() {}
}

class _HeldImageReader extends _UnitReader {
  _HeldImageReader() : super(_info()..galleryUrl = 'https://exhentai.org/g/42/0123456789/');

  final started = Completer<void>();
  final _reply = Completer<GalleryImage>();

  @override
  Future<GalleryImage> requestImage(int index, bool reParse, String? reloadKey, {CancelToken? cancelToken}) {
    started.complete();
    return _reply.future;
  }

  void release() {
    if (!_reply.isCompleted) {
      _reply.complete(GalleryImage(url: 'https://old.invalid/6.png'));
    }
  }
}

class _Log extends LogService {
  final errors = <Object?>[];
  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => errors.add(error);

  @override
  void trace(Object msg, [bool withStack = false]) {}
}

class _Site extends EHRequest {
  final started = Completer<void>();
  late final _gate = Completer<void>();
  final calls = <({String href, CancelToken token, String? reload, bool cache})>[];
  final groups = <int>[];
  final groupCacheReads = <bool>[];
  List<Completer<void>> replies = const [];
  bool includeFirst = false;
  bool changeAccess = false;
  CancelToken? groupToken;
  int? failPage;
  Object? unexpected;
  Object? groupError;
  List<GalleryImage>? cached;

  Iterable<int> get indices => calls.map((call) => int.parse(Uri.parse(call.href).pathSegments.last));

  void release() {
    if (!_gate.isCompleted) {
      _gate.complete();
    }
  }

  Future<void> _wait() {
    if (!started.isCompleted) {
      started.complete();
    }
    return _gate.future;
  }

  @override
  Future<T> requestImagePage<T>(String href,
      {String? reloadKey, CancelToken? cancelToken, bool useCacheIfAvailable = true, required HtmlParser<T> parser}) async {
    calls.add((href: href, token: cancelToken!, reload: reloadKey, cache: useCacheIfAvailable));
    final index = int.parse(Uri.parse(href).pathSegments.last);
    await _wait();
    final reply = replies.elementAtOrNull(calls.length - 1);
    if (reply != null) {
      await reply.future;
    }
    if (unexpected case final error?) {
      unexpected = null;
      throw error;
    }
    if (failPage == index) {
      failPage = null;
      throw EHParseException(type: EHParseExceptionType.unsupportedImagePageStyle, message: 'Synthetic failure');
    }
    return GalleryImage(url: cached?[index].url ?? '$href.png') as T;
  }

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    groups.add(thumbnailsPageIndex);
    groupCacheReads.add(useCacheIfAvailable);
    groupToken = cancelToken;
    await _wait();
    if (changeAccess) {
      favoriteSessionRevision.value++;
    }
    if (groupError case final error?) {
      throw error;
    }
    return DetailPageInfo(
      imageNoFrom: 0,
      imageNoTo: _count - 1,
      imageCount: _count,
      currentPageNo: 1,
      pageCount: 1,
      thumbnails: [
        for (final number in [if (includeFirst) 1, 2, 3])
          GalleryThumbnail(href: '/s/0123456789/42-$number', thumbUrl: cached?[number - 1].url ?? '', isLarge: true),
      ],
    ) as T;
  }
}
