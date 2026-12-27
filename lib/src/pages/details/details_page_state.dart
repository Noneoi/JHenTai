import 'package:jhentai/src/mixin/scroll_to_top_state_mixin.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../model/gallery_metadata.dart';
import '../../model/thumbnail_group.dart';
import 'details_tags.dart';

class DetailsPageState with Scroll2TopStateMixin {
  /// Address selected by the reader, including the site that owns its favorite.
  late final GalleryUrl galleryUrl;

  /// The reader and its page cache follow the site that supplied the content.
  late GalleryUrl contentUrl = galleryDetails?.galleryUrl ?? galleryUrl;

  /// initial param
  /// may be null if we don't enter detail page from gallery list
  /// may be updated after we get the gallery details
  Gallery? gallery;

  GalleryDetail? galleryDetails;
  DetailsTagSelection? tagSelection;

  /// used for rating
  String? apikey;

  /// If the gallery is deleted due to copyright, we use metadata to render page
  GalleryMetadata? galleryMetadata;
  String? copyRighter;

  int nextPageIndexToLoadThumbnails = 1;
  final List<NumberedThumbnail> additionalThumbnails = [];

  List<NumberedThumbnail> get _firstThumbnails => galleryDetails?.thumbnailGroups.previewImages ?? const [];

  int get previewThumbnailCount => _firstThumbnails.length + additionalThumbnails.length;

  NumberedThumbnail previewThumbnail(int index) {
    final first = _firstThumbnails;
    return index < first.length ? first[index] : additionalThumbnails[index - first.length];
  }

  LoadingState loadingState = LoadingState.idle;
  LoadingState loadingThumbnailsState = LoadingState.idle;
  LoadingState favoriteState = LoadingState.idle;
  LoadingState ratingState = LoadingState.idle;

  String? errorMessage;

  /// Reuse completed responses across a Mac layout change. In-flight work
  /// belongs to the old route, including any pending writes or reader opens.
  void restoreBook(DetailsPageState previous) {
    if (previous.loadingState == LoadingState.loading && previous.galleryDetails == null) {
      return;
    }
    galleryDetails = previous.galleryDetails;
    tagSelection = previous.tagSelection;
    contentUrl = previous.contentUrl;
    apikey = previous.apikey;
    galleryMetadata = previous.galleryMetadata;
    copyRighter = previous.copyRighter;
    // An in-progress refresh does not invalidate the last usable response.
    loadingState = previous.loadingState == LoadingState.loading ? LoadingState.success : previous.loadingState;
    // An interrupted or failed write needs a fresh site check before the
    // next edit, just as it does when staying in the same layout.
    if (previous.favoriteState == LoadingState.error || previous.favoriteState == LoadingState.loading) {
      favoriteState = LoadingState.error;
    }
    nextPageIndexToLoadThumbnails = previous.nextPageIndexToLoadThumbnails;
    additionalThumbnails.addAll(previous.additionalThumbnails);
    if (previous.loadingThumbnailsState != LoadingState.loading) {
      loadingThumbnailsState = previous.loadingThumbnailsState;
    }
  }
}
