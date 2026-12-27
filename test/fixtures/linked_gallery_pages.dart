import 'dart:math';

import 'package:jhentai/src/model/gallery_image_page_url.dart';
import 'package:jhentai/src/model/gallery_url.dart';

const galleryToken = 'abcdef0123';

String imageKey(int page) => page.toRadixString(16).padLeft(10, '0');
String imageHash(int page) => imageKey(page).padRight(40, 'a');

GalleryImagePageUrl imageLink(int page, {int gid = 42, bool isEH = true}) =>
    GalleryImagePageUrl(isEH: isEH, gid: gid, imageToken: imageKey(page), pageNo: page);

String imagePagePath(int page, {int gid = 42}) => Uri.parse(imageLink(page, gid: gid).url).path;

String imagePageHtml(GalleryImagePageUrl link, {int? galleryGid, int? shownPage, int? hashPage}) {
  final gallery = GalleryUrl(isEH: link.isEH, gid: galleryGid ?? link.gid, token: galleryToken);
  return '''
    <div id="i2"><div class="sn"><div><span>${shownPage ?? link.pageNo}</span> / <span>45</span></div></div></div>
    <div id="i3"><img id="img" src="https://example.invalid/image-${link.pageNo}.png" style="height:180px;width:120px"></div>
    <div id="i5"><div class="sb"><a href="${gallery.url}">Gallery</a></div></div>
    <div id="i6"><div><a href="/?f_shash=${imageHash(hashPage ?? link.pageNo)}">Image information</a></div></div>
    <a id="loadfail" onclick="return nl('sample')">Reload</a>
  ''';
}

String detailPageHtml(GalleryUrl gallery, {int pages = 5, int group = 0, int? replacedPage, List<int>? groupEnds, Set<int>? visiblePages}) {
  const perGroup = 20;
  final groups = groupEnds?.length ?? max(1, (pages / perGroup).ceil());
  final first = groupEnds == null
      ? group * perGroup + 1
      : group == 0
          ? 1
          : groupEnds[group - 1] + 1;
  final last = groupEnds?[group] ?? min(pages, first + perGroup - 1);
  final thumbs = StringBuffer();
  for (int page = first; page <= last; page++) {
    if (visiblePages != null && !visiblePages.contains(page)) {
      continue;
    }
    final link = GalleryImagePageUrl(isEH: gallery.isEH, gid: gallery.gid, imageToken: imageKey(page == replacedPage ? page + 1 : page), pageNo: page);
    thumbs.write('<a href="${link.url}"><div style="width:120px;height:180px;background:url(https://example.invalid/t-$page.png)"></div></a>');
  }
  return '''
    <script>var apikey = "fixture";</script><div></div><div class="gm"></div>
    <div id="gn">Study ${gallery.gid}</div><div id="gj"></div>
    <div id="gd1"><div style="width:120px;height:180px;background:url(https://example.invalid/cover.png)"></div></div>
    <div id="gdc"><div class="cs">Non-H</div></div>
    <div id="gdd"><table><tbody>
<tr><td>Posted</td><td class="gdt2">2026-01-01 00:00</td></tr><tr><td>Visible</td><td class="gdt2">Yes</td></tr><tr><td>Parent</td><td class="gdt2">None</td></tr><tr><td>Language</td><td class="gdt2">English</td></tr><tr><td>Length</td><td class="gdt2">$pages pages</td></tr></tbody></table></div>
    <div id="grt2"><div class="ir" id="rating_image"></div></div>
    <div id="gd5"><p><a href="${gallery.url}">Gallery</a></p><p></p><p></p></div>
    <div class="gtb"><div class="gpc">Showing $first - $last of $pages images</div></div>
    <table class="ptt"><tbody><tr><td></td><td class="ptds"><a>${group + 1}</a></td><td><a>$groups</a></td><td></td></tr></tbody></table>
    <div id="gdt" class="gt">$thumbs</div>
  ''';
}

/// Inert markup for the two different kinds of sidebar links.
String detailWithPetitions(GalleryUrl gallery) {
  final origin = Uri.parse(gallery.url).origin;
  final html = detailPageHtml(gallery, pages: 12)
      .replaceFirst('<a href="${gallery.url}">Gallery', '<a href="${gallery.url}?report=select">Report Gallery')
      .replaceFirst(
        '<p></p><p></p></div>',
        '<p></p><p></p><p><a href="${gallery.url}?act=expunge">Petition to Expunge</a></p>'
            '<p><a id="renamelink" href="#" onclick="return pop_ren()">Petition to Rename</a></p></div>',
      );
  return '''
<script>
var base_url = "$origin/";
var popbase = base_url+"gallerypopups.php?gid=${gallery.gid}&t=${gallery.token}&act=";
function pop_ren(){return popUp(popbase+"rename",675,415);}
</script>
$html
''';
}
