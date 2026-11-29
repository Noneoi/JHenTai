import 'gallery_thumbnail.dart';

class DetailPageInfo {
  final int imageNoFrom;
  final int imageNoTo;
  final int imageCount;
  final int currentPageNo;
  final int pageCount;
  final List<GalleryThumbnail> thumbnails;

  const DetailPageInfo({
    required this.imageNoFrom,
    required this.imageNoTo,
    required this.imageCount,
    required this.currentPageNo,
    required this.pageCount,
    required this.thumbnails,
  });

  /// Estimate the group size from the advertised range, which may contain gaps in the hrefs.
  int get thumbnailsCountPerPage => currentPageNo != pageCount
      ? imageNoTo - imageNoFrom + 1
      : currentPageNo > 1
          ? imageNoFrom ~/ (currentPageNo - 1)
          : imageCount;
}
