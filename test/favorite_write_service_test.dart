import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart' show createProxyHttpClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/config.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_cache_manager.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/ranklist_cooldown_store.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/favorite_write_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:system_network_proxy_platform_interface/system_network_proxy_platform_interface.dart';

import 'fixtures/favorite_form.dart';

const _eh = 'e-hentai.org';
const _ex = 'exhentai.org';
const _first = 901;
const _second = 902;
const _note = '\r\n  日本語 🐈 & <tag> + % = "\' &copy;\r\nYou are opening pages too fast.\n  ';
const _loginHtml = '''
<!doctype html><title>E-Hentai.org Login</title>
<form action="https://forums.e-hentai.org/index.php?act=Login&amp;CODE=01"
    method="post" name="ipb_login_form"><input name="PassWord" type="password"></form>
''';

GalleryUrl _gallery(int gid, {bool isEH = true}) => GalleryUrl(isEH: isEH, gid: gid, token: _token(gid));
String _token(int gid) => 'mock${gid.toString().padLeft(6, '0')}';

typedef _Value = ({int category, String note});
typedef _Visit = ({String method, int gid, String origin, int account});
typedef _Read = FutureOr<String?> Function(_Visit, HttpResponse);
typedef _Write = FutureOr<bool> Function(_Visit, HttpResponse);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'fresh popup controls and note verify adds, moves, no-ops and confirmed removals',
      () => _exercise((site) async {
            final a = _gallery(1);
            final b = _gallery(2);
            final c = _gallery(3);
            site.put(b, 2, _note);
            site.put(c, 4, 'untouched');
            await favoriteSetting.fetchDataFromEH();
            expect(favoriteSetting.favoriteCounts, [0, 0, 1, 0, 1, 0, 0, 0, 0, 0]);

            final cachedA = await _seedCache('${a.url}?p=0&hc=1', 'obsolete detail');
            final cachedB = await _seedCache('${b.url}?p=0&hc=0', 'obsolete detail');
            final cachedC = await _seedCache('${c.url}?p=0&hc=0', 'unrelated detail');
            final stalePopup = await _seedCache('https://$_eh/gallerypopups.php?gid=1&t=${a.token}&act=addfav', _loginHtml);
            final events = <FavoriteGalleryChange>[];
            final subscription = _service.changes.listen(events.add);
            addTearDown(subscription.cancel);

            final result = await _change([a, b, c, a], const FavoriteWriteAction.setCategory(4));
            expect(result.items.map((item) => item.status), [
              FavoriteWriteStatus.applied,
              FavoriteWriteStatus.applied,
              FavoriteWriteStatus.unchanged,
              FavoriteWriteStatus.notSubmitted,
            ]);
            expect(result.items.last.issue, FavoriteWriteIssue.duplicate);
            expect(events.map((event) => (event.item.gallery.url, event.item.category, event.item.categoryName)), [
              (a.url, 4, 'Fixture 4'),
              (b.url, 4, 'Fixture 4'),
              (c.url, 4, 'Fixture 4'),
            ]);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1', 'GET 2', 'POST 2', 'GET 2', 'GET 3']);
            expect(site.forms, [
              {'favcat': '4', 'favnote': '', 'apply': 'Add to Favorites', 'update': '1'},
              {'favcat': '4', 'favnote': _note, 'apply': 'Apply Changes', 'update': '1'},
            ]);
            expect(site.value(b), (category: 4, note: _note));
            expect(site.value(c), (category: 4, note: 'untouched'));
            expect(favoriteSetting.favoriteCounts, site.counts(_eh, _first));
            expect(favoriteSetting.favoriteCounts[4], 3);
            expect(await DioCacheDao.selectByCacheKey(cachedA), isNull);
            expect(await DioCacheDao.selectByCacheKey(cachedB), isNull);
            expect(await DioCacheDao.selectByCacheKey(cachedC), isNotNull);
            expect(utf8.decode((await DioCacheDao.selectByCacheKey(stalePopup))!.content), _loginHtml);
            expect(await appDb.select(appDb.dioCache).get(), hasLength(2));

            site.clearActivity();
            final cancelled = (await _change([b], const FavoriteWriteAction.remove(confirmed: false))).items.single;
            expect(cancelled.issue, FavoriteWriteIssue.confirmationRequired);
            expect(site.activity, isEmpty);
            final removal = (await _change([b], const FavoriteWriteAction.remove(confirmed: true))).items.single;
            expect(removal.isConfirmed, isTrue);
            expect(removal.category, isNull);
            expect(site.activity, ['GET 2', 'POST 2', 'GET 2']);
            expect(site.value(b), isNull);
            expect(favoriteSetting.favoriteCounts[4], 2);
            expect(favoriteSetting.favoriteCounts, site.counts(_eh, _first));
            final again = (await _change([b], const FavoriteWriteAction.remove(confirmed: true))).items.single;
            expect(again.status, FavoriteWriteStatus.unchanged);
            expect(site.forms, hasLength(1));
            expect(favoriteSetting.favoriteCounts[4], 2);
          }));

  test(
      'keeps explicit actions, note edits, identity and batch size bounded',
      () => _exercise((site) async {
            final a = _gallery(1);
            final b = _gallery(2);
            site.put(b, 2, _note);
            final limit = await _change([for (var gid = 1; gid <= 26; gid++) _gallery(gid)], const FavoriteWriteAction.add(0));
            expect(limit.items.map((item) => item.issue).toSet(), {FavoriteWriteIssue.selectionLimit});
            final badCategory = (await _change([a], const FavoriteWriteAction.move(10))).items.single;
            expect(badCategory.issue, FavoriteWriteIssue.invalidCategory);
            expect(site.activity, isEmpty);

            final moveAbsent = (await _change([a], const FavoriteWriteAction.move(4))).items.single;
            final alreadyFiled = (await _change([b], const FavoriteWriteAction.add(4))).items.single;
            final changedBeforeRemove = (await _change(
              [b],
              const FavoriteWriteAction.remove(confirmed: true, expectedCategory: 1),
            ))
                .items
                .single;
            final changedBeforeEdit = (await _change(
              [b],
              FavoriteWriteAction.editPopup(original: const FavoritePopupValue(2, 'old draft'), target: const FavoritePopupValue(2, 'new draft')),
            ))
                .items
                .single;
            expect([
              moveAbsent.issue,
              alreadyFiled.issue,
              changedBeforeRemove.issue,
              changedBeforeEdit.issue
            ], [
              FavoriteWriteIssue.notFavorited,
              FavoriteWriteIssue.alreadyFavorited,
              FavoriteWriteIssue.stateChanged,
              FavoriteWriteIssue.stateChanged,
            ]);
            expect(site.activity, ['GET 1', 'GET 2', 'GET 2', 'GET 2']);
            expect(site.value(b), (category: 2, note: _note));
            final edit = (await _change(
              [b],
              FavoriteWriteAction.editPopup(original: const FavoritePopupValue(2, _note), target: const FavoritePopupValue(2, 'updated')),
            )).items.single;
            expect(edit.status, FavoriteWriteStatus.applied);
            expect(site.value(b), (category: 2, note: 'updated'));
            final wrongToken = a.copyWith(token: _token(900));
            final wrong = (await _change([wrongToken], const FavoriteWriteAction.add(2))).items.single;
            expect(wrong.issue, FavoriteWriteIssue.galleryUnavailable);
            expect(site.forms, hasLength(1));
          }));

  test(
      'popup edits distinguish an empty note from a missing favorite',
      () => _exercise((site) async {
            final gallery = _gallery(1);
            final edit = FavoriteWriteAction.editPopup(original: const FavoritePopupValue(3, ''), target: const FavoritePopupValue(3, 'new note'));
            expect((await _change([gallery], edit)).items.single.issue, FavoriteWriteIssue.stateChanged);
            expect(site.value(gallery), isNull);

            site.put(gallery, 3, '');
            final add = FavoriteWriteAction.editPopup(original: const FavoritePopupValue(null, ''), target: const FavoritePopupValue(4, ''));
            expect((await _change([gallery], add)).items.single.issue, FavoriteWriteIssue.stateChanged);
            expect(site.value(gallery), (category: 3, note: ''));
            expect(site.activity, ['GET 1', 'GET 1']);
          }));

  test(
      'missing and contradictory forms cannot turn an unknown note into an empty one',
      () => _exercise((site) async {
            final a = _gallery(1);
            final b = _gallery(2);
            final c = _gallery(3);
            final d = _gallery(4);
            site.put(a, 1, _note);
            site.put(b, 1, _note);
            site.put(c, 1, _note);
            site.put(d, 1, _note);
            site.onRead = (visit, _) => switch (visit.gid) {
                  1 => site.form(visit, omitNote: true),
                  2 => site.form(visit, noChecked: true),
                  3 => site.form(visit, action: '?gid=999&amp;act=addfav'),
                  4 => '<p>You have reached the maximum number of favorites.</p>${site.form(visit)}',
                  _ => null,
                };
            final result = await _change([a, b, c, d, _gallery(5)], const FavoriteWriteAction.move(7));
            expect(result.items.map((item) => item.issue), [
              FavoriteWriteIssue.unrecognizedResponse,
              FavoriteWriteIssue.unrecognizedResponse,
              FavoriteWriteIssue.unrecognizedResponse,
              FavoriteWriteIssue.quotaExceeded,
              FavoriteWriteIssue.quotaExceeded,
            ]);
            expect(result.items.last.status, FavoriteWriteStatus.notSubmitted);
            expect(site.activity, ['GET 1', 'GET 2', 'GET 3', 'GET 4']);
            expect(site.value(a), (category: 1, note: _note));
            expect(site.logger.reported, isEmpty);
          }));

  for (final bounce in [false, true]) {
    test(
        'stops on ${bounce ? 'login redirect' : 'HTTP 200 login HTML'} without submitting or following it',
        () => _exercise((site) async {
              final a = _gallery(1);
              site.onRead = (_, response) {
                if (!bounce) {
                  return _loginHtml;
                }
                response
                  ..statusCode = 302
                  ..headers.set(HttpHeaders.locationHeader, 'https://$_eh/bounce_login.php?b=ds');
                return '';
              };
              final result = await _change([a, _gallery(2)], const FavoriteWriteAction.add(1));
              expect(result.items.map((item) => item.status), [FavoriteWriteStatus.rejected, FavoriteWriteStatus.notSubmitted]);
              expect(result.items.map((item) => item.issue), [FavoriteWriteIssue.authenticationRequired, FavoriteWriteIssue.authenticationRequired]);
              expect(site.activity, ['GET 1']);
              expect(site.otherRequests, isEmpty);
              expect(site.value(a), isNull);
            }));
  }

  test(
      'losing authentication at POST stops the batch and applies no counts or badges',
      () => _exercise((site) async {
            final a = _gallery(1);
            await favoriteSetting.fetchDataFromEH();
            final events = <FavoriteGalleryChange>[];
            final subscription = _service.changes.listen(events.add);
            addTearDown(subscription.cancel);
            site.beforeCommit = (_, response) {
              response.write(_loginHtml);
              return true;
            };
            final result = await _change([a, _gallery(2)], const FavoriteWriteAction.add(1));
            expect(result.items.map((item) => item.status), [FavoriteWriteStatus.unknown, FavoriteWriteStatus.notSubmitted]);
            expect(result.items.map((item) => item.issue), [FavoriteWriteIssue.authenticationRequired, FavoriteWriteIssue.authenticationRequired]);
            expect(site.activity, ['GET 1', 'POST 1']);
            expect(site.value(a), isNull);
            expect(favoriteSetting.favoriteCounts[1], 0);
            expect(events, isEmpty);
          }));

  test(
      'an HTTP authentication challenge never sends a second POST',
      () => _exercise((site) async {
            final a = _gallery(1);
            site.beforeCommit = (_, response) {
              response
                ..statusCode = 401
                ..headers.set(HttpHeaders.wwwAuthenticateHeader, 'Basic realm="fixture"');
              return true;
            };
            final result = await _change([a, _gallery(2)], const FavoriteWriteAction.add(4));
            expect(result.items.map((item) => item.issue), everyElement(FavoriteWriteIssue.authenticationRequired));
            expect(site.activity, ['GET 1', 'POST 1']);
            expect(site.value(a), isNull);
          }));

  test(
      'a permission warning with a complete popup still prevents a write',
      () => _exercise((site) async {
            final a = _gallery(1);
            site.put(a, 0, _note);
            site.onRead = (visit, _) => '<p>You do not have permission to modify favorites.</p>' + site.form(visit);
            final result = await _change([a, _gallery(2)], const FavoriteWriteAction.move(4));
            expect(result.items.map((item) => item.issue), everyElement(FavoriteWriteIssue.accessDenied));
            expect(result.items.map((item) => item.status), [FavoriteWriteStatus.rejected, FavoriteWriteStatus.notSubmitted]);
            expect(site.activity, ['GET 1']);
            expect(site.value(a), (category: 0, note: _note));
          }));

  test(
      '429 with Retry-After stops the batch and allows a later read-only verification',
      () => _exercise((site) async {
            final a = _gallery(1);
            await favoriteSetting.fetchDataFromEH();
            site.beforeCommit = (_, response) {
              response
                ..statusCode = 429
                ..headers.set(HttpHeaders.retryAfterHeader, '2');
              return true;
            };
            final beginning = DateTime.now();
            final result = await _change([a, _gallery(2)], const FavoriteWriteAction.add(1));
            expect(result.items.map((item) => item.status), [FavoriteWriteStatus.unknown, FavoriteWriteStatus.notSubmitted]);
            expect(result.items.map((item) => item.issue), [FavoriteWriteIssue.rateLimited, FavoriteWriteIssue.rateLimited]);
            expect(result.retryAfter!.isAfter(beginning.add(const Duration(seconds: 1))), isTrue);
            final cooldown = await _change([_gallery(3)], const FavoriteWriteAction.add(1));
            expect(cooldown.items.single.issue, FavoriteWriteIssue.rateLimited);
            expect(site.activity, ['GET 1', 'POST 1']);
            expect(favoriteSetting.favoriteCounts[1], 0);
            final delay = result.retryAfter!.difference(DateTime.now());
            if (delay > Duration.zero) {
              await Future<void>.delayed(delay + const Duration(milliseconds: 40));
            }
            final reread = await _service.verify(result.items.first);
            expect(reread.status, FavoriteWriteStatus.unknown);
            expect(reread.issue, FavoriteWriteIssue.stateChanged);
            expect(reread.canVerify, isFalse);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1']);
            expect(site.value(a), isNull);
          }));

  test(
      'a completed 429 blocks attempts after reopening until an explicit read can resume',
      () => _exercise((site) async {
            final a = _gallery(1);
            site.put(a, 2, _note);
            final retryAfter = HttpDate.format(DateTime.now().add(const Duration(seconds: 5)));
            final deadline = HttpDate.parse(retryAfter);
            site.beforeCommit = (_, response) {
              response
                ..statusCode = 429
                ..headers.set(HttpHeaders.retryAfterHeader, retryAfter);
              return true;
            };
            const action = FavoriteWriteAction.move(4);
            final first = await _change([a], action);
            expect(first.items.single.status, FavoriteWriteStatus.unknown);
            expect(first.retryAfter, deadline);
            expect(site.activity, ['GET 1', 'POST 1']);
            site.beforeCommit = null;

            await appDb.close();
            await _openFavoriteClient();
            expect(DateTime.now().isBefore(deadline), isTrue);
            final blocked = await _change([a], action);
            expect(site.activity, ['GET 1', 'POST 1']);
            expect(site.statsReads, 0);
            expect(blocked.items.single.issue, FavoriteWriteIssue.rateLimited);
            expect(blocked.retryAfter, deadline);

            await Future<void>.delayed(deadline.difference(DateTime.now()) + const Duration(milliseconds: 40));
            await favoriteSetting.fetchDataFromEH();
            expect(site.statsReads, 0);
            expect(site.activity, ['GET 1', 'POST 1']);
            expect((await _service.readPopup(_service.currentSession!, a)).note, _note);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1']);
            expect(site.value(a), (category: 2, note: _note));
            expect(await RanklistCooldownStore(appDb, ConfigEnum.favoriteCooldown).read(), isNull);
            expect(site.otherRequests, isEmpty);
          }));

  test(
      'cancelling while a 429 body is still open leaves the header deadline for the next client',
      () => _exercise((site) async {
            final retryAfter = HttpDate.format(DateTime.now().add(const Duration(minutes: 1)));
            final deadline = HttpDate.parse(retryAfter);
            final releaseBody = Completer<void>();
            site.onRead = (_, response) async {
              response
                ..statusCode = 429
                ..bufferOutput = false
                ..headers.set(HttpHeaders.retryAfterHeader, retryAfter)
                ..write('Partial fixture response');
              await response.flush();
              await releaseBody.future;
              return '';
            };
            final token = CancelToken();
            final read = expectLater(
              _service.readPopup(_service.currentSession!, _gallery(1), cancelToken: token),
              throwsA(isA<FavoriteRequestFailure>().having((error) => error.issue, 'issue', FavoriteWriteIssue.cancelled)),
            );
            final observer = AppDb();
            try {
              final store = RanklistCooldownStore(observer, ConfigEnum.favoriteCooldown);
              final elapsed = Stopwatch()..start();
              DateTime? saved;
              while ((saved = await store.read()) == null && elapsed.elapsed < const Duration(seconds: 3)) {
                await Future<void>.delayed(const Duration(milliseconds: 5));
              }
              expect(saved, deadline);
              token.cancel();
              await read;
              expect(releaseBody.isCompleted, isFalse);

              await appDb.close();
              await _openFavoriteClient();
              final blocked = await _change([_gallery(2)], const FavoriteWriteAction.add(4));
              expect(blocked.items.single.issue, FavoriteWriteIssue.rateLimited);
              expect(blocked.retryAfter, deadline);
              expect(site.activity, ['GET 1']);
              expect(site.statsReads, 0);
            } finally {
              token.cancel();
              releaseBody.complete();
              await observer.close();
            }
          }));

  test(
      'favorites, ranklist and metadata have independent cooldowns outside cloud sync',
      () => _exercise((site) async {
            final now = HttpDate.parse(HttpDate.format(DateTime.now()));
            final favoriteDeadline = now.add(const Duration(minutes: 1));
            final ranklistDeadline = now.add(const Duration(minutes: 2));
            final metadataDeadline = now.add(const Duration(minutes: 3));
            site.onRead = (_, response) {
              response
                ..statusCode = 429
                ..headers.set(HttpHeaders.retryAfterHeader, HttpDate.format(favoriteDeadline));
              return '';
            };
            final result = await _change([_gallery(1)], const FavoriteWriteAction.add(4));
            expect(result.retryAfter, favoriteDeadline);
            site.otherRetryAfter.addAll({
              '/toplist.php': HttpDate.format(ranklistDeadline),
              '/api.php': HttpDate.format(metadataDeadline),
            });
            await expectLater(
              ehRequest.requestRanklistPage(ranklistType: RanklistType.day, pageNo: 0, parser: (_, __) => ''),
              throwsA(isA<SiteRequestCooldown>().having((error) => error.until, 'deadline', ranklistDeadline)),
            );
            await expectLater(
              ehRequest.requestGalleryMetadata(gid: 1, token: _token(1), parser: (_, __) => ''),
              throwsA(isA<SiteRequestCooldown>().having((error) => error.until, 'deadline', metadataDeadline)),
            );
            expect(site.otherRequests, ['/toplist.php', '/api.php']);

            final oldIsolate = isolateService;
            isolateService = _InlineConfigIsolate();
            addTearDown(() => isolateService = oldIsolate);
            const type = CloudConfigTypeEnum.readIndexRecord;
            expect(await cloudConfigService.getLocalConfig(type), isNull);
            final progress = LocalConfig(configKey: ConfigEnum.readIndexRecord, subConfigKey: 'fixture', value: '1', utime: now.toIso8601String());
            final unrelated = LocalConfig(configKey: ConfigEnum.favoriteCooldown, subConfigKey: '', value: '0', utime: now.toIso8601String());
            await cloudConfigService.importConfig(CloudConfig(
              id: 1,
              shareCode: 'fixture',
              identificationCode: 'fixture',
              type: type,
              version: '1.0.0',
              config: jsonEncode([progress, unrelated]),
              ctime: now,
            ));
            final exported = await cloudConfigService.getLocalConfig(type);
            expect(
              (jsonDecode(exported!.config) as List).single,
              allOf(
                containsPair('configKey', progress.configKey.key),
                containsPair('subConfigKey', progress.subConfigKey),
                containsPair('value', progress.value),
              ),
            );

            await appDb.close();
            await _openFavoriteClient();
            expect(ehRequest.ranklistCooldownUntil, ranklistDeadline);
            expect(ehRequest.activeGalleryMetadataCooldownUntil, metadataDeadline);
            final reopened = await _change([_gallery(2)], const FavoriteWriteAction.add(4));
            expect(reopened.retryAfter, favoriteDeadline);
            expect(reopened.items.single.issue, FavoriteWriteIssue.rateLimited);
            expect(site.activity, ['GET 1']);
            expect(site.otherRequests, ['/toplist.php', '/api.php']);
            expect(site.statsReads, 0);
          }));

  test(
      'a 200 site ban stops at the first popup and supplies the site deadline',
      () => _exercise((site) async {
            site.onRead = (_, __) => '<p>Your IP address is temporarily banned.<br>Please try again in 40 seconds.</p>';
            final beginning = DateTime.now();
            final result = await _change([_gallery(1), _gallery(2)], const FavoriteWriteAction.setCategory(4));
            expect(result.items.map((item) => item.status), [FavoriteWriteStatus.rejected, FavoriteWriteStatus.notSubmitted]);
            expect(result.items.map((item) => item.issue), [FavoriteWriteIssue.rateLimited, FavoriteWriteIssue.rateLimited]);
            expect(result.retryAfter!.isAfter(beginning.add(const Duration(seconds: 39))), isTrue);
            expect(site.activity, ['GET 1']);
          }));

  test(
      'a committed POST with a lost receipt is read back once with its complete old note',
      () => _exercise((site) async {
            final a = _gallery(1);
            site.put(a, 2, _note);
            await favoriteSetting.fetchDataFromEH();
            site.afterCommit = (_, response) async {
              final socket = await response.detachSocket(writeHeaders: false);
              socket.destroy();
              return true;
            };
            final item = (await _change([a], const FavoriteWriteAction.move(5))).items.single;
            expect(item.status, FavoriteWriteStatus.applied);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1']);
            expect(site.value(a), (category: 5, note: _note));
            expect(site.forms.single['favnote'], _note);
            expect(favoriteSetting.favoriteCounts[2], 0);
            expect(favoriteSetting.favoriteCounts[5], 1);
            expect(site.logger.reported, isEmpty);
          }));

  test(
      'does not follow a mutation redirect or assume a native success script is a receipt',
      () => _exercise((site) async {
            final a = _gallery(1);
            site.beforeCommit = (_, response) {
              response
                ..statusCode = 307
                ..headers.set(HttpHeaders.locationHeader, 'https://$_ex/gallerypopups.php?gid=1&t=${a.token}&act=addfav');
              return true;
            };
            final item = (await _change([a, _gallery(2)], const FavoriteWriteAction.add(1))).items.first;
            expect(item.status, FavoriteWriteStatus.unknown);
            expect(item.issue, FavoriteWriteIssue.stateChanged);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1']);
            expect(site.visits.map((visit) => visit.origin), everyElement(_eh));
            expect(site.value(a), isNull);
          }));

  test(
      'a concurrent note edit keeps the original write unknown even in the intended folder',
      () => _exercise((site) async {
            final a = _gallery(1);
            site.put(a, 1, _note);
            await favoriteSetting.fetchDataFromEH();
            final cached = await _seedCache('${a.url}?p=0&hc=1', 'detail');
            site.afterCommit = (_, __) {
              site.put(a, 4, 'edit in another client');
              return false;
            };
            final result = await _change([a, _gallery(2)], const FavoriteWriteAction.move(4));
            final attempted = result.items.first;
            expect(attempted.status, FavoriteWriteStatus.unknown);
            expect(attempted.issue, FavoriteWriteIssue.stateChanged);
            expect(attempted.canVerify, isTrue);
            expect(result.items.last.status, FavoriteWriteStatus.notSubmitted);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1']);
            expect(favoriteSetting.favoriteCounts[1], 1);
            expect(favoriteSetting.favoriteCounts[4], 0);
            expect(await DioCacheDao.selectByCacheKey(cached), isNotNull);
            expect((await _change([a], const FavoriteWriteAction.move(4))).items.single.issue, FavoriteWriteIssue.needsVerification);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1']);
            final verification = await _service.verify(attempted);
            expect(verification.status, FavoriteWriteStatus.unknown);
            expect(verification.canVerify, isFalse);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1', 'GET 1']);
            expect(site.value(a), (category: 4, note: 'edit in another client'));
            expect(site.forms, hasLength(1));
          }));

  test(
      'explicit verification after a fresh stats snapshot does not count a success twice',
      () => _exercise((site) async {
            final a = _gallery(1);
            await favoriteSetting.fetchDataFromEH();
            site.onRead = (visit, _) => site.forms.isEmpty ? null : site.form(visit, omitNote: true);
            final item = (await _change([a], const FavoriteWriteAction.add(4))).items.single;
            expect(item.status, FavoriteWriteStatus.unknown);
            expect(favoriteSetting.favoriteCounts[4], 0);
            await favoriteSetting.fetchDataFromEH();
            expect(favoriteSetting.favoriteCounts[4], 1);
            site.onRead = null;
            expect((await _service.verify(item)).status, FavoriteWriteStatus.applied);
            expect((await _service.verify(item)).status, FavoriteWriteStatus.applied);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1', 'GET 1']);
            expect(site.statsReads, 3);
            expect(favoriteSetting.favoriteCounts[4], 1);
          }));

  test(
      'queued actions in separate callers read the preceding committed state',
      () => _exercise((site) async {
            final a = _gallery(1);
            site.put(a, 1, _note);
            await favoriteSetting.fetchDataFromEH();
            final first = _change([a], const FavoriteWriteAction.move(4));
            final second = _change([a], const FavoriteWriteAction.move(6));
            expect((await first).items.single.status, FavoriteWriteStatus.applied);
            expect((await second).items.single.status, FavoriteWriteStatus.applied);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1', 'GET 1', 'POST 1', 'GET 1']);
            expect(site.forms.map((form) => form['favnote']), [_note, _note]);
            expect(site.value(a), (category: 6, note: _note));
            expect(favoriteSetting.favoriteCounts, [0, 0, 0, 0, 0, 0, 1, 0, 0, 0]);
          }));

  test(
      'cancelling queued work leaves it unsent and still verifies a submitted item',
      () => _exercise((site) async {
            final held = Completer<void>();
            final release = Completer<void>();
            site.afterCommit = (visit, _) async {
              if (visit.gid == 1) {
                held.complete();
                await release.future;
              }
              return false;
            };
            final activeToken = CancelToken();
            final queuedToken = CancelToken();
            final active = _change([_gallery(1), _gallery(2)], const FavoriteWriteAction.add(4), cancelToken: activeToken);
            await held.future;
            final queued = _change([_gallery(3)], const FavoriteWriteAction.add(4), cancelToken: queuedToken);
            queuedToken.cancel();
            activeToken.cancel();
            release.complete();
            expect((await active).items.map((item) => item.status), [FavoriteWriteStatus.applied, FavoriteWriteStatus.notSubmitted]);
            expect((await queued).items.single.issue, FavoriteWriteIssue.cancelled);
            expect(site.activity, ['GET 1', 'POST 1', 'GET 1']);
            expect(site.value(_gallery(1)), (category: 4, note: ''));
          }));

  test(
      'invalidating the selection while a POST socket is opening prevents any write',
      () => _exercise((site) async {
            final held = Completer<void>();
            final release = Completer<void>();
            site.beforeOpen = (method) async {
              if (method == 'POST') {
                held.complete();
                await release.future;
              }
            };
            var sameSelection = true;
            final change = _service.change(
              [_gallery(1), _gallery(2)],
              session: _service.currentSession,
              action: const FavoriteWriteAction.add(4),
              canStart: () => sameSelection,
            );
            await held.future;
            sameSelection = false;
            release.complete();
            final result = await change;
            expect(result.items.map((item) => item.issue), [FavoriteWriteIssue.cancelled, FavoriteWriteIssue.cancelled]);
            expect(site.activity, ['GET 1']);
          }));

  test(
      'site changes reject a queued selection and keep equal IDs on EH and EX distinct',
      () => _exercise((site) async {
            final a = _gallery(1);
            final ex = _gallery(1, isEH: false);
            site.put(a, 0, 'EH note');
            site.put(ex, 2, 'EX note');
            final oldSession = _service.currentSession;
            final held = Completer<void>();
            final release = Completer<void>();
            site.onRead = (visit, _) async {
              if (visit.origin == _eh) {
                held.complete();
                await release.future;
              }
              return null;
            };
            final old = _change([a, _gallery(2)], const FavoriteWriteAction.move(8));
            await held.future;
            ehSetting.site.value = 'EX';
            release.complete();
            final cleared = await old;
            expect(cleared.items.map((item) => item.issue), everyElement(FavoriteWriteIssue.sessionChanged));
            final current = await _change([a, ex], const FavoriteWriteAction.move(8));
            expect(current.items.first.issue, FavoriteWriteIssue.sourceMismatch);
            expect(current.items.last.status, FavoriteWriteStatus.applied);
            expect(_service.currentSession, isNot(oldSession));
            expect(site.activity, ['GET 1', 'GET 1', 'POST 1', 'GET 1']);
            expect(site.visits.map((visit) => visit.origin), [_eh, _ex, _ex, _ex]);
            expect(site.value(a), (category: 0, note: 'EH note'));
            expect(site.value(ex), (category: 8, note: 'EX note'));
          }));

  test(
      'logout and account switch discard a late old receipt and its response cookies',
      () => _exercise((site) async {
            final a = _gallery(1);
            final b = _gallery(2);
            site.put(b, 4, 'second account', account: _second);
            await favoriteSetting.fetchDataFromEH();
            final held = Completer<void>();
            final release = Completer<void>();
            site.afterCommit = (_, response) async {
              held.complete();
              await release.future;
              response.cookies.add(Cookie('ipb_member_id', '$_first'));
              return false;
            };
            final events = <FavoriteGalleryChange>[];
            final subscription = _service.changes.listen(events.add);
            addTearDown(subscription.cancel);
            final old = _change([a, b], const FavoriteWriteAction.add(4));
            await held.future;
            final logout = ehRequest.removeAllCookies();
            expect(_service.currentSession, isNull);
            expect(favoriteSetting.favoriteCounts, everyElement(-1));
            await logout;
            final guest = _change([b], const FavoriteWriteAction.add(4));
            await _signIn(_second);
            release.complete();
            final result = await old;
            expect(result.items.map((item) => item.status), [FavoriteWriteStatus.unknown, FavoriteWriteStatus.notSubmitted]);
            expect(result.items.map((item) => item.issue), everyElement(FavoriteWriteIssue.sessionChanged));
            expect(result.items.first.canVerify, isFalse);
            expect((await guest).items.single.issue, FavoriteWriteIssue.authenticationRequired);
            await favoriteSetting.fetchDataFromEH();
            expect(favoriteSetting.favoriteCounts[4], 1);
            expect(site.activity, ['GET 1', 'POST 1']);
            expect(site.value(a), (category: 4, note: ''));
            expect(site.value(a, account: _second), isNull);
            expect(site.value(b, account: _second), (category: 4, note: 'second account'));
            expect(ehRequest.cookies.firstWhere((cookie) => cookie.name == 'ipb_member_id').value, '$_second');
            expect(events, isEmpty);
          }));
}

