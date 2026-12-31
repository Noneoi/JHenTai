part of 'eh_request.dart';

extension RefreshImageAccess on EHRequest {
  Future<void> saveRefreshedAccess(List<Cookie> incoming, SessionGuard current, void Function() accepted) {
    if (identical(this, _application) && _pages != null) {
      return _cookieManager.saveResponse(incoming, current, accepted);
    }
    final pending = storeEHCookies(incoming);
    accepted();
    return pending;
  }
}

/// This failure has already been handled against the original page snapshot.
/// A download must not later delete a replacement response by URL.
final class ImagePageParseException extends EHParseException {
  ImagePageParseException(EHParseException e)
      : super(type: e.type, message: e.message, shouldPauseAllDownloadTasks: e.shouldPauseAllDownloadTasks);
}

/// One startup observation, bound to the application client and database.
/// This object never retains a copy of the restored account or cookies.
final class _ImagePageSession {
  _ImagePageSession(this.client, this.db, this._scope, this._canClaim)
      : _owner = client.imagePageSession,
        configs = localConfigService,
        user = userSetting,
        site = ehSetting;

  final EHRequest client;
  final AppDb db;
  final LocalConfigService configs;
  final UserSetting user;
  final EHSetting site;
  Object _owner;
  final bool _canClaim;
  ImagePageScope _scope;
  Future<ImagePageLease?>? _pending;
  bool _retired = false;
  bool _lost = false;
  bool _changingCookies = false;
  final _writers = <String, Object>{};
  static const guarded = '@jh.ownedImagePage@';

  static bool canonical(String href) {
    final page = GalleryImagePageUrl.fromHref(href);
    return page != null && page.isEH && page.gid > 0 && page.pageNo > 0 && page.url == href;
  }

  // Both production parsers operate on the same HTML. A link must match
  // the address before it may seed the reader's cache. Each consumer still
  // parses and validates the response itself, including on hits.
  static bool _cacheable(String href, Object? parsed) {
    if (parsed is GalleryImage) {
      return parsed.url.isNotEmpty;
    }
    if (parsed is! ({GalleryUrl gallery, int? pageNo, String? imageHash})) {
      return false;
    }
    final page = GalleryImagePageUrl.fromHref(href)!;
    return parsed.gallery.isEH && parsed.gallery.gid == page.gid &&
        (parsed.pageNo != null || parsed.imageHash != null) &&
        (parsed.pageNo == null || parsed.pageNo == page.pageNo) &&
        (parsed.imageHash == null || GalleryImagePageUrl.tokenFromHash(parsed.imageHash) == page.imageToken);
  }

  static Future<_ImagePageSession?> restore(EHRequest client) async {
    final db = appDb;
    final manager = client._cookieManager;
    final eligible = db.compatibleImagePages && userSetting.configurationLoaded && ehSetting.configurationLoaded &&
        localConfigService.usesDatabase(db) && localConfigService.identityReady;
    // Losing the optional startup observation must never disable account
    // protection. A fallback snapshot is for comparing writes only.
    Future<ImagePageScope?> observe() => ImagePageScope.observe(db, onCookies: (value) => manager.cookies.addAll(EHCookieManager.decode(value)));
    final start = eligible ? await observe() : null;
    final guard = start ?? await observe();
    if (guard == null) {
      await manager.initCookies();
    }
    if (!identical(client, ehRequest) || !identical(db, appDb)) {
      return null;
    }
    final pages = _ImagePageSession(client, db, guard ?? ImagePageScope.fresh(db), start != null);
    client._cookieManager.commitResponse = pages._commitResponse;
    pages.configs.preservePagePreferences = pages._savePreference;
    return pages;
  }

  bool get active => !_retired && identical(client, ehRequest) && identical(db, appDb) &&
      identical(configs, localConfigService) && identical(user, userSetting) && identical(site, ehSetting);

  void retire() {
    _retired = true;
    configs.preservePagePreferences = null;
    _writers.clear();
  }

