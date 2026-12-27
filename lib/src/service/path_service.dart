import 'dart:io';

import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';

import 'jh_service.dart';

PathService pathService = PathService();

class PathService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  /// visible for all
  late Directory tempDir;

  /// visible on ios&windows&macos
  Directory? appDocDir;

  /// visible on windows
  Directory? appSupportDir;

  /// visible on android
  Directory? externalStorageDir;

  Directory? systemDownloadDir;

  @override
  List<JHLifeCircleBean> get initDependencies => [];

  @override
  Future<void> doInitBean() async {
    await Future.wait([
      getTemporaryDirectory().then((value) => tempDir = value),
      _optional(getApplicationDocumentsDirectory()).then((value) => appDocDir = value),
      _optional(getApplicationSupportDirectory()).then((value) => appSupportDir = value),
      _optional(getExternalStorageDirectory()).then((value) => externalStorageDir = value),
      _optional(getDownloadsDirectory()).then((value) => systemDownloadDir = value),
    ]);
  }

  // A provider can omit an optional directory or reject the lookup on this platform.
  static Future<Directory?> _optional(Future<Directory?> lookup) async {
    try {
      return await lookup;
    } on UnsupportedError {
      return null;
    } on Exception {
      return null;
    }
  }

  @override
  Future<void> doAfterBeanReady() async {}

  Directory getVisibleDir() {
    if (Platform.isAndroid && externalStorageDir != null) {
      return externalStorageDir!;
    }
    if ((GetPlatform.isWindows || GetPlatform.isLinux) && appSupportDir != null) {
      return appSupportDir!;
    }
    return appDocDir ?? appSupportDir ?? systemDownloadDir ?? (throw MissingPlatformDirectoryException('No persistent app directory available'));
  }
}
