import 'package:html/dom.dart';

import '../models.dart';
import '../net.dart';
import 'engine.dart';
import 'heuristics.dart';

/// Manhwa18.cc: Korean webtoons, mostly in English ("-raw" ones are the
/// untranslated Korean originals). Each series is one entry with chapters.
class Manhwa18Engine extends SiteEngine {
  Manhwa18Engine(super.source);

  static const host = 'manhwa18.cc';
  static const _base = 'https://manhwa18.cc';

  @override
  Map<String, String> get imageHeaders => {...super.imageHeaders, 'Referer': '$_base/'};

  @override
  Future<ListResult> listPage(String? url, int page) async {
    final target = url ?? '$_base/webtoons/1';
    final f = await fetch(target, referer: '$_base/');
    final items = manhwa18List(f.doc, source.id);
    final n = int.tryParse(RegExp(r'/webtoons/(\d+)').firstMatch(target)?.group(1) ?? '') ?? 1;
    return ListResult(items, items.isEmpty ? null : '$_base/webtoons/${n + 1}');
  }

  @override
  Future<Detail> detail(Article a) async {
    final f = await fetch(a.url, referer: '$_base/');
    return manhwa18Detail(f.doc, a.url);
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final f = await fetch(c.id, referer: '$_base/');
    final imgs = f.doc.querySelectorAll('.read-content img, img.loading');
    final out = <PageRef>[];
    for (final img in imgs) {
      final src = (img.attributes['data-src'] ?? img.attributes['src'] ?? '').trim();
      if (src.isEmpty || src.contains('/images/')) continue;
      final abs = absoluteUrl(f.url, src);
      if (abs.isNotEmpty && !out.any((p) => p.url == abs)) out.add(PageRef(abs));
    }
    return out;
  }
}

/// Series cards on a list page.
List<Article> manhwa18List(Document doc, String sourceId) {
  final out = <Article>[];
  for (final card in doc.querySelectorAll('.manga-item')) {
    final a = card.querySelector('a[href*="/webtoon/"]');
    final href = a?.attributes['href'];
    if (a == null || href == null) continue;
    final url = absoluteUrl('https://manhwa18.cc/', href);
    final title = collapse(a.attributes['title'] ?? card.querySelector('h3')?.text ?? '');
    final img = card.querySelector('img');
    final cover = img?.attributes['data-src'] ?? img?.attributes['src'] ?? '';
    final raw = url.endsWith('-raw');
    out.add(Article(
      sourceId: sourceId,
      url: url,
      title: title,
      cover: cover,
      tags: [Tag('language', raw ? 'korean' : 'english'), const Tag('type', 'manhwa')],
    ));
  }
  return out;
}

/// Tags (genres, author, artist) and chapters, oldest first.
Detail manhwa18Detail(Document doc, String url) {
  final tags = <Tag>[];
  for (final g in doc.querySelectorAll('.genres-content a')) {
    final t = collapse(g.text).toLowerCase();
    if (t.isNotEmpty) tags.add(Tag('tag', t));
  }
  for (final sel in ['.author-content a', '.artist-content a']) {
    for (final g in doc.querySelectorAll(sel)) {
      final t = collapse(g.text).toLowerCase();
      if (t.isNotEmpty && t != 'updating' && !tags.contains(Tag('artist', t))) tags.add(Tag('artist', t));
    }
  }
  tags.add(Tag('language', url.endsWith('-raw') ? 'korean' : 'english'));
  tags.add(const Tag('type', 'manhwa'));
  final seen = <String>{};
  final chapters = <Chapter>[];
  for (final a in doc.querySelectorAll('a[href*="/chapter-"]')) {
    final href = absoluteUrl(url, a.attributes['href']);
    final title = collapse(a.text);
    if (href.isEmpty || title.toLowerCase().startsWith('read ') || !seen.add(href)) continue;
    chapters.add(Chapter(id: href, title: title.isEmpty ? href.split('/').last : title));
  }
  return Detail(tags: tags, chapters: chapters.reversed.toList()); // the site lists newest first
}
