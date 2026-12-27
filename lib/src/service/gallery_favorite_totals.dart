import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';

import '../model/gallery_detail.dart';
import '../model/gallery_url.dart';
import '../network/eh_cache_manager.dart';
import '../setting/network_setting.dart';

typedef GalleryFavoriteTotal = ({int count, DateTime fetchedAt});

/// Only detail pages actually opened by the reader enter the card index.
/// An unrelated download or a thumbnail lookup can parse the same HTML.
class GalleryFavoriteTotals extends ChangeNotifier {
  static const capacity = 512;
  final _sources = Expando<PageLifetime>();
  final _entries = <String, ({int? count, PageLifetime lifetime})>{};
  Timer? _timer;
  Worker? _ageChanges;
  DateTime? _clearedAt;

  void identify(GalleryDetail detail, String requestedUrl, PageLifetime lifetime) {
    if (detail.galleryUrl.url == requestedUrl) {
      _sources[detail] = lifetime;
    }
  }

  void opened(GalleryDetail detail) {
    final lifetime = _sources[detail];
    _sources[detail] = null;
    if (lifetime == null || (_clearedAt != null && !lifetime.fetchedAt.isAfter(_clearedAt!))) {
      return;
    }
    final key = detail.galleryUrl.url;
    final previous = _entries[key];
    if (previous != null && !lifetime.fetchedAt.isAfter(previous.lifetime.fetchedAt)) {
      return;
    }
    final now = DateTime.now();
    if (lifetime.fetchedAt.isAfter(now) || !_expires(lifetime).isAfter(now)) {
      return;
    }
    _store(key, detail.favoriteCount, lifetime);
  }

  void _store(String key, int? count, PageLifetime lifetime) {
    // Keep newer unknown results too, so an older cached variant cannot
    // restore a value that the current detail no longer reports.
    final previous = _entries.remove(key);
    _entries[key] = (count: count, lifetime: lifetime);
    final evicted = _entries.length > capacity ? _entries.remove(_entries.keys.first) : null;
    _scheduleExpiry();
    if (count != null || previous?.count != null || evicted?.count != null) {
      notifyListeners();
    }
  }

  GalleryFavoriteTotal? lookup(String url) {
    final entry = _entries[url];
    if (entry == null || entry.count == null) {
      return null;
    }
    final now = DateTime.now();
    if (entry.lifetime.fetchedAt.isAfter(now) || !_expires(entry.lifetime).isAfter(now)) {
      return null;
    }
    return (count: entry.count!, fetchedAt: entry.lifetime.fetchedAt);
  }

  DateTime _expires(PageLifetime lifetime) {
    final limit = lifetime.fetchedAt.add(networkSetting.pageCacheMaxAge.value);
    return limit.isBefore(lifetime.expiresAt) ? limit : lifetime.expiresAt;
  }

  void invalidate(String url) {
    final address = GalleryUrl.tryParseAddress(url);
    if (address == null || (Uri.parse(url).queryParameters['p'] ?? '0') != '0') {
      return;
    }
    // A cache hit may already be parsing in another isolate. Hold its
    // invalidation in the same bounded index until that sample would expire.
    final now = DateTime.now();
    _store(address.url, null, (fetchedAt: now, expiresAt: now.add(networkSetting.pageCacheMaxAge.value)));
  }

  void clear() {
    _clearedAt = DateTime.now();
    _timer?.cancel();
    _entries.clear();
    notifyListeners();
  }

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first) {
      _ageChanges = ever(networkSetting.pageCacheMaxAge, (_) => _expire());
      _scheduleExpiry();
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _ageChanges?.dispose();
      _timer?.cancel();
    }
  }

  @override
  void dispose() {
    _ageChanges?.dispose();
    _timer?.cancel();
    super.dispose();
  }

  // A single deadline for all mounted cards. Scrolling only reads the map.
  void _scheduleExpiry() {
    _timer?.cancel();
    if (!hasListeners || _entries.isEmpty) {
      return;
    }
    final next = _entries.values.map((entry) => _expires(entry.lifetime)).reduce((a, b) => a.isBefore(b) ? a : b);
    _timer = Timer(next.difference(DateTime.now()), _expire);
  }

  void _expire() {
    final now = DateTime.now();
    _entries.removeWhere((_, entry) => !_expires(entry.lifetime).isAfter(now));
    _scheduleExpiry();
    notifyListeners();
  }
}
