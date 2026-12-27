import 'dart:collection';

import 'package:collection/collection.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/gallery_image.dart';

import '../database/database.dart';
import '../model/gallery.dart';
import '../model/gallery_tag.dart';
import '../setting/site_setting.dart';

String tagMap2TagString(Map<String, List<GalleryTag>> tagMap) {
  return tagMap.values.flattened.map((galleryTag) => galleryTag.tagData).map((tagData) => '${tagData.namespace}:${tagData.key}').join(',');
}

// Bound the temporary field and matching tables even for a library of unique tags.
const sharedDownloadTagLimit = 1024;

List<TagData> tagDataString2TagDataList(String tagDataString, {Map<String, TagData>? sharedTags}) {
  if (tagDataString.isEmpty) {
    return [];
  }
  // Different downloads often share individual fields, even when their
  // complete tag strings differ. Keep the order and every occurrence.
  final tags = <TagData>[];
  for (final raw in tagDataString.split(',')) {
    var tag = sharedTags?[raw];
    if (tag == null) {
      tag = _storedTag(raw);
      if (tag == null) {
        continue;
      }
      if (sharedTags != null && sharedTags.length < sharedDownloadTagLimit) {
        sharedTags[raw] = tag;
      }
    }
    tags.add(tag);
  }
  return tags;
}

// Only the first colon separates the namespace. History already stores
// individual entries, so commas in a history key are literal.
TagData? _storedTag(String raw) {
  final separator = raw.indexOf(':');
  if (separator <= 0) {
    return null;
  }
  final namespace = raw.substring(0, separator).trim();
  final key = raw.substring(separator + 1).trim();
  return namespace.isEmpty || key.isEmpty ? null : TagData(namespace: namespace, key: key);
}

GalleryHistoryModel gallery2GalleryHistoryModel(Gallery gallery) {
  return GalleryHistoryModel(
    galleryUrl: gallery.galleryUrl,
    title: gallery.title,
    category: gallery.category,
    coverUrl: gallery.cover.url,
    pageCount: gallery.pageCount ?? 0,
    rating: gallery.rating,
    language: gallery.language ?? '',
    uploader: gallery.uploader ?? '',
    publishTime: gallery.publishTime,
    isExpunged: gallery.isExpunged,
    tags: gallery.tags.values.flattened.map((tag) => '${tag.tagData.namespace}:${tag.tagData.key}').toList(),
  );
}

Gallery galleryHistoryModel2Gallery(GalleryHistoryModel model) {
  /// https://ehgt.org/87/e2/87e24175b6984d84b2d68a5beff3610b614cc712-1760553-1280-1798-png_250.jpg
  /// https://s.exhentai.org/t/db/3b/db3ba9e175fde7230d5e54b26fda010b18db3a7d-6604356-2096-3002-png_250.jpg

  RegExpMatch? match = RegExp(r'(\d+)-(\d+)-(jpg|png)_250.jpg$').firstMatch(model.coverUrl);
  return Gallery(
    galleryUrl: model.galleryUrl,
    title: model.title,
    category: model.category,
    cover: GalleryImage(
      url: model.coverUrl,
      width: double.tryParse(match?.group(1) ?? ''),
      height: double.tryParse(match?.group(2) ?? ''),
    ),
    pageCount: model.pageCount,
    rating: model.rating,
    ratingFromHistory: true,
    hasRated: false,
    language: model.language.toLowerCase(),
    uploader: model.uploader,
    publishTime: model.publishTime,
    isExpunged: model.isExpunged,
    tags: LinkedHashMap.of(
      model.tags.map(_storedTag).whereType<TagData>().map((tag) => GalleryTag(tagData: tag)).groupListsBy((tag) => tag.tagData.namespace),
    ),
  );
}

GalleryHistoryModel galleryDetail2GalleryHistoryModel(GalleryDetail galleryDetail) {
  return GalleryHistoryModel(
    galleryUrl: galleryDetail.galleryUrl,
    title: SiteSetting.preferJapaneseTitle.isTrue ? (galleryDetail.japaneseTitle ?? galleryDetail.rawTitle) : galleryDetail.rawTitle,
    category: galleryDetail.category,
    coverUrl: galleryDetail.cover.url,
    pageCount: galleryDetail.pageCount,
    rating: galleryDetail.rating,
    language: galleryDetail.language,
    uploader: galleryDetail.uploader ?? '',
    publishTime: galleryDetail.publishTime,
    isExpunged: galleryDetail.isExpunged,
    tags: galleryDetail.tags.values.flattened.map((tag) => '${tag.tagData.namespace}:${tag.tagData.key}').toList(),
  );
}

bool isWebtoonGallery(Map<String, List<GalleryTag>> tags) {
  return tags.values.any((tagList) => tagList.any((tag) => tag.tagData.namespace == 'other' && tag.tagData.key == 'webtoon'));
}

bool isWebtoonGalleryFromTagString(String tagString) {
  if (tagString.isEmpty) {
    return false;
  }
  return isWebtoonGalleryFromTagDataList(tagString.split(',').map(_storedTag).whereType<TagData>());
}

bool isWebtoonGalleryFromTagDataList(Iterable<TagData> tags) {
  return tags.any((tag) => tag.namespace == 'other' && tag.key == 'webtoon');
}
