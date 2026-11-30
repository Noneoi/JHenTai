import 'package:dio/dio.dart';

import '../../exception/eh_site_exception.dart';
import '../../model/gallery_detail.dart';
import '../../model/gallery_url.dart';
import '../../network/eh_request.dart';
import '../../service/log.dart';
import '../../setting/eh_setting.dart';
import '../../setting/user_setting.dart';
import '../../utils/eh_spider_parser.dart';

typedef GalleryDetailsResponse = ({GalleryDetail galleryDetails, String apikey});

/// Use the same site selection and error precedence for list results and image links.
Future<({GalleryDetailsResponse info, GalleryUrl requested})> loadGalleryDetails(
  GalleryUrl gallery, {
  bool Function()? onlyOnEx,
  bool exactSiteOnly = false,
  bool useCache = true,
  CancelToken? cancelToken,
}) async {
  Future<({GalleryDetailsResponse info, GalleryUrl requested})> load(GalleryUrl url) async {
    log.trace('Get gallery details from $url');
    final info = await ehRequest.requestDetailPage<GalleryDetailsResponse>(
      galleryUrl: url.url,
      parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
      useCacheIfAvailable: useCache,
      cancelToken: cancelToken,
    );
    return (info: info, requested: url);
  }

  final tryBothSites = !exactSiteOnly && (gallery.isEH ? userSetting.hasLoggedIn() : ehSetting.redirect2Eh.value && !(onlyOnEx?.call() ?? false));
  if (!tryBothSites) {
    return load(gallery);
  }
  try {
    return await load(gallery.copyWith(isEH: true));
  } on EHSiteException catch (first) {
    if (cancelToken?.isCancelled == true) {
      throw cancelToken!.cancelError!;
    }
    try {
      return await load(gallery.copyWith(isEH: false));
    } on EHSiteException {
      throw first;
    }
  }
}
