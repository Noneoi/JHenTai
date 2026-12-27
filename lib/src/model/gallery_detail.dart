import 'dart:collection';

import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_url.dart';

import 'detail_page_info.dart';
import 'gallery_comment.dart';
import 'gallery_image.dart';
import 'gallery_tag.dart';
import 'gallery_thumbnail.dart';
import 'thumbnail_group.dart';

/// The page can offer these actions even when there are no pending votes.
enum GalleryPetition {
  rename,
  expunge;

  String get labelKey => this == rename ? 'viewRenamePetition' : 'viewExpungePetition';

  static String popupPath(GalleryUrl gallery) => 'gallerypopups.php?gid=${gallery.gid}&t=${gallery.token}&act=';

  Uri address(GalleryUrl gallery) => switch (this) {
        rename => Uri.parse('${Uri.parse(gallery.url).origin}/${popupPath(gallery)}rename'),
        expunge => Uri.parse('${gallery.url}?act=expunge'),
      };
}

class GalleryDetail {
  final GalleryUrl galleryUrl;
  final Set<GalleryPetition> petitions;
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

  /// The source detail explicitly offered to add a favorite when it was parsed.
  final bool showsAddToFavorites;

  /// Null if the detail page did not supply a recognizable site-wide count.
  final int? favoriteCount;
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
  final ThumbnailRange? previewRange;

  // Keep groups with the detail response that identified this edition. Refreshing creates a new response.
  late final thumbnailGroups = GalleryThumbnailGroups(galleryUrl.gid, pageCount,
      groupCount: thumbnailsPageCount > 0 ? thumbnailsPageCount : null,
      preview: ThumbnailGroup.fromPreview(0, galleryUrl.gid, pageCount, thumbnails,
          range: previewRange ?? (thumbnailsPageCount == 1 && thumbnails.isNotEmpty ? (first: 0, last: pageCount - 1) : null)));

  ThumbnailGroup? thumbnailGroup(int index) => thumbnailGroups[index];
  ThumbnailGroup rememberThumbnailGroup(int index, DetailPageInfo response) => thumbnailGroups.remember(index, response);

  bool get isFavorite => favoriteTagIndex != null || favoriteTagName != null;

  GalleryUrl? get newVersionGalleryUrl => childrenGalleries?.lastOrNull?.galleryUrl;

  GalleryDetail({
    required this.galleryUrl,
    this.petitions = const {},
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
    this.showsAddToFavorites = false,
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
    this.previewRange,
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
