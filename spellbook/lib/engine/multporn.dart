import 'package:html/dom.dart';

import '../models.dart';
import '../net.dart';
import '../query.dart';
import 'engine.dart';
import 'heuristics.dart';

/// MultPorn (multporn.net), a Drupal site.
///
/// * The full list: /new?rule34=2&page=N (comics and hentai manga).
/// * A comic's page lists Author / Section / Tags; its pages come from the
///   Juicebox gallery XML, whose linkURL is the original upload.
/// * Characters aren't shown on comic pages, so after the list the index
///   walks /characters and tags every comic listed on each character's page.
class MultPornEngine extends SiteEngine {
  MultPornEngine(super.source);

  static const String root = 'https://multporn.net';

  @override
  bool get needsDetail => true;

  @override
  bool get canWebSearch => true;

  // Characters index pages already read during this run.
  final Map<int, List<(String, String)>> _charIndex = {};

  @override
  Future<ListResult> listPage(String? url, int page) async {
    if (url != null && url.startsWith('chars|')) return _characterStep(url);
    final target = url ?? '$root/new?rule34=2';
    final f = await fetch(target, referer: '$root/');
    final items = multpornItems(f.doc, f.url, source.id);
    final next = multpornNext(f.doc, f.url);
    // After the last list page, go on to the characters. A page can hold
    // only videos or games; it still links the next one.
    if (items.isEmpty && next == null) return const ListResult([], 'chars|0|0|0');
    return ListResult(items, next ?? 'chars|0|0|0');
  }

