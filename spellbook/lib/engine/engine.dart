import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../models.dart';
import '../net.dart';
import '../query.dart';
import 'heuristics.dart';
import 'e621.dart';
import 'ehentai.dart';
import 'hentai2read.dart';
import 'imhentai.dart';
import 'luscious.dart';
import 'manhwa18.dart';
import 'mangadex.dart';
import 'multporn.dart';
import 'nhentai.dart';
import 'hitomi.dart';
import 'eightmuses.dart';

/// Everything the app needs from one site.
abstract class SiteEngine {
  SiteEngine(this.source);
  final SourceConfig source;

  String get base => source.url.endsWith('/') ? source.url : '${source.url}/';

  Map<String, String> get imageHeaders {
    final cookie = cookieHeaderHook?.call(Uri.parse(base).host);
    return {
      'User-Agent': browserUserAgent,
      'Referer': base,
      if (cookie != null && cookie.isNotEmpty) 'Cookie': cookie,
    };
  }

  /// The comic's own page on the website (for "View on site").
  String siteUrl(Article a) => a.url;

  /// Whether each comic's page must be opened to read its tags.
  bool get needsDetail => true;

  /// How many list pages the background index walks at most.
  int get maxListPages => 1000000;

  /// Whether the site's own search can be used ("Search on web").
  bool get canWebSearch => false;

  /// Checking for new comics. Sites whose list is newest-first stop after a
  /// few pages of comics already indexed; a site can instead list exactly
  /// what changed since [since] (8muses, from its sitemap) by overriding
  /// this and returning true from [updateListsChanges].
  Future<ListResult> updatePage(String? url, int page, DateTime since) => listPage(url, page);

  bool get updateListsChanges => false;

  /// One page of the site's own search results for an app query. [url] is
  /// the previous result's `nextUrl` (null for the first page).
  Future<ListResult> webSearch(String query, String? url) async =>
      const ListResult([], null);

  /// One page of the site's full comic list. [url] is the previous
  /// result's `nextUrl` (null for the first page); [page] counts from 1.
  Future<ListResult> listPage(String? url, int page);

  Future<Detail> detail(Article a);

  Future<List<PageRef>> pages(Chapter c);

  /// Turns an HTML page reference into an image address.
  Future<String> resolvePage(PageRef p) async {
    if (!p.isHtml) return p.url;
    final f = await fetch(p.url, referer: base);
    final img = findMainImage(f.doc, f.url);
    if (img.isEmpty) throw SiteException('No image on this page.');
    return img;
  }
}

/// Plain words of an app query (site searches don't know our tags).
String plainWords(String query) => [
      for (final t in parseQuery(query))
        if (t.ns == null && !t.exclude) t.value,
    ].join(' ');

SiteEngine createEngine(SourceConfig s) => switch (s.engine) {
      'madara' => MadaraEngine(s),
      'themesia' => ThemesiaEngine(s),
      'mangadex' => MangaDexEngine(s),
      'ehentai' => EHentaiEngine(s),
      'luscious' => LusciousEngine(s),
      'hentai2read' => Hentai2ReadEngine(s),
      'imhentai' => ImhentaiEngine(s),
      'multporn' => MultPornEngine(s),
      'nhentai' => NhentaiEngine(s),
      'hitomi' => HitomiEngine(s),
      'eightmuses' => EightMusesEngine(s),
      'manhwa18' => Manhwa18Engine(s),
      'e621' => E621Engine(s),
      _ => GenericEngine(s),
    };

// ---------------------------------------------------------------------------

/// Works on most sites by reading the page structure (see heuristics.dart).
class GenericEngine extends SiteEngine {
  GenericEngine(super.source);

  @override
  Future<ListResult> listPage(String? url, int page) async {
    final start = source.p('listUrl').isNotEmpty ? source.p('listUrl') : base;
    final target = url ?? start;
    final f = await fetch(target, referer: base);
    final doc = f.doc;
    final items = findItems(doc, f.url, source.id);
    var next = findNextUrl(doc, f.url);
    if (next == null && items.isNotEmpty) {
      final template = source.p('pageTemplate');
      if (template.isNotEmpty) next = template.replaceAll('{page}', '${page + 1}');
    }
    return ListResult(items, next);
  }

