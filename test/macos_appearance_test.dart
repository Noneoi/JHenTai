import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/windows_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('macOS window startup keeps the native title bar and system background', () async {
    const window = MethodChannel('window_manager');
    const screen = MethodChannel('screen_retriever');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final originalConfig = localConfigService;
    final focused = Completer<void>();
    final backgroundChanges = <Object?>[];
    Object? titleBarStyle;

    addTearDown(() {
      localConfigService = originalConfig;
      messenger.setMockMethodCallHandler(window, null);
      messenger.setMockMethodCallHandler(screen, null);
    });
    localConfigService = _EmptyWindowConfig();
    messenger.setMockMethodCallHandler(window, (call) async {
      switch (call.method) {
        case 'isFullScreen':
        case 'isMaximized':
        case 'isMinimized':
          return false;
        case 'getBounds':
          return {'x': 0.0, 'y': 0.0, 'width': 800.0, 'height': 600.0};
        case 'setBackgroundColor':
          backgroundChanges.add(call.arguments);
        case 'setTitleBarStyle':
          titleBarStyle = call.arguments;
        case 'focus':
          focused.complete();
      }
      return null;
    });
    messenger.setMockMethodCallHandler(screen, (call) async {
      switch (call.method) {
        case 'getPrimaryDisplay':
          return {
            'id': 1,
            'size': {'width': 1280.0, 'height': 800.0},
          };
        case 'getAllDisplays':
          return {'displays': []};
        case 'getCursorScreenPoint':
          return {'x': 0.0, 'y': 0.0};
      }
      throw MissingPluginException(call.method);
    });

    await WindowService().doInitBean();
    await focused.future;

    expect(titleBarStyle, containsPair('titleBarStyle', 'normal'));
    expect(titleBarStyle, containsPair('windowButtonVisibility', true));
    expect(backgroundChanges, isEmpty);
  }, skip: !Platform.isMacOS);

  test('macOS icon artwork keeps transparent margins at each catalog size', () async {
    const directory = 'macos/Runner/Assets.xcassets/AppIcon.appiconset';
    final catalog = jsonDecode(await File('$directory/Contents.json').readAsString());
    final files = (catalog['images'] as List).map((entry) => entry['filename'] as String).toSet();
    expect(files, isNotEmpty);
    for (final file in files) {
      final codec = await ui.instantiateImageCodec(await File('$directory/$file').readAsBytes());
      final image = (await codec.getNextFrame()).image;
      try {
        final size = image.width;
        expect(image.height, size, reason: file);
        final pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        int alpha(int x, int y) => pixels.getUint8((y * size + x) * 4 + 3);
        List<int> edges(int inset) {
          final middle = size ~/ 2;
          final end = size - 1 - inset;
          return [alpha(inset, middle), alpha(end, middle), alpha(middle, inset), alpha(middle, end)];
        }

        // Sample the straight edges on either side of the artwork's roughly 10% inset.
        expect(edges((size * 0.06).floor()), everyElement(lessThan(128)), reason: file);
        expect(edges((size * 0.15).round()), everyElement(greaterThanOrEqualTo(128)), reason: file);
      } finally {
        image.dispose();
        codec.dispose();
      }
    }
  });
}

class _EmptyWindowConfig extends LocalConfigService {
  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = LocalConfigService.defaultSubConfigKey}) async => null;
}
