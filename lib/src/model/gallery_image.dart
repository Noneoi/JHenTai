import '../database/database.dart';
import '../service/gallery_download/gallery_download_service.dart';

/// The display URL also determines the reader's disk-cache key.
String galleryImageDisplayUrl(String url) {
  final uri = Uri.parse(url);
  return uri.host == 's.exhentai.org' ? uri.replace(host: 'ehgt.org').toString() : url;
}

class GalleryImage {
  String url;
  double? height;
  double? width;

  String? originalImageUrl;
  double? originalImageHeight;
  double? originalImageWidth;

  /// The key used to reload online image(not available for original image)
  String? reloadKey;

  String? path;
  String? imageHash;
  DownloadStatus downloadStatus;
  final int? downloadSourceRevision;

  GalleryImage({
    required this.url,
    this.height,
    this.width,
    this.originalImageUrl,
    this.originalImageHeight,
    this.originalImageWidth,
    this.reloadKey,
    this.imageHash,
    this.path,
    this.downloadStatus = DownloadStatus.none,
    this.downloadSourceRevision,
  });

  Map<String, dynamic> toJson() {
    return {
      "url": url,
      "height": height,
      "width": width,
      "originalImageUrl": originalImageUrl,
      "originalImageHeight": originalImageHeight,
      "originalImageWidth": originalImageWidth,
      "reloadKey": reloadKey,
      "imageHash": imageHash,
      "path": path,
      "downloadStatus": downloadStatus.index,
      if (downloadSourceRevision != null) "downloadSourceRevision": downloadSourceRevision,
    };
  }

  factory GalleryImage.fromJson(Map<String, dynamic> json) {
    final revision = json["downloadSourceRevision"];
    return GalleryImage(
      url: json["url"],
      height: json["height"],
      width: json["width"],
      originalImageUrl: json["originalImageUrl"],
      originalImageHeight: json["originalImageHeight"],
      originalImageWidth: json["originalImageWidth"],
      reloadKey: json["reloadKey"],
      imageHash: json["imageHash"],
      path: json["path"],
      downloadStatus: DownloadStatus.values[json["downloadStatus"]],
      downloadSourceRevision: revision is int && revision > 0 ? revision : null,
    );
  }

  /// Construct from a Drift [ImageData] row. Used at startup to load covers
  /// and on first gallery access to lazy-load the full image list.
  factory GalleryImage.fromImageData(ImageData d) {
    return GalleryImage(
      url: d.url,
      originalImageUrl: d.originalImageUrl,
      path: d.path,
      imageHash: d.imageHash.isEmpty ? null : d.imageHash,
      downloadStatus: DownloadStatus.values[d.downloadStatusIndex],
      downloadSourceRevision: d.sourceRevision,
    );
  }

  GalleryImage copyWith({
    String? url,
    double? height,
    double? width,
    String? originalImageUrl,
    double? originalImageHeight,
    double? originalImageWidth,
    String? imageHash,
    String? path,
    DownloadStatus? downloadStatus,
    int? downloadSourceRevision,
  }) {
    return GalleryImage(
      url: url ?? this.url,
      height: height ?? this.height,
      width: width ?? this.width,
      originalImageUrl: originalImageUrl ?? this.originalImageUrl,
      originalImageHeight: originalImageHeight ?? this.originalImageHeight,
      originalImageWidth: originalImageWidth ?? this.originalImageWidth,
      reloadKey: reloadKey ?? this.reloadKey,
      imageHash: imageHash ?? this.imageHash,
      path: path ?? this.path,
      downloadStatus: downloadStatus ?? this.downloadStatus,
      downloadSourceRevision: downloadSourceRevision ?? this.downloadSourceRevision,
    );
  }

  @override
  String toString() {
    return 'GalleryImage{url: $url, height: $height, width: $width, originalImageUrl: $originalImageUrl, originalImageHeight: $originalImageHeight, originalImageWidth: $originalImageWidth, reloadKey: $reloadKey, path: $path, imageHash: $imageHash, downloadStatus: $downloadStatus}';
  }
}