FavoriteWriteService get _service => ehRequest.favoriteWrites;

Future<FavoriteWriteResult> _change(List<GalleryUrl> galleries, FavoriteWriteAction action, {CancelToken? cancelToken}) =>
    _service.change(galleries, session: _service.currentSession, action: action, cancelToken: cancelToken);

Future<void> _signIn(int account) async {
  final hash = 'synthetic-session-$account';
  await ehRequest.storeEHCookies([Cookie('ipb_member_id', '$account'), Cookie('ipb_pass_hash', hash), Cookie('igneous', 'synthetic-ex-$account')]);
  userSetting.ipbPassHash.value = hash;
  userSetting.ipbMemberId.value = account;
}

Future<String> _seedCache(String url, String response) async {
  final key = CacheOptions.defaultCacheKeyBuilder(RequestOptions(extra: {EHCacheManager.realUriExtraKey: url}));
  await DioCacheDao.insertCache(DioCacheData(
    cacheKey: key,
    url: url,
    content: utf8.encode(response),
    headers: utf8.encode('{}'),
    expireDate: DateTime.now().add(const Duration(minutes: 2)),
  ));
  return key;
}

Future<void> _openFavoriteClient() async {
  appDb = AppDb();
  userSetting = UserSetting();
  favoriteSetting = FavoriteSetting();
  ehSetting = EHSetting();
  networkSetting = NetworkSetting()..proxyType.value = JProxyType.direct;
  ehRequest = EHRequest();
  await ehRequest.doInitBean();
  await _signIn(_first);
  await favoriteSetting.doInitBean();
}