  Future<void> _savePreference(ConfigEnum key, Map<String, Object?> changes, void Function() apply) {
    final owner = client.imagePageSession;
    bool current() => active && owner == client.imagePageSession;
    // Capture the owner at the tap, before joining either queue. Keep the
    // original order of edits to one row even while a first claim is pending.
    return configs.withConfigEdit(key, () async {
      if (configs.pendingCookieEdits case final edits?) {
        await edits;
      }
      if (!current()) {
        throw PreferenceSaveFailure.sessionChanged;
      }
      _select(owner);
      final scope = _scope;
      final pending = _pending;
      final lease = pending == null ? null : await pending;
      bool valid() => current() && identical(scope, _scope) && !_lost && !scope.displaced;
      if (!valid()) {
        throw PreferenceSaveFailure.sessionChanged;
      }
      final bool saved;
      try {
        final match = lease != null || (_canClaim && scope.hasObservation) ? _matches : _sameLogin;
        // Read expected values after the previous local edit has published.
        final expected = <String, Object?>{
          if (changes.containsKey('userName')) 'userName': user.userName.value,
          if (changes.containsKey('avatarImgUrl')) 'avatarImgUrl': user.avatarImgUrl.value,
          if (changes.containsKey('nickName')) 'nickName': user.nickName.value,
          if (changes.containsKey('defaultFavoriteIndex')) 'defaultFavoriteIndex': user.defaultFavoriteIndex.value,
          if (changes.containsKey('defaultTagSetNo')) 'defaultTagSetNo': user.defaultTagSetNo.value,
          if (changes.containsKey('redirect2Eh')) 'redirect2Eh': site.redirect2Eh.value,
        };
        saved = await scope.savePreference(key.key, changes, expected, (raw, account, settings) =>
            valid() && match(raw, account, settings), lease);
      } catch (_) {
        throw valid() ? PreferenceSaveFailure.storage : PreferenceSaveFailure.sessionChanged;
      }
      if (!saved || !valid()) {
        throw PreferenceSaveFailure.sessionChanged;
      }
      apply();
    });
  }

  // Only an actual local generation change can start a new partition.
  // It never grants permission to inherit a partition created elsewhere.
  void _select(Object owner) {
    if (_owner == owner) {
      return;
    }
    _owner = owner;
    _scope = ImagePageScope.fresh(db);
    _pending = null;
    _lost = false;
    _writers.clear();
  }

  bool _sameValues(String? raw, String? account, String? settings, {bool login = false, bool cleanup = false}) {
    if (!active || !user.configurationLoaded || !site.configurationLoaded) {
      return false;
    }
    final stored = EHCookieManager.decode(raw);
    final jar = client._cookieManager.cookies;
    // During login the two built-in flags may have been supplied at
    // the end of a pasted jar. Compare exactly what the jar persists.
    // A page claim still requires the complete restored wire sequence.
    final actual = login ? EHCookieManager.persistentCookies(jar).toList() : jar;
    final expected = login ? stored : [Cookie('nw', '1'), Cookie('datatags', '1'), ...stored];
    if (expected.length != actual.length) {
      return false;
    }
    for (var i = 0; i < expected.length; i++) {
      if (expected[i].name != actual[i].name || expected[i].value != actual[i].value) {
        return false;
      }
    }
    final profile = account == null ? null : jsonDecode(account) as Map;
    if (profile != null && (!profile.containsKey('ipbMemberId') || !profile.containsKey('ipbPassHash'))) {
      return false;
    }
    final selected = settings == null ? 'EH' : (jsonDecode(settings) as Map)['site'];
    final id = profile?['ipbMemberId'] as int?;
    final hash = profile?['ipbPassHash'] as String?;
    // Only for live writes without a ticket. A saved EX selection cannot
    // masquerade as an implicit login after a different client changed sites.
    final transientEx = login && selected == 'EH' && site.loginSelectedEx && (client.matchesCurrentAccount || cleanup && user.hasLoggedIn());
    return (selected == site.site.value || transientEx) && id == user.ipbMemberId.value && hash == user.ipbPassHash.value;
  }

