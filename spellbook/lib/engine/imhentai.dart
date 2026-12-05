import 'dart:convert';

import 'package:html/dom.dart';

import '../models.dart';
import '../net.dart';
import 'engine.dart';
import 'heuristics.dart';
import '../tags.dart';

/// HentaiFox and its sister sites (IMHentai, HentaiRox, HentaiEra,
/// HentaiEnvy, HentaiZap). A gallery page shows only the first thumbnails,
/// but lists every page's full-size image in a script:
///   $.parseJSON('{"1":"j,1280,1807","2":"p,1280,1807",…}')
/// next to the image folder (from the first data-src). Read the way
/// gallery-dl does.
class ImhentaiEngine extends GenericEngine {
  ImhentaiEngine(super.source);

  static const Set<String> hosts = {
    'hentaifox.com',
    'imhentai.xxx',
    'hentairox.com',
    'hentaiera.com',
    'hentaienvy.com',
    'hentaizap.com',
  };

  static const Set<String> _categories = {
    'doujinshi', 'manga', 'artist cg', 'game cg', 'western', 'non-h',
    'image set', 'cosplay', 'asian porn', 'misc',
  };

  /// List cards link their category like a tag; it's the comic's type.
  ListResult _withTypes(ListResult r) => ListResult([
        for (final a in r.items)
          Article(
            sourceId: a.sourceId,
            url: a.url,
            title: a.title,
            cover: a.cover,
            tags: [
              for (final t in a.tags)
                t.ns == 'tag' && _categories.contains(t.name) ? Tag('type', t.name) : t,
            ],
          ),
      ], r.nextUrl);

  @override
  Future<ListResult> listPage(String? url, int page) async {
    final r = _withTypes(await super.listPage(url, page));
    if (r.nextUrl != null || r.items.isEmpty) return r;
    // Their pagination: the last class='page-link'.
    final f = await fetch(url ?? (source.p('listUrl').isNotEmpty ? source.p('listUrl') : base), referer: base);
    final links = f.doc.querySelectorAll('a.page-link[href]');
    final next = links.isEmpty ? null : absoluteUrl(f.url, links.last.attributes['href']);
    return ListResult(r.items, next == null || next.isEmpty || next == f.url ? null : next);
  }

  @override
  Future<Detail> detail(Article a) async {
    final f = await fetch(a.url, referer: base);
    final images = imhentaiImages(f.body, f.url);
    final title = collapse(f.doc.querySelector('h1')?.text ?? a.title);
    return Detail(
      tags: keepReadingLanguage(violetTags(imhentaiTags(f.doc, f.url)), title),
      chapters: [Chapter(id: f.url, title: 'Read')],
      pageCount: images.isEmpty ? null : images.length,
    );
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final f = await fetch(c.id, referer: base);
    final images = imhentaiImages(f.body, f.url);
    if (images.isEmpty) return super.pages(c);
    return [for (final u in images) PageRef(u)];
  }
}

// ---------------------------------------------------------------------------
// Parsing (public for tests)

const Map<String, String> _exts = {'j': 'jpg', 'p': 'png', 'g': 'gif', 'w': 'webp', 'a': 'avif'};

/// Every page's full-size image address, from a gallery page's HTML.
List<String> imhentaiImages(String html, String pageUrl) {
  final first = RegExp(r'data-src="([^"]+)"').firstMatch(html)?.group(1);
  if (first == null) return const [];
  final abs = absoluteUrl(pageUrl, first.startsWith('//') ? 'https:$first' : first);
  if (abs.isEmpty) return const [];
  final dir = abs.substring(0, abs.lastIndexOf('/') + 1);

  final m = RegExp(r"\$\.parseJSON\('([^']+)'\)").firstMatch(html);
  if (m != null) {
    try {
      final data = jsonDecode(m.group(1)!) as Map;
      final out = <String>[];
      for (var i = 1; i <= data.length; i++) {
        final entry = data['$i']?.toString();
        if (entry == null) break;
        final ext = _exts[entry.split(',').first] ?? 'jpg';
        out.add('$dir$i.$ext');
      }
      if (out.isNotEmpty) return out;
    } catch (_) {}
  }
  final count = int.tryParse(
          RegExp(r'id="load_pages"\s+value="(\d+)"').firstMatch(html)?.group(1) ?? '') ??
      0;
  return [for (var i = 1; i <= count; i++) '$dir$i.jpg'];
}

/// Tags from the gallery's info box, by link type.
List<Tag> imhentaiTags(Document doc, String pageUrl) {
  const kinds = {
    'tag': 'tag',
    'artist': 'artist',
    'parody': 'series',
    'character': 'character',
    'group': 'group',
    'language': 'language',
    'category': 'type',
  };
  final root = doc.querySelector('.gallery_right, .right_details, .galleries_info, .info') ?? doc.body;
  if (root == null) return const [];
  final page = Uri.parse(pageUrl);
  final out = <Tag>[];
  for (final a in root.querySelectorAll('a[href]')) {
    final url = absoluteUrl(pageUrl, a.attributes['href']);
    if (url.isEmpty) continue;
    final u = Uri.parse(url);
    if (!sameSite(u, page) || inChrome(a)) continue;
    final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.length < 2) continue;
    final ns = kinds[segs.first.toLowerCase()];
    if (ns == null) continue;
    final name = tagText(a);
    if (name.isEmpty || name.length > 60) continue;
    final t = Tag(ns, name);
    if (!out.contains(t)) out.add(t);
  }
  return out;
}
