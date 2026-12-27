import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/loading_state.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/download_search/download_search_logic.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/tag_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DownloadSearchLogic search;
  late TagQueries reads;
  late GalleryDownloadInfo row;
  late _TagFile file;
  late TagTranslationService library;

  setUp(() async {
    reads = useTestTagLibrary();
    final previousRequest = ehRequest;
    final previousGalleries = galleryDownloadService;
    final previousArchives = archiveDownloadService;
    final root = await Directory.systemTemp.createTemp('download-search-tags-');
    addTearDown(() async {
      ehRequest = previousRequest;
      galleryDownloadService = previousGalleries;
      archiveDownloadService = previousArchives;
      await root.delete(recursive: true);
    });
    file = _TagFile();
    ehRequest = file;
    library = tagTranslationService
      ..savePath = '${root.path}/library.json'
      ..timeStamp.value = 'old';
    await localConfigService.write(configKey: ConfigEnum.tagTranslationServiceTimestamp, value: 'old');
    await appDb.into(appDb.tag).insert(const TagData(namespace: 'artist', key: 'ink', translatedNamespace: '作者', tagName: '旧云'));
    row = GalleryDownloadInfo(
      gid: 1,
      token: '1234567890',
      title: 'Fixture',
      category: 'Non-H',
      pageCount: 1,
      galleryUrl: 'https://example.invalid/g/1/1234567890/',
      thumbnailsCountPerPage: 20,
      cancelToken: CancelToken(),
      downloadProgress: GalleryDownloadProgress(curCount: 1, totalCount: 1, downloadStatus: DownloadStatus.downloaded),
      imageHrefs: [null],
      priority: 1,
      sortOrder: 1,
      group: 'fixture',
      downloadOriginalImage: false,
      tags: 'artist:ink,artist:ink',
      tagRefreshTime: null,
      publishTime: '',
      insertTime: '',
      onSpeedUpdate: () {},
    );
    galleryDownloadService = GalleryDownloadService()..galleryDownloadInfos[1] = row;
    archiveDownloadService = ArchiveDownloadService();
    search = DownloadSearchLogic();
    addTearDown(search.onDelete);
    await search.onInit();
  });

  test('an installed replacement invalidates the first batch, preserving Chinese hits from the new version only', () async {
    row.tags += ',group:ink';
    reads.onTagRead = () async {
      reads.onTagRead = null;
      await library.fetchDataFromGithub();
    };
    await search.search('云');
    expect(library.timeStamp.value, 'new');
    expect(search.loadingState, LoadingState.success);
    expect(search.state.galleries.single.tags.map((tag) => tag.tagName), ['新云', '新云', null]);
    expect(reads.arguments, [
      ['artist', 'ink'],
      ['artist', 'ink'],
      ['group', 'ink'],
    ]);
    await search.search('旧云');
    expect(search.state.galleries, isEmpty);
    expect(reads.arguments, hasLength(5));
  });

  test('two changed versions stop at retryable error and a stable retry can succeed', () async {
    reads.onTagRead = () async {
      library.timeStamp.value = 'version-${reads.arguments.length}';
    };
    await search.search('云');
    expect(reads.arguments, hasLength(2));
    expect(search.loadingState, LoadingState.error);
    expect(search.state.galleries, isEmpty);
    reads.onTagRead = null;
    await search.search('云');
    expect(search.state.galleries.single.gid, 1);
    expect(reads.arguments, hasLength(3));
  });

  test('no source keys and real misses finish normally without a speculative retry', () async {
    row.tags = ',broken,';
    await search.search('Fixture');
    expect(search.state.galleries.single.tags, isEmpty);
    expect(reads.arguments, isEmpty);
    row.tags = 'artist:missing';
    await search.search('云');
    expect(search.loadingState, LoadingState.success);
    expect(search.state.galleries, isEmpty);
    expect(reads.arguments, hasLength(1));
    await search.search('artist:missing');
    expect(search.state.galleries.single.tags.single.key, 'missing');
    expect(reads.arguments, hasLength(2));
  });

  test('disabling translation during the first batch preserves raw matches without extra reads', () async {
    reads.onTagRead = () async {
      preferenceSetting.enableTagZHTranslation.value = false;
      library.timeStamp.value = 'changed';
    };
    await search.search('artist:ink');
    expect(search.state.galleries.single.tags.first.tagName, isNull);
    await search.search('云');
    expect(search.state.galleries, isEmpty);
    expect(search.loadingState, LoadingState.success);
    expect(reads.arguments, hasLength(1));
  });

  test('a newer query supersedes a delayed retry', () async {
    final started = Completer<void>();
    final resume = Completer<void>();
    reads.onTagRead = () async {
      if (reads.arguments.length == 1) {
        library.timeStamp.value = 'changed';
      } else if (reads.arguments.length == 2) {
        started.complete();
        await resume.future;
      }
    };
    final pending = search.search('absent');
    try {
      await started.future.timeout(const Duration(seconds: 3));
      await search.search('云');
    } finally {
      resume.complete();
      await pending;
    }
    expect(search.state.galleries.single.gid, 1);
    expect(reads.arguments, hasLength(3));
  });

  test('changing source tags on both reads cannot schedule a third attempt', () async {
    final second = Completer<void>();
    reads.onTagRead = () async {
      row.tags = 'artist:new-${reads.arguments.length}';
      if (reads.arguments.length == 2) {
        second.complete();
      }
    };
    await search.search('Fixture');
    await second.future.timeout(const Duration(seconds: 3));
    await Future<void>.delayed(Duration.zero);
    expect(search.loadingState, LoadingState.error);
    expect(reads.arguments, hasLength(2));
    reads.onTagRead = null;
    await search.search('Fixture');
    expect(search.state.galleries.single.tags.single.key, 'new-2');
  });

  test('only the latest input looks up keys after the installation commits', () async {
    final config = _PausedConfig();
    localConfigService = config;
    final installing = library.fetchDataFromGithub();
    await config.started.future.timeout(const Duration(seconds: 3));
    final old = search.search('旧云');
    final latest = search.search('新云');
    config.resume.complete();
    await Future.wait([old, latest, installing]).timeout(const Duration(seconds: 3));
    expect(reads.arguments, hasLength(1));
    expect(search.state.galleries.single.tags.first.tagName, '新云');
  });

  test('a failed install cannot block raw matches after the user switches off translations', () async {
    final config = _PausedConfig();
    localConfigService = config;
    final installing = library.fetchDataFromGithub();
    await config.started.future.timeout(const Duration(seconds: 3));
    final pending = search.search('artist:ink');
    preferenceSetting.enableTagZHTranslation.value = false;
    config.resume.completeError(StateError('synthetic config write failure'));
    await Future.wait([pending, installing]).timeout(const Duration(seconds: 3));
    expect(search.loadingState, LoadingState.success);
    expect(search.state.galleries.single.tags.first.tagName, isNull);
    expect(reads.arguments, isEmpty);
  });

  for (final close in [false, true]) {
    test('a changed dictionary cannot restart a ${close ? "closed" : "cleared"} search', () async {
      reads.onTagRead = () async {
        library.timeStamp.value = 'changed';
        if (close) {
          search.onDelete();
        } else {
          search.handleTapClearButton();
        }
      };
      await search.search('云');
      expect(reads.arguments, hasLength(1));
      expect(search.state.galleries, isEmpty);
      expect(search.isClosed, close);
    });
  }

  test('a malformed download leaves the prior library usable and settings can retry', () async {
    file.malformed = true;
    await library.fetchDataFromGithub();
    expect(library.loadingState.value, LoadingState.error);
    expect(library.timeStamp.value, 'old');
    await search.search('旧云');
    expect(search.state.galleries.single.gid, 1);
    file.malformed = false;
    await library.fetchDataFromGithub();
    expect(library.loadingState.value, LoadingState.success);
    await search.search('新云');
    expect(search.state.galleries.single.gid, 1);
  });

  for (final fail in [false, true]) {
    test('a search waits for the local install and settles after ${fail ? "rollback" : "commit"}', () async {
      final config = _PausedConfig();
      localConfigService = config;
      final installing = library.fetchDataFromGithub();
      await config.started.future.timeout(const Duration(seconds: 3));
      final pending = search.search('云');
      expect(search.loadingState, LoadingState.loading);
      expect(reads.arguments, isEmpty);
      if (fail) {
        config.resume.completeError(StateError('synthetic config write failure'));
      } else {
        config.resume.complete();
      }
      await Future.wait([pending, installing]).timeout(const Duration(seconds: 3));
      expect(library.timeStamp.value, fail ? 'old' : 'new');
      expect(await config.read(configKey: ConfigEnum.tagTranslationServiceTimestamp), library.timeStamp.value);
      expect(library.loadingState.value, fail ? LoadingState.error : LoadingState.success);
      if (fail) {
        expect(search.loadingState, LoadingState.error);
        expect(reads.arguments, isEmpty);
        await search.search('云');
      }
      expect(search.loadingState, LoadingState.success);
      expect(search.state.galleries.single.tags.first.tagName, fail ? '旧云' : '新云');
      expect(reads.arguments, hasLength(1));
      if (fail) {
        localConfigService = LocalConfigService(appDb);
        await library.fetchDataFromGithub();
        expect(library.loadingState.value, LoadingState.success);
        await search.search('新云');
        expect(search.state.galleries.single.gid, 1);
      }
    });
  }
}

class _PausedConfig extends LocalConfigService {
  final started = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async {
    if (configKey == ConfigEnum.tagTranslationServiceTimestamp) {
      started.complete();
      await resume.future;
    }
    return super.write(configKey: configKey, subConfigKey: subConfigKey, value: value);
  }
}

class _TagFile extends EHRequest {
  bool malformed = false;

  @override
  Future<T> download<T>({
    required String url,
    required String path,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
    bool appendMode = false,
    bool preserveHeaderCase = true,
    int? receiveTimeout,
    String? range,
    bool deleteOnError = true,
    HtmlParser<T>? parser,
  }) async {
    await File(path).writeAsString(malformed
        ? '{'
        : jsonEncode({
            'head': {
              'committer': {'when': 'new'}
            },
            'data': [
              {
                'namespace': 'artist',
                'data': {
                  'ink': {'name': '<b>新云</b>', 'intro': '', 'links': ''}
                }
              }
            ],
          }));
    return Response<dynamic>(requestOptions: RequestOptions(path: url)) as T;
  }
}