  bool _sameLogin(String? raw, String? account, String? settings) => _sameValues(raw, account, settings, login: true);

  // A server can rotate or invalidate the active jar. The original user
  // row and the new jar must still each match the local copy. This check
  // only permits clearing the login or returning to EH, never a page claim.
  bool _canCleanUp(String? raw, String? account, String? settings) =>
      _sameValues(raw, account, settings, login: true, cleanup: true);

  bool _matches(String? raw, String? account, String? settings) {
    return _sameValues(raw, account, settings) && _eligible();
  }

  bool _eligible() {
    if (site.site.value != 'EH') {
      return false;
    }
    final cookies = client._cookieManager.cookies;
    if (user.ipbMemberId.value == null) {
      return user.ipbPassHash.value == null && cookies.length == 2;
    }
    final seen = <String>{};
    for (final cookie in cookies) {
      if (!seen.add(cookie.name) || cookie.value.isEmpty || cookie.maxAge != null && cookie.maxAge! <= 0 ||
          cookie.expires?.isBefore(DateTime.now()) == true || cookie.name == 'igneous' && cookie.value == 'mystery') {
        return false;
      }
    }
    return client.matchesCurrentAccount && cookies.singleWhere((c) => c.name == 'ipb_member_id').value == user.ipbMemberId.value.toString();
  }

  Future<ImagePageLease?> acquire(Object owner) async {
    // No transaction is held here. Join a pending commit before choosing
    // the page owner, including a routine refresh from a concurrent page.
    if (configs.pendingCookieEdits case final edits?) {
      await edits;
    }
    if (!active || owner != client.imagePageSession) {
      throw client._sessionChanged();
    }
    _select(owner);
    final start = _scope;
    if (!_canClaim) {
      if (!await start.matchesCurrent(_sameLogin)) {
        throw client._sessionChanged();
      }
      return null;
    }
    // A follower can resume while an edit *behind* this claim is waiting.
    // Only the first reader needs an empty queue to reserve its position.
    final ready = _pending == null ? configs.identityReady : configs.identityWritesSettled;
    if (!_lost && !ready) {
      return null;
    }
    // Claim once at the head of the same queue as site settings, login
    // and passive responses. A later edit cannot enter its transaction
    // until the claim has completed, even if it arrived during the read.
    final lease = await (_pending ??= configs.withConfigEdit(ConfigEnum.ehCookie, () {
      return start.claim((raw, account, settings) {
        if (!active || client.imagePageSession != owner || !configs.identityWritesSettled) {
          return false;
        }
        if (!_sameValues(raw, account, settings)) {
          if (start.hasObservation || !_sameLogin(raw, account, settings)) {
            _displace();
          }
          return false;
        }
        return _eligible();
      });
    }));
    if (!active || !identical(start, _scope) || owner != client.imagePageSession) {
      throw client._sessionChanged();
    }
    if (lease != null && !configs.identityWritesSettled) {
      return null;
    }
    if (start.displaced || _lost) {
      _displace();
      if (!await start.matchesCurrent(_matches)) {
        throw client._sessionChanged();
      }
      return null;
    }
    return lease;
  }

  void _displace() {
    if (!_lost) {
      client._imagePageCache = null;
      _lost = true;
    }
  }