Future<void> _exercise(Future<void> Function(_FavoriteSite) exercise) async {
  final root = await Directory.systemTemp.createTemp('jhentai-favorite-write-');
  final oldDatabase = appDb;
  final oldWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
  final oldPlatform = debugDefaultTargetPlatformOverride;
  final oldProxy = SystemNetworkProxyPlatform.instance;
  final oldOverrides = HttpOverrides.current;
  final oldRequest = ehRequest;
  final oldPaths = pathService;
  final oldUsers = userSetting;
  final oldSite = ehSetting;
  final oldFavorite = favoriteSetting;
  final oldNetwork = networkSetting;
  final oldLog = log;
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final site = _FavoriteSite();
  final overrides = _LoopbackOverrides(server.port, site);
  server.listen(site.serve);

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  SystemNetworkProxyPlatform.instance = _NoProxy();
  pathService = PathService()
    ..appDocDir = root
    ..tempDir = root;
  log = site.logger;
  try {
    await HttpOverrides.runWithHttpOverrides(() async {
      await _openFavoriteClient();
      await exercise(site);
      await _change([], const FavoriteWriteAction.add(0));
    }, overrides);
  } finally {
    overrides.close();
    await server.close(force: true);
    await appDb.close();
    log = oldLog;
    networkSetting = oldNetwork;
    ehSetting = oldSite;
    favoriteSetting = oldFavorite;
    userSetting = oldUsers;
    ehRequest = oldRequest;
    pathService = oldPaths;
    HttpOverrides.global = oldOverrides;
    SystemNetworkProxyPlatform.instance = oldProxy;
    debugDefaultTargetPlatformOverride = oldPlatform;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = oldWarning;
    appDb = oldDatabase;
    await root.delete(recursive: true);
  }
}