  /// One character page's comics. State: chars|indexPage|character|page.
  Future<ListResult> _characterStep(String state) async {
    final p = state.split('|');
    var idx = int.tryParse(p[1]) ?? 0;
    var i = int.tryParse(p[2]) ?? 0;
    var k = int.tryParse(p[3]) ?? 0;
    for (var guard = 0; guard < 400; guard++) {
      final list = await _characters(idx);
      if (list.isEmpty) return const ListResult([], null);
      if (i >= list.length) {
        idx++;
        i = 0;
        k = 0;
        continue;
      }
      final (slug, name) = list[i];
      final url = k == 0 ? '$root/characters/$slug' : '$root/characters/$slug?page=0%2C$k';
      List<Article> items = const [];
      var more = false;
      try {
        final f = await fetch(url, referer: '$root/characters');
        items = [
          for (final a in multpornItems(f.doc, f.url, source.id))
            Article(
              sourceId: a.sourceId,
              url: a.url,
              title: a.title,
              cover: a.cover,
              tags: [Tag('character', name.toLowerCase())],
            ),
        ];
        more = f.body.contains('page=0%2C${k + 1}"') || f.body.contains('page=0,${k + 1}"');
      } on CloudflareException {
        rethrow;
      } catch (_) {}
      final next = more ? 'chars|$idx|$i|${k + 1}' : 'chars|$idx|${i + 1}|0';
      if (items.isNotEmpty) return ListResult(items, next);
      final np = next.split('|');
      idx = int.parse(np[1]);
      i = int.parse(np[2]);
      k = int.parse(np[3]);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return const ListResult([], null);
  }

  Future<List<(String, String)>> _characters(int page) async {
    final have = _charIndex[page];
    if (have != null) return have;
    final f = await fetch(page == 0 ? '$root/characters' : '$root/characters?page=$page',
        referer: '$root/');
    final list = multpornCharacters(f.doc);
    _charIndex[page] = list;
    return list;
  }

  @override
  Future<ListResult> webSearch(String query, String? url) async {
    if (url != null) {
      final f = await fetch(url, referer: '$root/');
      return ListResult(multpornItems(f.doc, f.url, source.id), multpornNext(f.doc, f.url));
    }
    final terms = parseQuery(query);
    String? target;
    for (final t in terms) {
      if (t.exclude) continue;
      final slug = drupalSlug(t.value);
      if (t.ns == 'character') target = '$root/characters/$slug';
      if (t.ns == 'artist' && target == null) target = '$root/authors_comics/$slug';
      if ((t.ns == 'tag' || t.ns == 'female' || t.ns == 'male') && target == null) {
        target = '$root/category/$slug';
      }
    }
    final words = plainWords(query);
    target ??= words.isEmpty
        ? null
        : '$root/search?search_api_views_fulltext=${Uri.encodeQueryComponent(words)}';
    if (target == null) return const ListResult([], null);
    final f = await fetch(target, referer: '$root/');
    return ListResult(multpornItems(f.doc, f.url, source.id), multpornNext(f.doc, f.url));
  }

  @override
  Future<Detail> detail(Article a) async {
    final f = await fetch(a.url, referer: '$root/');
    final xml = multpornXmlUrl(f.body);
    int? count;
    if (xml != null) {
      try {
        final x = await fetch(xml, referer: a.url);
        count = multpornImages(x.body).length;
      } catch (_) {}
    }
    return Detail(
      tags: multpornTags(f.doc),
      chapters: [Chapter(id: f.url, title: 'Read')],
      pageCount: count == 0 ? null : count,
    );
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final f = await fetch(c.id, referer: '$root/');
    final xml = multpornXmlUrl(f.body);
    if (xml != null) {
      final x = await fetch(xml, referer: c.id);
      final imgs = multpornImages(x.body);
      if (imgs.isNotEmpty) return [for (final u in imgs) PageRef(u)];
    }
    // The page's own (medium) images as a fallback.
    return [
      for (final img in f.doc.querySelectorAll('.jb-image img, .field-name-field-com-pages img'))
        if (imageUrlOf(img, f.url).isNotEmpty) PageRef(imageUrlOf(img, f.url)),
    ];
  }
}

// ---------------------------------------------------------------------------
// Parsing (public for tests)

const Set<String> _comicPaths = {'comics', 'hentai_manga', 'gay_porn_comics'};

/// Drupal's address form of a name: "Teen Titans" → teen_titans.
String drupalSlug(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');

/// Comics on a list, search, character or tag page.
List<Article> multpornItems(Document doc, String pageUrl, String sourceId) {
  final out = <Article>[];
  final seen = <String>{};
  // Only the page's main list (side blocks show unrelated comics).
  final Element root = doc.querySelector('#block-system-main') ?? doc.documentElement!;
  for (final row in root.querySelectorAll('.views-row, td[class*="col-"]')) {
    final a = row.querySelector('.views-field-title a, h4 a, strong a') ?? row.querySelector('a[href]');
    final href = a?.attributes['href'];
    final link = absoluteUrl(pageUrl, href);
    final uri = Uri.tryParse(link);
    final path = uri?.pathSegments ?? const [];
    // Comics live under /comics/…, /hentai_manga/…; user uploads are /mp123….
    final upload = path.length == 1 && RegExp(r'^mp\d+$').hasMatch(path.first);
    if (!upload && (path.length != 2 || !_comicPaths.contains(path.first))) continue;
    final clean = upload ? '${MultPornEngine.root}/${path.first}' : link;
    // Section pages such as /comics/others are also under /comics/.
    if (row.querySelector('.views-field-field-preview img, img') == null) continue;
    if (!seen.add(clean)) continue;
    final img = row.querySelector('.views-field-field-preview img, .views-field-field-files img') ??
        row.querySelector('img');
    final title = collapse(a!.text);
    out.add(Article(
      sourceId: sourceId,
      url: clean,
      title: title.isEmpty ? path.last.replaceAll('_', ' ') : title,
      cover: img == null ? '' : imageUrlOf(img, pageUrl),
      tags: [
        if (path.first == 'hentai_manga') const Tag('type', 'manga'),
        for (final c in row.querySelectorAll('.views-field-field-category a'))
          if (collapse(c.text).isNotEmpty) Tag('tag', collapse(c.text).toLowerCase()),
      ],
    ));
  }
  return out;
}

/// The pager's "next" link.
String? multpornNext(Document doc, String pageUrl) {
  final a = doc.querySelector('.pager-next a[href], li.pager__item--next a[href], a[rel="next"]');
  final href = a?.attributes['href'];
  if (href == null || href.isEmpty) return null;
  final u = absoluteUrl(pageUrl, href);
  return u.isEmpty || u == pageUrl ? null : u;
}

/// (slug, name) of every character on a /characters index page.
List<(String, String)> multpornCharacters(Document doc) {
  final out = <(String, String)>[];
  final seen = <String>{};
  for (final a in doc.querySelectorAll('h4 a[href^="/characters/"], a[href^="/characters/"]')) {
    final slug = a.attributes['href']!.substring('/characters/'.length).split(RegExp(r'[?#/]')).first;
    final name = collapse(a.text);
    if (slug.isEmpty || name.isEmpty || !seen.add(slug)) continue;
    out.add((slug, name));
  }
  return out;
}

/// Tags from a comic page's labelled fields.
List<Tag> multpornTags(Document doc) {
  const labels = {
    'author': 'artist',
    'artist': 'artist',
    'section': 'series',
    'parody': 'series',
    'tags': 'tag',
    'tag': 'tag',
    'character': 'character',
    'characters': 'character',
    'group': 'group',
    'language': 'language',
  };
  const ignoreSeries = {'others', 'other', 'various', 'original', 'misc'};
  final out = <Tag>{};
  for (final field in doc.querySelectorAll('.field')) {
    final label = collapse(field.querySelector('.field-label')?.text ?? '')
        .toLowerCase()
        .replaceAll(':', '')
        .trim();
    var ns = labels[label];
    if (ns == null) continue;
    // User uploads' "Section" is a broad genre (Hentai, Furry…), not a series.
    if (field.classes.contains('field-name-field-section-term')) ns = 'tag';
    for (final a in field.querySelectorAll('ul.links a, .field-item a')) {
      final name = collapse(a.text).toLowerCase();
      if (name.isEmpty) continue;
      if (ns == 'series' && ignoreSeries.contains(name)) continue;
      out.add(Tag(ns, name));
    }
  }
  return out.toList();
}

/// The Juicebox gallery XML address in a comic page's scripts.
String? multpornXmlUrl(String html) {
  final m = RegExp(r'''["']((?:\\/|/)juicebox(?:\\/|/)xml(?:\\/|/)[^"']+)["']''').firstMatch(html);
  if (m == null) return null;
  final path = m.group(1)!.replaceAll(r'\/', '/').replaceAll('&amp;', '&');
  return path.startsWith('http') ? path : '${MultPornEngine.root}$path';
}

/// Each page's original image (linkURL), else the large one.
List<String> multpornImages(String xml) {
  final out = <String>[];
  for (final m in RegExp(r'<image\s([^>]+)>').allMatches(xml)) {
    final attrs = m.group(1)!;
    String? attr(String name) =>
        RegExp('$name="([^"]+)"').firstMatch(attrs)?.group(1)?.replaceAll('&amp;', '&');
    final u = attr('linkURL') ?? attr('largeImageURL') ?? attr('imageURL');
    if (u != null && u.isNotEmpty) out.add(u);
  }
  return out;
}
