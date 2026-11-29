enum GalleryReadStatus { noRecord, inProgress, lastPage, unknown }

/// The last saved index in the original page order.
typedef GalleryReadProgress = ({GalleryReadStatus status, int? pageIndex});

final _pageIndexPattern = RegExp(r'[0-9]+');

GalleryReadProgress classifyGalleryReadProgress(String? value, int pageCount) {
  const unknown = (status: GalleryReadStatus.unknown, pageIndex: null);
  if (pageCount <= 0) {
    return unknown;
  }
  if (value == null) {
    return const (status: GalleryReadStatus.noRecord, pageIndex: null);
  }
  if (_pageIndexPattern.matchAsPrefix(value)?.end != value.length) {
    return unknown;
  }
  final index = int.tryParse(value, radix: 10);
  if (index == null || index >= pageCount) {
    return unknown;
  }
  return (status: index == pageCount - 1 ? GalleryReadStatus.lastPage : GalleryReadStatus.inProgress, pageIndex: index);
}