class _FavoriteSite {
  final logger = _QuietLog();
  final _entries = <(String, int, int), _Value>{};
  final visits = <_Visit>[];
  final otherRequests = <String>[];
  final otherRetryAfter = <String, String>{};
  final forms = <Map<String, String>>[];
  int statsReads = 0;
  _Read? onRead;
  _Write? beforeCommit;
  _Write? afterCommit;
  Future<void> Function(String method)? beforeOpen;

  List<String> get activity => visits.map((visit) => '${visit.method} ${visit.gid}').toList();

  void clearActivity() {
    visits.clear();
    forms.clear();
  }

  void put(GalleryUrl gallery, int category, String note, {int account = _first}) {
    _entries[(gallery.isEH ? _eh : _ex, account, gallery.gid)] = (category: category, note: note);
  }

  _Value? value(GalleryUrl gallery, {int account = _first}) => _entries[(gallery.isEH ? _eh : _ex, account, gallery.gid)];

  List<int> counts(String origin, int account) {
    final groups = List.filled(10, 0);
    for (final entry in _entries.entries) {
      if (entry.key.$1 == origin && entry.key.$2 == account) {
        groups[entry.value.category]++;
      }
    }
    return groups;
  }

  Future<void> serve(HttpRequest request) async {
    final response = request.response;
    response.headers.contentType = ContentType.html;
    var detached = false;
    try {
      final path = request.uri.path;
      if (path != '/favorites.php' && path != '/gallerypopups.php') {
        otherRequests.add(path);
        final retryAfter = otherRetryAfter[path];
        if (retryAfter == null) {
          response.statusCode = 404;
        } else {
          response
            ..statusCode = 429
            ..headers.set(HttpHeaders.retryAfterHeader, retryAfter);
        }
        return;
      }
      final origin = request.headers.value('x-fixture-origin')!;
      final account = int.tryParse(request.cookies.where((cookie) => cookie.name == 'ipb_member_id').firstOrNull?.value ?? '');
      final hash = request.cookies.where((cookie) => cookie.name == 'ipb_pass_hash').firstOrNull?.value;
      if (account == null || hash != 'synthetic-session-$account') {
        response.statusCode = 401;
        return;
      }
      expect(request.headers.value(HttpHeaders.cacheControlHeader), 'no-cache, no-store');
      if (path == '/favorites.php') {
        statsReads++;
        final countsByGroup = counts(origin, account);
        response.write('<div class="nosel">${[
          for (var i = 0; i < countsByGroup.length; i++) '<div class="fp"><div>${countsByGroup[i]}</div><div>Fixture $i</div></div>',
          '<div class="fp"><div>0</div><div>Show All Favorites</div></div>'
        ].join()}</div>');
        return;
      }
      final gid = int.parse(request.uri.queryParameters['gid']!);
      final visit = (method: request.method, gid: gid, origin: origin, account: account);
      visits.add(visit);
      expect(request.uri.queryParameters['act'], 'addfav');
      if (request.uri.queryParameters['t'] != _token(gid)) {
        response.statusCode = 404;
        return;
      }
      if (request.method == 'GET') {
        response.write(await onRead?.call(visit, response) ?? form(visit));
        return;
      }
      expect(request.method, 'POST');
      expect(request.headers.contentType?.mimeType, Headers.formUrlEncodedContentType);
      final posted = Uri.splitQueryString(await utf8.decoder.bind(request).join());
      forms.add(posted);
      expect(posted.keys, unorderedEquals(['favcat', 'favnote', 'apply', 'update']));
      if (await beforeCommit?.call(visit, response) == true) {
        return;
      }
      final key = (origin, account, gid);
      if (posted['favcat'] == 'favdel') {
        _entries.remove(key);
      } else {
        _entries[key] = (category: int.parse(posted['favcat']!), note: posted['favnote']!);
      }
      detached = await afterCommit?.call(visit, response) == true;
      if (!detached) {
        response.write('<script>if(window.opener.document.getElementById("favoritelink")){} window.close();</script>');
      }
    } finally {
      if (!detached) {
        try {
          await response.close();
        } on SocketException {
          // The client can cancel a read while it is held by the fixture.
        }
      }
    }
  }

  String form(_Visit visit, {bool omitNote = false, bool noChecked = false, String? action}) => favoritePopupHtml(
        _gallery(visit.gid, isEH: visit.origin == _eh),
        _entries[(visit.origin, visit.account, visit.gid)],
        omitNote: omitNote,
        noChecked: noChecked,
        action: action,
      );
}