  // Called only for an actual change, inside the existing cookie edit queue.
  // Keep the candidate private until the original connection commits.
  Future<bool> _commitResponse(String value, SessionGuard current, bool refreshKey, void Function() publish) async {
    if (!active || !current()) {
      return false;
    }
    final owner = client.imagePageSession;
    _select(owner);
    final scope = _scope;
    final lease = await _pending;
    bool sameOwner() => active && !_lost && !scope.displaced && identical(scope, _scope) && owner == client.imagePageSession;
    bool valid() => current() && sameOwner();
    if (!valid()) {
      return false;
    }
    // Only an isolated sk rotation for an already verified member is
    // cache-neutral. Never grant a page to an anonymous jar with extra keys.
    final retain = refreshKey && _canClaim && (lease != null || scope.hasObservation) && user.hasLoggedIn() && _eligible();
    _changingCookies = !refreshKey;
    try {
      final saved = await scope.replaceCookies(value, retain ? _matches : _sameLogin, valid, lease: lease, retain: retain);
      if (!saved || !sameOwner()) {
        return false;
      }
      if (!retain) {
        _scope = ImagePageScope.fresh(db);
        _pending = null;
        _writers.clear();
      }
      publish();
      return true;
    } finally {
      _changingCookies = false;
    }
  }

  Future<T> load<T>(ImagePageLease lease, String href, HtmlParser<T> parser, Object owner, CancelToken? token,
      String? reloadKey, bool useCache, ImagePageRead read) async {
    final scope = _scope;
    bool current() => active && !_lost && !_changingCookies && client.imagePageSession == owner;
    void check() {
      if (token?.cancelError case final cancelled?) {
        throw cancelled;
      }
      if (!current()) {
        throw client._sessionChanged();
      }
    }

    void checkLease(bool? owned) {
      check();
      if (!identical(scope, _scope)) {
        throw client._sessionChanged();
      }
      if (owned == null) {
        log.warning('Could not verify the current image page lease');
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'parseURLFailed'.tr, shouldPauseAllDownloadTasks: false);
      }
      if (!owned) {
        _displace();
        throw client._sessionChanged();
      }
    }

    // A guest's first sk can retire a partition without changing the
    // reading account. A fresh lookup must not adopt another process's
    // partition or use the value parsed from the revoked row.
    Future<T> refetch() async {
      check();
      final fresh = _scope;
      if (read.cleared || fresh.displaced ||
          !await fresh.matchesCurrent(_sameLogin, requireObservation: true)) {
        throw client._sessionChanged();
      }
      check();
      if (read.cleared || !identical(fresh, _scope) || fresh.displaced) {
        throw client._sessionChanged();
      }
      // Only a cache hit can reach this branch. Bypass reads once so that
      // an additional response change cannot recursively retry the page.
      return client.requestImagePage(href, parser: parser, cancelToken: token, useCacheIfAvailable: false);
    }

