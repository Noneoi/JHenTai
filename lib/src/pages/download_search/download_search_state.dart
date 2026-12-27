import 'dart:async';

import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';

class DownloadSearchState {
  DownloadSearchConfigTypeEnum searchType = DownloadSearchConfigTypeEnum.simple;
  final searchTypeCompleter = Completer<void>();

  List<GallerySearchVO> galleries = [];
  List<ArchiveSearchVO> archives = [];
}

enum DownloadSearchConfigTypeEnum {
  simple(1, 'simpleSearch'),
  regex(2, 'regexSearch'),
  ;

  final int code;
  final String desc;

  const DownloadSearchConfigTypeEnum(this.code, this.desc);

  static DownloadSearchConfigTypeEnum fromCode(int code) {
    return DownloadSearchConfigTypeEnum.values.firstWhere((e) => e.code == code, orElse: () => simple);
  }
}

class GallerySearchVO {
  GallerySearchVO(this.download, this.tags);

  final GalleryDownloadInfo download;
  final List<TagData> tags;

  int get gid => download.gid;
}

class ArchiveSearchVO {
  ArchiveSearchVO(this.download, this.task, this.tags);

  final ArchiveDownloadedData download;
  final ArchiveDownloadInfo? task;
  final List<TagData> tags;

  int get gid => download.gid;
}
