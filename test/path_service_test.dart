import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Paths paths;
  late PathService service;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('path-service-');
    final previous = PathProviderPlatform.instance;
    paths = _Paths(root.path);
    PathProviderPlatform.instance = paths;
    service = PathService();
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });
  });

  test('optional failures keep usable paths and clear stale results on retry', () async {
    paths.support = p.join(paths.root, 'support');
    await service.doInitBean();
    expect(service.tempDir.path, paths.root);
    expect(service.appDocDir, isNull);
    expect(service.externalStorageDir, isNull);
    expect(service.getVisibleDir().path, paths.support);

    paths.support = null;
    paths.documents = p.join(paths.root, 'documents');
    await service.doInitBean();
    expect(service.appSupportDir, isNull);
    expect(service.getVisibleDir().path, paths.documents);

    paths.documents = null;
    await service.doInitBean();
    expect(service.getVisibleDir().path, paths.downloads);
  });

  test('unavailable persistent storage does not redirect data or logs to the cache', () async {
    final previousLog = log;
    final previousService = pathService;
    addTearDown(() {
      log = previousLog;
      pathService = previousService;
    });
    log = LogService();
    pathService = service;
    paths.downloads = null;
    await service.initBean();
    await pumpEventQueue();
    expect(service.getVisibleDir, throwsA(isA<MissingPlatformDirectoryException>()));
    expect(log.logDirPath, isNull);
    expect(Directory(paths.root).listSync(), isEmpty);
  });

  test('missing required temporary directory still reports the provider failure', () async {
    paths.hasTemporary = false;
    await expectLater(service.doInitBean(), throwsA(isA<MissingPlatformDirectoryException>()));
  });
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root) : downloads = p.join(root, 'downloads');

  final String root;
  bool hasTemporary = true;
  String? support;
  String? documents;
  String? downloads;

  @override
  Future<String?> getTemporaryPath() async => hasTemporary ? root : null;

  @override
  Future<String?> getApplicationDocumentsPath() async => documents;

  @override
  Future<String?> getApplicationSupportPath() async => support ?? (throw const FileSystemException('Unavailable'));

  @override
  Future<String?> getExternalStoragePath() async => throw UnsupportedError('external storage');

  @override
  Future<String?> getDownloadsPath() async => downloads;
}