  @override
  Future<Detail> detail(Article a) async {
    final f = await fetch(a.url, referer: base);
    final d = detailFromDoc(f.doc, f.url);
    // A gallery whose thumbnails continue on more pages: collect them all.
    if (d.chapters.length == 1 && d.chapters.first.pageUrls != null) {
      final all = [...d.chapters.first.pageUrls!];
      final titlePath = Uri.parse(f.url).path.replaceAll(RegExp(r'/+$'), '');
      var next = findNextUrl(f.doc, f.url);
      final seenPages = <String>{f.url};
      for (var i = 0; i < 60 && next != null && seenPages.add(next); i++) {
        if (!Uri.parse(next).path.startsWith(titlePath)) break;
        await Future<void>.delayed(const Duration(milliseconds: 250));
        final more = await fetch(next, referer: f.url);
        final links = galleryPageLinks(more.doc, f.url);
        if (links.isEmpty) break;
        all.addAll(links.where((u) => !all.contains(u)));
        next = findNextUrl(more.doc, more.url);
      }
      return Detail(
        tags: d.tags,
        chapters: [Chapter(id: f.url, title: 'Read', pageUrls: all)],
        pageCount: all.length,
      );
    }
    return d;
  }

  Detail detailFromDoc(Document doc, String url) {
    final root = doc.body ?? doc.documentElement!;
    var tags = extractTags(root, url);
    if (!tags.any((t) => t.ns == 'artist') || !tags.any((t) => t.ns == 'tag')) {
      final labelled = extractLabelledTags(root);
      final have = tags.toSet();
      tags = [...tags, ...labelled.where((t) => !have.contains(t))];
    }
    var chapters = findChapters(doc, url);
    if (chapters.isEmpty) {
      // Single-gallery sites: the comic's page shows the images itself.
      chapters = [Chapter(id: url, title: 'Read')];
    }
    return Detail(tags: tags, chapters: chapters);
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final urls = c.pageUrls;
    if (urls != null) return [for (final u in urls) PageRef(u, isHtml: true)];
    final f = await fetch(c.id, referer: base);
    final imgs = findPageImages(f.doc, f.url);
    return [for (final u in imgs) PageRef(u)];
  }
}

// ---------------------------------------------------------------------------

/// WordPress sites using the Madara manga theme (very common).
class MadaraEngine extends GenericEngine {
  MadaraEngine(super.source);

  String _listUrl(int page) => page <= 1
      ? '$base?s=&post_type=wp-manga&m_orderby=latest'
      : '${base}page/$page/?s=&post_type=wp-manga&m_orderby=latest';

  @override
  bool get canWebSearch => true;

  String _searchUrl(String words, int page) {
    final q = Uri.encodeQueryComponent(words);
    return page <= 1
        ? '$base?s=$q&post_type=wp-manga'
        : '${base}page/$page/?s=$q&post_type=wp-manga';
  }

  @override
  Future<ListResult> webSearch(String query, String? url) async {
    final words = plainWords(query);
    if (words.isEmpty) return const ListResult([], null);
    final page = url == null ? 1 : int.tryParse(url) ?? 1;
    final f = await fetch(_searchUrl(words, page), referer: base);
    final items = _parse(f);
    return ListResult(items, items.length >= 10 ? '${page + 1}' : null);
  }

  @override
  Future<ListResult> listPage(String? url, int page) async {
    final f = await fetch(_listUrl(page), referer: base);
    final doc = f.doc;
    final items = _parse(f);
    if (items.isEmpty) return super.listPage(url, page);
    final hasNext = doc.querySelector('.nav-previous a, a.next, .wp-pagenavi .nextpostslink, .pagination .next') != null ||
        items.length >= 10;
    return ListResult(items, hasNext ? _listUrl(page + 1) : null);
  }

  List<Article> _parse(Fetched f) {
    final doc = f.doc;
    final items = <Article>[];
    final seen = <String>{};
    for (final el in doc.querySelectorAll(
        '.c-tabs-item__content, .page-item-detail, .row.c-tabs-item, .manga-item')) {
      final a = el.querySelector('.post-title a, h3 a, h4 a, .tab-thumb a, a');
      final link = absoluteUrl(f.url, a?.attributes['href']);
      if (link.isEmpty || !seen.add(link)) continue;
      var title = collapse(el.querySelector('.post-title')?.text ?? a?.text ?? '');
      if (title.isEmpty) title = collapse(a?.attributes['title'] ?? '');
      final img = el.querySelector('img');
      final tags = <Tag>[
        ..._names(el, '.mg_genres a, .genres-content a, .mg_genres .summary-content a', 'tag'),
        ..._names(el, '.mg_author a, .author-content a', 'artist'),
        ..._names(el, '.mg_artists a, .artist-content a', 'artist'),
      ];
      items.add(Article(
        sourceId: source.id,
        url: link,
        title: title.isEmpty ? link : title,
        cover: img == null ? '' : imageUrlOf(img, f.url),
        tags: tags.toSet().toList(),
      ));
    }
    return items;
  }

