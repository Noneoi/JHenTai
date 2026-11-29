import 'package:jhentai/src/mixin/scroll_to_top_state_mixin.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../model/gallery_metadata.dart';
import '../../model/thumbnail_group.dart';

class DetailsPageState with Scroll2TopStateMixin {
  /// initial param
  late GalleryUrl galleryUrl;

  /// initial param
  /// may be null if we don't enter detail page from gallery list
  /// may be updated after we get the gallery details
  Gallery? gallery;

  GalleryDetail? galleryDetails;

  /// used for rating
  String? apikey;

  /// If the gallery is deleted due to copyright, we use metadata to render page
  GalleryMetadata? galleryMetadata;
  String? copyRighter;

  int nextPageIndexToLoadThumbnails = 1;
  final List<NumberedThumbnail> additionalThumbnails = [];

  int get previewThumbnailCount => (galleryDetails?.thumbnails.length ?? 0) + additionalThumbnails.length;

  NumberedThumbnail previewThumbnail(int index) {
    final gallery = galleryDetails!;
    if (index >= gallery.thumbnails.length) {
      return additionalThumbnails[index - gallery.thumbnails.length];
    }
    final thumbnail = gallery.thumbnails[index];
    final page = ThumbnailGroup.sourcePage(thumbnail.href);
    final original = page != null && page.gid == gallery.galleryUrl.gid && page.index >= 0 && page.index < gallery.pageCount ? page.index : index;
    return (imageIndex: original, thumbnail: thumbnail);
  }

  LoadingState loadingState = LoadingState.idle;
  LoadingState loadingThumbnailsState = LoadingState.idle;
  LoadingState favoriteState = LoadingState.idle;
  LoadingState ratingState = LoadingState.idle;

  String? errorMessage;
}
