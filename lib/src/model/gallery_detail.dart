import 'dart:collection';

import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_url.dart';

import 'detail_page_info.dart';
import 'gallery_comment.dart';
import 'gallery_image.dart';
import 'gallery_tag.dart';
import 'gallery_thumbnail.dart';
import 'thumbnail_group.dart';

class GalleryDetail {
  GalleryUrl galleryUrl;
  String rawTitle;
  String? japaneseTitle;
  String category;
  GalleryImage cover;
  int pageCount;
  double rating;

  /// real rating, not the one we rated
  double realRating;
  bool hasRated;
  int ratingCount;
  int? favoriteTagIndex;
  String? favoriteTagName;

  int favoriteCount;
  String language;

  /// null for disowned gallery
  String? uploader;
  String publishTime;
  bool isExpunged;

  /// full tags: tags in Gallery may be incomplete
  LinkedHashMap<String, List<GalleryTag>> tags;

  String size;
  String torrentCount;
  String torrentPageUrl;
  String archivePageUrl;
  GalleryUrl? parentGalleryUrl;
  List<({GalleryUrl galleryUrl, String title, String updateTime})>? childrenGalleries;
  List<GalleryComment> comments;
  List<GalleryThumbnail> thumbnails;
  int thumbnailsPageCount;

  // Keep groups with the detail response that identified this edition. Refreshing creates a new response.
  final Map<int, ThumbnailGroup> _thumbnailGroups = {};

  ThumbnailGroup? thumbnailGroup(int index) {
    final cached = _thumbnailGroups[index];
    if (cached != null || index != 0) {
      return cached;
    }
    final first = ThumbnailGroup.fromPreview(0, galleryUrl.gid, pageCount, thumbnails);
    if (first != null) {
      _thumbnailGroups[0] = first;
    }
    return first;
  }

  ThumbnailGroup rememberThumbnailGroup(int index, DetailPageInfo response) {
    if (response.currentPageNo != index + 1) {
      throw FormatException('Requested thumbnail group ${index + 1}, received ${response.currentPageNo}');
    }
    return _thumbnailGroups[index] = ThumbnailGroup.fromResponse(index, galleryUrl.gid, pageCount, response);
  }

  bool get isFavorite => favoriteTagIndex != null || favoriteTagName != null;

  GalleryUrl? get newVersionGalleryUrl => childrenGalleries?.lastOrNull?.galleryUrl;

  GalleryDetail({
    required this.galleryUrl,
    required this.rawTitle,
    this.japaneseTitle,
    required this.category,
    required this.cover,
    required this.pageCount,
    required this.rating,
    required this.realRating,
    required this.hasRated,
    required this.ratingCount,
    this.favoriteTagIndex,
    this.favoriteTagName,
    required this.favoriteCount,
    required this.language,
    this.uploader,
    required this.publishTime,
    required this.isExpunged,
    required this.tags,
    required this.size,
    required this.torrentCount,
    required this.torrentPageUrl,
    required this.archivePageUrl,
    this.parentGalleryUrl,
    this.childrenGalleries,
    required this.comments,
    required this.thumbnails,
    required this.thumbnailsPageCount,
  });

  Gallery toGallery() {
    return Gallery(
      galleryUrl: galleryUrl,
      title: japaneseTitle ?? rawTitle,
      category: category,
      cover: cover,
      pageCount: pageCount,
      rating: rating,
      hasRated: hasRated,
      favoriteTagIndex: favoriteTagIndex,
      favoriteTagName: favoriteTagName,
      language: language,
      uploader: uploader,
      publishTime: publishTime,
      isExpunged: isExpunged,
      tags: tags,
    );
  }
}
