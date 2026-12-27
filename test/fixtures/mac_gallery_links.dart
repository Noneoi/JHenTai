import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/service/mac_gallery_links.dart';

import 'linked_gallery_pages.dart';

String systemGalleryLink(int gid, {bool ex = false}) {
  final gallery = GalleryUrl(isEH: !ex, gid: gid, token: galleryToken);
  return 'jhentai://open?url=${Uri.encodeComponent(gallery.url)}';
}

Future<bool> sendGalleryLinks(Object? links) async {
  const codec = StandardMethodCodec();
  final reply = await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
    MacGalleryLinks.channel.name,
    codec.encodeMethodCall(MethodCall('open', links)),
    null,
  );
  return codec.decodeEnvelope(reply!) as bool;
}

Future<void> installGalleryLinks() async {
  final previous = macGalleryLinks;
  macGalleryLinks = MacGalleryLinks();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  messenger.setMockMethodCallHandler(MacGalleryLinks.channel, (call) async {
    calls.add(call.method);
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(MacGalleryLinks.channel, null);
    macGalleryLinks.dispose();
    macGalleryLinks = previous;
  });
  await macGalleryLinks.start();
  expect(calls, ['ready']);
}
