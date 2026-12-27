import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../model/gallery_url.dart';
import '../network/eh_request.dart';
import '../setting/user_setting.dart';

MacGalleryLinks macGalleryLinks = MacGalleryLinks();

// Capture the account at open time, including for an unmounted tab or a
// tab being transferred to another navigator. Public EH books need no login.
class MacDetailAccount {
  final _member = userSetting.ipbMemberId.value;
  final _revision = ehRequest.favoriteSessionRevision.value;
  final _cookies = ehRequest.ranklistAccountRevision.value;

  bool get isCurrent =>
      _member == userSetting.ipbMemberId.value && _revision == ehRequest.favoriteSessionRevision.value && _cookies == ehRequest.ranklistAccountRevision.value;

  bool get matchesLogin => isCurrent && userSetting.hasLoggedIn() && ehRequest.matchesCurrentAccount;
}

/// Keep the same account check when accepting, navigating, and loading a
/// deferred tab. The session revision also changes on logout and re-login.
class MacGalleryRequest {
  MacGalleryRequest(this.gallery);

  final GalleryUrl gallery;
  final _account = MacDetailAccount();

  bool get allowed => gallery.isEH || _account.matchesLogin;
}

/// A process-scoped inbox survives a cold lock screen and replacement homes.
/// Only canonical addresses cross into navigation. No URL is saved or logged.
class MacGalleryLinks extends ChangeNotifier {
  static const channel = MethodChannel('jhentai/gallery_links');
  static const capacity = 8;
  static final _envelope = RegExp(r"^jhentai://open\?url=((?:[a-zA-Z0-9_.!~*'()-]|%[a-fA-F0-9]{2})+)$");
  static final _invalid = RegExp(r'[\x00-\x20\x7f\\]|%(?![a-fA-F0-9]{2})');
  final _pending = <String, MacGalleryRequest>{};

  bool _denied = false;
  bool get hasPending => _denied || _pending.isNotEmpty;
  bool get hasBooks => _pending.isNotEmpty;

  static GalleryUrl? parseAddress(String address) {
    if (address.length > 4096 || _invalid.hasMatch(address)) {
      return null;
    }
    final gallery = GalleryUrl.tryParseAddress(address);
    if (gallery == null) {
      return null;
    }
    // Uri.parse normalizes dot segments, encoded host characters and default
    // ports. Require the original location to match before dropping ? and #.
    final location = address.split(RegExp('[?#]')).first;
    return location == gallery.url || '$location/' == gallery.url ? gallery : null;
  }

  static GalleryUrl? parseLink(String link) {
    if (link.length > 4096) {
      return null;
    }
    final match = _envelope.firstMatch(link);
    if (match == null) {
      return null;
    }
    try {
      return parseAddress(Uri.decodeComponent(match[1]!));
    } on FormatException {
      return null;
    }
  }

  Future<void> start() async {
    channel.setMethodCallHandler((call) async {
      if (call.method != 'open') {
        throw MissingPluginException();
      }
      final links = call.arguments;
      if (links is! List) {
        return false;
      }
      bool accepted = false;
      for (final link in links.whereType<String>()) {
        final gallery = parseLink(link);
        if (gallery != null) {
          accepted = _enqueue(gallery) || accepted;
        }
      }
      if (accepted || _denied) {
        notifyListeners();
      }
      return accepted;
    });
    try {
      await channel.invokeMethod<void>('ready');
    } on PlatformException {
      // A missing native listener must not prevent startup or command-line use.
    } on MissingPluginException {
      // Older runners do not have this channel.
    }
  }

  void enqueue(GalleryUrl gallery) {
    _enqueue(gallery);
    notifyListeners();
  }

  bool _enqueue(GalleryUrl gallery) {
    final request = MacGalleryRequest(gallery);
    if (!request.allowed) {
      _denied = true;
      return false;
    }
    _pending.remove(gallery.url);
    _pending[gallery.url] = request;
    if (_pending.length > capacity) {
      _pending.remove(_pending.keys.first);
    }
    return true;
  }

  void deliver({required bool Function(MacGalleryRequest) open, required VoidCallback loginRequired}) {
    bool denied = _denied;
    _denied = false;
    for (final request in _pending.values.toList()) {
      if (!request.allowed) {
        denied = true;
      } else if (!open(request)) {
        continue;
      }
      _pending.remove(request.gallery.url);
    }
    if (denied) {
      loginRequired();
    }
  }

  @override
  void dispose() {
    channel.setMethodCallHandler(null);
    _pending.clear();
    super.dispose();
  }
}
