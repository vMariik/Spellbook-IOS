import 'dart:convert';

import 'package:html/dom.dart';

import '../models.dart';
import '../net.dart';
import 'engine.dart';
import 'heuristics.dart';

/// Hentai2Read. Chapter pages list their images in a script
/// (`'images' : ["/path/1.jpg", …]`) relative to hentaicdn.com, the way
/// gallery-dl reads them.
class Hentai2ReadEngine extends GenericEngine {
  Hentai2ReadEngine(super.source);

  static const String root = 'https://hentai2read.com';
  static const String cdn = 'https://hentaicdn.com/hentai';

  @override
  String get base => '$root/';

  @override
  int get maxListPages => 1000000;

  String _listUrl(int page) => '$root/hentai-list/all/any/all/last-added/$page/';

  @override
  Future<ListResult> listPage(String? url, int page) async {
    // Follow the site's own pager when we have its link; otherwise build
    // the address for this page number.
    final target = (url != null && url.startsWith(root)) ? url : _listUrl(page);
    final f = await fetch(target, referer: base);
    var items = parseH2rList(f.doc, f.url, source.id);
    if (items.isEmpty) items = findItems(f.doc, f.url, source.id);
    return ListResult(items, h2rNextPage(f.doc, f.url, page) ?? (items.isEmpty ? null : _listUrl(page + 1)));
  }

  @override
  Future<Detail> detail(Article a) async {
    final f = await fetch(a.url, referer: base);
    final chapters = parseH2rChapters(f.doc, f.url);
    return Detail(
      tags: parseH2rTags(f.doc, f.url),
      chapters: chapters.isEmpty ? [Chapter(id: a.url, title: 'Read')] : chapters,
    );
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    var url = c.id;
    // A comic opened without chapters: read its first chapter.
    if (!RegExp(r'/\d+(\.\d+)?/?$').hasMatch(Uri.parse(url).path)) {
      url = '${url.endsWith('/') ? url : '$url/'}1/';
    }
    final f = await fetch(url, referer: base);
    final images = parseH2rImages(f.body);
    if (images.isEmpty) throw SiteException('No pages found in this chapter.');
    return [for (final u in images) PageRef(u)];
  }
}

// ---------------------------------------------------------------------------
// Parsing (public for tests)

List<String> parseH2rImages(String html) {
  final m = RegExp(r"""['"]images['"]\s*:\s*(\[[^\]]*\])""").firstMatch(html);
  if (m == null) return const [];
  try {
    final list = jsonDecode(m.group(1)!) as List;
    return [
      for (final p in list)
        if (p is String && p.isNotEmpty)
          p.startsWith('http') ? p : '${Hentai2ReadEngine.cdn}${p.startsWith('/') ? '' : '/'}$p',
    ];
  } catch (_) {
    return const [];
  }
}

List<Article> parseH2rList(Document doc, String pageUrl, String sourceId) {
  final out = <Article>[];
  final seen = <String>{};
  for (final card in doc.querySelectorAll('.book-grid-item, .book-list-item, .col-xs-6.col-sm-4')) {
    final a = card.querySelector('.overlay-title a, .title a, a[href]');
    final url = absoluteUrl(pageUrl, a?.attributes['href']);
    if (url.isEmpty || !seen.add(url)) continue;
    final segs = Uri.parse(url).pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.length != 1 || segs.first == 'hentai-list') continue;
    var title = collapse(card.querySelector('.overlay-title, .title-text, h2, h3')?.text ?? a?.text ?? '');
    final img = card.querySelector('img');
    if (title.isEmpty) title = collapse(img?.attributes['alt'] ?? '');
    if (title.isEmpty) continue;
    out.add(Article(
      sourceId: sourceId,
      url: url,
      title: title,
      cover: img == null ? '' : imageUrlOf(img, pageUrl),
    ));
  }
  return out;
}

/// Labelled rows on a comic's page: "Parody", "Artist", "Content",
/// "Character", "Language", "Category" …
List<Tag> parseH2rTags(Document doc, String pageUrl) {
  const labels = {
    'parody': 'series',
    'artist': 'artist',
    'author': 'artist',
    'character': 'character',
    'characters': 'character',
    'content': 'tag',
    'category': 'tag',
    'language': 'language',
  };
  final tags = <Tag>[];
  for (final li in doc.querySelectorAll('ul.list li, ul.list-simple-mini li, .info li')) {
    final label = collapse(li.querySelector('b, strong')?.text ?? '')
        .toLowerCase()
        .replaceAll(':', '')
        .trim();
    final ns = labels[label];
    if (ns == null) continue;
    for (final a in li.querySelectorAll('a')) {
      final name = tagText(a);
      if (name.isEmpty || name == '-' || name.length > 60) continue;
      final t = Tag(ns, name);
      if (!tags.contains(t)) tags.add(t);
    }
  }
  return tags;
}

/// Chapter links (`/slug/3/`), oldest first.
List<Chapter> parseH2rChapters(Document doc, String titleUrl) {
  final slug = Uri.parse(titleUrl).pathSegments.where((s) => s.isNotEmpty).firstOrNull;
  if (slug == null) return const [];
  final re = RegExp('^/${RegExp.escape(slug)}/(\\d+(?:\\.\\d+)?)/?\$');
  final byNum = <double, Chapter>{};
  for (final a in doc.querySelectorAll('a[href]')) {
    final url = absoluteUrl(titleUrl, a.attributes['href']);
    if (url.isEmpty) continue;
    final m = re.firstMatch(Uri.parse(url).path);
    if (m == null) continue;
    final n = double.parse(m.group(1)!);
    final text = collapse(a.text);
    final existing = byNum[n];
    if (existing == null || (existing.title.startsWith('Chapter') && text.length > existing.title.length)) {
      byNum[n] = Chapter(
        id: url.endsWith('/') ? url : '$url/',
        title: text.isEmpty || text.length > 120 ? 'Chapter ${m.group(1)}' : text,
      );
    }
  }
  final nums = byNum.keys.toList()..sort();
  return [for (final n in nums) byNum[n]!];
}

/// The pager's link to the page after [page]: a rel=next / "»" / "Next"
/// link, or one whose address ends in page+1.
String? h2rNextPage(Document doc, String pageUrl, int page) {
  final links = doc.querySelectorAll('a[href]');
  for (final a in links) {
    final rel = a.attributes['rel'] ?? '';
    final text = collapse(a.text).toLowerCase();
    final inPager = a.parent?.parent?.classes.contains('pagination') == true ||
        a.parent?.classes.contains('pagination') == true;
    if (rel.contains('next') || (inPager && (text == '»' || text == '›' || text.startsWith('next')))) {
      final u = absoluteUrl(pageUrl, a.attributes['href']);
      if (u.isNotEmpty && u != pageUrl) return u;
    }
  }
  for (final a in links) {
    final href = a.attributes['href'] ?? '';
    if (!href.contains('hentai-list')) continue;
    if (RegExp('/${page + 1}/?(?:[?#].*)?\$').hasMatch(href)) return absoluteUrl(pageUrl, href);
  }
  return null;
}