class _NoProxy extends SystemNetworkProxyPlatform {
  @override
  Future<bool> getProxyEnable() async => false;
}

class _InlineConfigIsolate extends IsolateService {
  @override
  Future<dynamic> jsonDecodeAsync(String string) async => jsonDecode(string);

  @override
  Future<String> jsonEncodeAsync(Object object) async => jsonEncode(object);
}

class _LoopbackOverrides extends HttpOverrides {
  _LoopbackOverrides(this.port, this.site);

  final int port;
  final _FavoriteSite site;
  final _clients = <HttpClient>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final native = createProxyHttpClient()..findProxy = (_) => 'DIRECT';
    _clients.add(native);
    return _LoopbackClient(native, port, site);
  }

  void close() {
    for (final client in _clients) {
      client.close(force: true);
    }
  }
}

class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.native, this.port, this.site);

  final HttpClient native;
  final int port;
  final _FavoriteSite site;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    expect(url.host, anyOf(_eh, _ex, 'api.e-hentai.org'));
    await site.beforeOpen?.call(method);
    final request = await native.openUrl(method, Uri.http('127.0.0.1:$port', url.path, url.queryParameters));
    request.headers.set('x-fixture-origin', url.host);
    return request;
  }

  @override
  Duration? get connectionTimeout => native.connectionTimeout;

  @override
  set connectionTimeout(Duration? timeout) => native.connectionTimeout = timeout;

  @override
  set idleTimeout(Duration timeout) => native.idleTimeout = timeout;

  @override
  void close({bool force = false}) => native.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _QuietLog extends LogService {
  final reported = <Object?>[];

  @override
  void trace(Object msg, [bool withStack = false]) {}

  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) => reported.add(error ?? msg);

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => reported.add(error ?? msg);

  @override
  Future<void> uploadError(dynamic throwable, {dynamic stackTrace, Map<String, dynamic>? extraInfos}) async {
    reported.addAll([throwable, extraInfos]);
  }
}