  List<Tag> _names(Element root, String css, String ns) => [
        for (final a in root.querySelectorAll(css))
          if (tagText(a).isNotEmpty) Tag(ns, tagText(a)),
      ];

  @override
  Future<Detail> detail(Article a) async {
    final f = await fetch(a.url, referer: base);
    final doc = f.doc;
    final tags = madaraTags(doc);

    var chapters = _chapters(doc, f.url);
    if (chapters.isEmpty) {
      final mangaUrl = f.url.endsWith('/') ? f.url : '${f.url}/';
      try {
        final html = await postForm('${mangaUrl}ajax/chapters/', const {}, referer: f.url);
        chapters = _chapters(html_parser.parse(html), f.url);
      } catch (_) {}
      if (chapters.isEmpty) {
        final id = doc.querySelector('#manga-chapters-holder')?.attributes['data-id'] ??
            doc.querySelector('.rating-post-id')?.attributes['value'] ??
            doc.querySelector('[data-post]')?.attributes['data-post'];
        if (id != null && id.isNotEmpty) {
          try {
            final html = await postForm('${base}wp-admin/admin-ajax.php',
                {'action': 'manga_get_chapters', 'manga': id},
                referer: f.url);
            chapters = _chapters(html_parser.parse(html), f.url);
          } catch (_) {}
        }
      }
    }
    if (chapters.isEmpty) {
      final g = detailFromDoc(doc, f.url);
      return Detail(tags: tags.isEmpty ? g.tags : tags.toList(), chapters: g.chapters);
    }
    return Detail(tags: tags.toList(), chapters: chapters);
  }

  List<Chapter> _chapters(Document doc, String pageUrl) {
    final out = <Chapter>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('li.wp-manga-chapter > a, li.wp-manga-chapter a')) {
      final url = absoluteUrl(pageUrl, a.attributes['href']);
      if (url.isEmpty || !seen.add(url)) continue;
      final t = collapse(a.text);
      out.add(Chapter(id: url, title: t.isEmpty ? 'Chapter' : t));
    }
    return out.reversed.toList(); // the site lists newest first
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final f = await fetch(c.id, referer: base);
    final imgs = <String>[];
    for (final img in f.doc.querySelectorAll('.reading-content img, .page-break img')) {
      final u = imageUrlOf(img, f.url);
      if (u.isNotEmpty && !imgs.contains(u)) imgs.add(u);
    }
    if (imgs.isEmpty) return super.pages(c);
    return [for (final u in imgs) PageRef(u)];
  }
}

// ---------------------------------------------------------------------------

/// WordPress sites using MangaThemesia / MangaStream style themes.
class ThemesiaEngine extends GenericEngine {
  ThemesiaEngine(super.source);

  String get _path => source.p('mangaPath').isEmpty ? 'manga' : source.p('mangaPath');

  String _listUrl(int page) => '$base$_path/?page=$page&order=update';

  @override
  bool get canWebSearch => true;

  @override
  Future<ListResult> webSearch(String query, String? url) async {
    final words = plainWords(query);
    if (words.isEmpty) return const ListResult([], null);
    final page = url == null ? 1 : int.tryParse(url) ?? 1;
    final q = Uri.encodeQueryComponent(words);
    final f = await fetch(page <= 1 ? '$base?s=$q' : '${base}page/$page/?s=$q', referer: base);
    final items = _parse(f);
    return ListResult(items, items.length >= 10 ? '${page + 1}' : null);
  }

  @override
  Future<ListResult> listPage(String? url, int page) async {
    final f = await fetch(_listUrl(page), referer: base);
    final items = _parse(f);
    if (items.isEmpty) return super.listPage(url, page);
    final hasNext = f.doc.querySelector('.hpage a.r, a.next, .pagination .next') != null;
    return ListResult(items, hasNext ? _listUrl(page + 1) : null);
  }

  List<Article> _parse(Fetched f) {
    final items = <Article>[];
    final seen = <String>{};
    for (final a in f.doc.querySelectorAll('.bsx > a, .bs .bsx a, .listupd .bs a')) {
      final link = absoluteUrl(f.url, a.attributes['href']);
      if (link.isEmpty || !seen.add(link)) continue;
      var title = collapse(a.attributes['title'] ?? '');
      if (title.isEmpty) title = collapse(a.querySelector('.tt')?.text ?? a.text);
      final img = a.querySelector('img');
      items.add(Article(
        sourceId: source.id,
        url: link,
        title: title.isEmpty ? link : title,
        cover: img == null ? '' : imageUrlOf(img, f.url),
      ));
    }
    return items;
  }

