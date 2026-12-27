import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/comic_info.dart';

void main() {
  String export({String? title, String? language, String category = 'Manga', List<TagData> tags = const []}) => EHGalleryComicInfo(
        rawTitle: 'Title & <edition>',
        japaneseTitle: title,
        category: category,
        pageCount: 36,
        galleryUrl: 'https://example.invalid/g/1/test?a=1&b=2',
        languageAbbreviation: language,
        tagDatas: tags,
        rating: 3.97,
      ).toXmlDocument().toXmlString(pretty: true);

  test('ordered tags and XML metacharacters survive gallery and archive exports', () {
    final xml = export(title: '副題', language: 'ja', tags: const [
      TagData(namespace: 'artist', key: 'A&B', tagName: 'translated'),
      TagData(namespace: 'other', key: 'full color'),
      TagData(namespace: 'character', key: 'X'),
      TagData(namespace: 'location', key: 'Y'),
      TagData(namespace: 'artist', key: 'C'),
    ]);
    expect(xml, '''<?xml version="1.0"?>
<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsn="http://www.w3.org/2001/XMLSchema">
  <Title>Title &amp; &lt;edition></Title>
  <Series>Title &amp; &lt;edition></Series>
  <AlternateSeries>副題</AlternateSeries>
  <Writer>A&amp;B,C</Writer>
  <Penciller>A&amp;B,C</Penciller>
  <Genre>Manga</Genre>
  <Tags>artist:A&amp;B,other:full color,character:X,location:Y,artist:C</Tags>
  <Web>https://example.invalid/g/1/test?a=1&amp;b=2</Web>
  <PageCount>36</PageCount>
  <LanguageISO>ja</LanguageISO>
  <BlackAndWhite>No</BlackAndWhite>
  <Manga>Yes</Manga>
  <Characters>X</Characters>
  <Locations>Y</Locations>
  <AgeRating>Adults Only 18+</AgeRating>
  <CommunityRating>4.0</CommunityRating>
</ComicInfo>''');
  });

  test('empty fields stay optional and an empty tags element is retained', () {
    final xml = export(category: 'Non-H');
    expect(export(title: '', language: '', category: 'Non-H'), xml);
    expect(xml, '''<?xml version="1.0"?>
<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsn="http://www.w3.org/2001/XMLSchema">
  <Title>Title &amp; &lt;edition></Title>
  <Series>Title &amp; &lt;edition></Series>
  <Genre>Non-H</Genre>
  <Tags></Tags>
  <Web>https://example.invalid/g/1/test?a=1&amp;b=2</Web>
  <PageCount>36</PageCount>
  <BlackAndWhite>Yes</BlackAndWhite>
  <Manga>No</Manga>
  <AgeRating>Kids to Adults</AgeRating>
  <CommunityRating>4.0</CommunityRating>
</ComicInfo>''');
  });
}
