import 'package:xml/xml.dart';

import '../consts/locale_consts.dart';
import '../database/database.dart';
import 'gallery_detail.dart';

/// The ComicInfo.xml fields written alongside downloaded galleries and archives.
class EHGalleryComicInfo {
  final String rawTitle;
  final String? japaneseTitle;
  final String category;
  final int pageCount;
  final String galleryUrl;
  final String? languageAbbreviation;
  final List<TagData> tagDatas;
  final double rating;

  const EHGalleryComicInfo({
    required this.rawTitle,
    this.japaneseTitle,
    required this.category,
    required this.pageCount,
    required this.galleryUrl,
    this.languageAbbreviation,
    required this.tagDatas,
    required this.rating,
  });

  factory EHGalleryComicInfo.fromDetail(GalleryDetail detail) => EHGalleryComicInfo(
        rawTitle: detail.rawTitle,
        japaneseTitle: detail.japaneseTitle,
        category: detail.category,
        pageCount: detail.pageCount,
        galleryUrl: detail.galleryUrl.url,
        languageAbbreviation: LocaleConsts.language2Abbreviation[detail.language]?.toLowerCase(),
        tagDatas: [for (final group in detail.tags.values) for (final tag in group) tag.tagData],
        rating: detail.realRating,
      );

  XmlDocument toXmlDocument() {
    final builder = XmlBuilder();
    final artists = <String>[], characters = <String>[], locations = <String>[];
    final tags = <String>[];
    var fullColor = false;
    for (final tag in tagDatas) {
      tags.add('${tag.namespace}:${tag.key}');
      fullColor = fullColor || tag.key == 'full color';
      switch (tag.namespace) {
        case 'artist':
          artists.add(tag.key);
        case 'character':
          characters.add(tag.key);
        case 'location':
          locations.add(tag.key);
      }
    }

    void optional(String name, String? text) {
      if (text != null && text.isNotEmpty) {
        builder.element(name, nest: text);
      }
    }

    final credits = artists.join(',');
    builder.processing('xml', 'version="1.0"');
    builder.element('ComicInfo', nest: () {
      builder.attribute('xmlns:xsi', 'http://www.w3.org/2001/XMLSchema-instance');
      builder.attribute('xmlns:xsn', 'http://www.w3.org/2001/XMLSchema');
      builder.element('Title', nest: rawTitle);
      builder.element('Series', nest: rawTitle);
      optional('AlternateSeries', japaneseTitle);
      optional('Writer', credits);
      optional('Penciller', credits);
      builder.element('Genre', nest: category);
      builder.element('Tags', nest: tags.join(','));
      builder.element('Web', nest: galleryUrl);
      builder.element('PageCount', nest: pageCount);
      optional('LanguageISO', languageAbbreviation);
      builder.element('BlackAndWhite', nest: fullColor ? 'No' : 'Yes');
      builder.element('Manga', nest: category == 'Manga' ? 'Yes' : 'No');
      optional('Characters', characters.join(','));
      optional('Locations', locations.join(','));
      builder.element('AgeRating', nest: category == 'Non-H' ? 'Kids to Adults' : 'Adults Only 18+');
      builder.element('CommunityRating', nest: rating.toStringAsFixed(1));
    });
    return builder.buildDocument();
  }
}