  @override
  Future<Detail> detail(Article a) async {
    final f = await fetch(a.url, referer: base);
    final doc = f.doc;
    final tags = <Tag>{};
    for (final g in doc.querySelectorAll('.mgen a, .seriestugenre a, .genxed a, .wd-full .mgen a')) {
      final t = tagText(g);
      if (t.isNotEmpty) tags.add(Tag('tag', t));
    }
    for (final row in doc.querySelectorAll('.fmed, .imptdt, .infotable tr')) {
      final text = collapse(row.text).toLowerCase();
      String? ns;
      if (text.startsWith('author') || text.startsWith('artist')) ns = 'artist';
      if (text.startsWith('type')) ns = 'type';
      if (ns == null) continue;
      final valueEl = row.querySelector('span, i, a, td');
      final value = collapse(valueEl?.text ?? '').toLowerCase();
      for (final part in value.split(RegExp(r'[,/]'))) {
        final name = part.trim();
        if (name.isNotEmpty && name != '-' && name.length <= 60) tags.add(Tag(ns, name));
      }
    }
    final chapters = <Chapter>[];
    final seen = <String>{};
    for (final li in doc.querySelectorAll('#chapterlist li, .eplister li, .cl li')) {
      final link = li.querySelector('a');
      final url = absoluteUrl(f.url, link?.attributes['href']);
      if (url.isEmpty || !seen.add(url)) continue;
      final t = collapse(li.querySelector('.chapternum')?.text ?? link?.text ?? '');
      chapters.add(Chapter(id: url, title: t.isEmpty ? 'Chapter' : t));
    }
    if (chapters.isEmpty) {
      final g = detailFromDoc(doc, f.url);
      return Detail(tags: tags.isEmpty ? g.tags : tags.toList(), chapters: g.chapters);
    }
    return Detail(tags: tags.toList(), chapters: chapters.reversed.toList());
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final f = await fetch(c.id, referer: base);
    final m = RegExp(r'ts_reader\.run\((\{.*?\})\);', dotAll: true).firstMatch(f.body);
    if (m != null) {
      try {
        final data = jsonDecode(m.group(1)!) as Map;
        final sources = data['sources'] as List;
        final images = (sources.first as Map)['images'] as List;
        final urls = [for (final i in images) absoluteUrl(f.url, i.toString())]
            .where((u) => u.isNotEmpty)
            .toList();
        if (urls.isNotEmpty) return [for (final u in urls) PageRef(u)];
      } catch (_) {}
    }
    final imgs = <String>[];
    for (final img in f.doc.querySelectorAll('#readerarea img')) {
      final u = imageUrlOf(img, f.url);
      if (u.isNotEmpty && !isJunkImage(u) && !imgs.contains(u)) imgs.add(u);
    }
    if (imgs.isEmpty) return super.pages(c);
    return [for (final u in imgs) PageRef(u)];
  }
}

/// A Madara comic page's tags, read by each row's heading ("Characters",
/// "Parody", "Group", "Artist", "Genres", "Type"…), so sites such as
/// AllPornComic that reuse the author row for characters are tagged right.
Set<Tag> madaraTags(Document doc) {
  const kinds = {
    'character': 'character',
    'parod': 'series',
    'series': 'series',
    'group': 'group',
    'circle': 'group',
    'artist': 'artist',
    'author': 'artist',
    'genre': 'tag',
    'tag': 'tag',
    'language': 'language',
  };
  final tags = <Tag>{};
  for (final item in doc.querySelectorAll('.post-content_item')) {
    final heading = collapse(item.querySelector('.summary-heading')?.text ?? '').toLowerCase();
    final content = item.querySelector('.summary-content');
    if (content == null) continue;
    final value = collapse(content.text).toLowerCase();
    if (heading.startsWith('type') && value.isNotEmpty && value.length < 30) {
      tags.add(Tag('type', value));
      continue;
    }
    String? ns;
    for (final k in kinds.entries) {
      if (heading.startsWith(k.key)) {
        ns = k.value;
        break;
      }
    }
    if (ns == null) continue;
    for (final a in content.querySelectorAll('a')) {
      final name = tagText(a);
      if (name.isNotEmpty) tags.add(Tag(ns, name));
    }
  }
  final root = doc.documentElement!;
  List<Tag> names(String css, String ns) => [
        for (final a in root.querySelectorAll(css))
          if (tagText(a).isNotEmpty) Tag(ns, tagText(a)),
      ];
  tags.addAll(names('.genres-content a', 'tag'));
  tags.addAll(names('.tags-content a', 'tag'));
  if (!tags.any((t) => t.ns == 'artist' || t.ns == 'character' || t.ns == 'group')) {
    tags.addAll(names('.author-content a', 'artist'));
  }
  tags.addAll(names('.artist-content a', 'artist'));
  return tags;
}