    final key = '${DioCacheDao.imagePagePrefix}${CacheOptions.defaultCacheKeyBuilder(RequestOptions(extra: {
      EHCacheManager.realUriExtraKey: href,
      EHCacheManager.detailSessionKey: lease.salt,
    }))}';
    final options = CacheOptions(policy: CachePolicy.disable, ignoreParams: true, expire: networkSetting.pageCacheMaxAge.value);
    check();
    try {
      DioCacheSnapshot? entry;
      if (useCache && reloadKey == null) {
        try {
          final found = await DioCacheDao.readOwned(lease, key);
          if (!identical(scope, _scope)) {
            return refetch();
          }
          checkLease(found != null);
          entry = found!.entry;
        } on EHSiteException {
          rethrow;
        } on DioException {
          rethrow;
        } catch (e) {
          log.warning('Image page cache lookup failed: ${e.runtimeType}');
          checkLease(await lease.checkOwnership());
        }
      } else {
        checkLease(await lease.checkOwnership());
      }
      if (entry != null && entry.data.url == href && !read.cleared) {
        Response? hit;
        if (!entry.data.expired()) {
          try {
            hit = entry.data.toResponse(RequestOptions(path: href));
          } catch (e) {
            log.warning('Image page cache decode failed: ${e.runtimeType}');
          }
        }
        if (hit != null && !(token is OnlineReaderToken && OnlineReaderLimits.warning(hit.data) != null)) {
          final T parsed;
          try {
            client._emitEHExceptionIfFailed(hit);
            parsed = await client._parseResponse(hit, parser);
          } catch (_) {
            check();
            await _discard(lease, entry);
            rethrow;
          }
          check();
          if (!identical(scope, _scope)) {
            return refetch();
          }
          if (read.cleared) {
            throw client._sessionChanged();
          }
          var renewed = false;
          try {
            renewed = await DioCacheDao.renew(entry, DateTime.now().add(options.expire), lease: lease) == 1;
          } catch (e) {
            log.warning('Image page renewal failed: ${e.runtimeType}');
          }
          bool? owned = renewed;
          var present = renewed;
          if (!renewed) {
            try {
              final row = await DioCacheDao.confirmOwned(lease, entry);
              owned = row != null;
              present = row?.present == true;
            } catch (_) {
              owned = null;
            }
          }
          if (!identical(scope, _scope)) {
            return refetch();
          }
          checkLease(owned);
          if (!present || read.cleared) {
            throw client._sessionChanged();
          }
          return parsed;
        }
        await _discard(lease, entry);
        check();
      }

      // Only the newest fetch may publish. A clear also supersedes an
      // admitted writer. Keep the original lifetime across parsing.
      final writer = Object();
      if (!read.cleared) {
        _writers[key] = writer;
      }
      bool publish() => _writers[key] == writer && !read.cleared;
      try {
        final request = options.toOptions();
        request.extra!.addAll({
          guarded: true,
          EHCacheManager.imagePageGuardKey: current,
          EHCookieManager.sessionGuardKey: current,
          RanklistHttpAdapter.externalDetailGuardExtraKey: current,
        });
        final response = await client._getWithErrorHandler(href,
            options: request, cancelToken: token ?? CancelToken(), queryParameters: {if (reloadKey != null) 'nl': reloadKey});
        check();
        DioCacheData? data;
        if (publish() && response.redirects.isEmpty && response.requestOptions.extra[EHCacheManager.realUriExtraKey] == href &&
            EHCacheManager.allowedStatusCodes.contains(response.statusCode)) {
          try {
            data = CacheResponse.fromResponse(response, options).copyWith(cacheKey: key);
          } catch (e) {
            log.warning('Image page serialization failed: ${e.runtimeType}');
          }
        }
        final result = await client._parseResponse(response, parser);
        check();
        if (!identical(scope, _scope)) {
          // A non-account cookie can end cache eligibility (for example
          // sk on a guest). Deliver only this live response after checking
          // the current jar. Never write or renew the old partition.
          final fresh = _scope;
          if (!await fresh.matchesCurrent(_sameLogin) || !identical(fresh, _scope)) {
            throw client._sessionChanged();
          }
        } else if (data != null && publish() && _cacheable(href, result)) {
          final page = data;
          try {
            await db.transaction(() async {
              check();
              if (!publish()) {
                return;
              }
              checkLease(await DioCacheDao.saveOwned(lease, page));
              if (!publish()) {
                throw const _Superseded();
              }
            });
          } on _Superseded {
            // The transaction rolled back, without evicting a newer page.
          } on EHSiteException {
            rethrow;
          } on DioException {
            rethrow;
          } catch (e) {
            log.warning('Image page publication failed: ${e.runtimeType}');
          }
        } else {
          checkLease(await lease.checkOwnership());
        }
        check();
        return result;
      } finally {
        if (_writers[key] == writer) {
          _writers.remove(key);
        }
      }
    } on EHParseException catch (e, stack) {
      check();
      Error.throwWithStackTrace(ImagePageParseException(e), stack);
    } catch (_) {
      check();
      rethrow;
    }
  }

  Future<void> _discard(ImagePageLease lease, DioCacheSnapshot entry) async {
    try {
      await DioCacheDao.deleteOwned(lease, entry);
    } catch (e) {
      log.warning('Image page cleanup failed: ${e.runtimeType}');
    }
  }
}

class _Superseded implements Exception {
  const _Superseded();
}
