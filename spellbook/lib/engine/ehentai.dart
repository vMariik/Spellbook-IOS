import 'dart:async';
import 'dart:convert';

import 'package:html/dom.dart';

import '../models.dart';
import '../net.dart';
import '../query.dart';
import '../store.dart';
import 'engine.dart';
import 'heuristics.dart';

/// E-Hentai galleries. List pages already carry every gallery's full,
/// namespaced tags (`female:…`, `artist:…`), so comic pages don't have to
/// be opened while indexing. The site's own search is used for web search.
class EHentaiEngine extends SiteEngine {
  EHentaiEngine(super.source);

  static const String home = 'https://e-hentai.org/';

  /// Compact list layout (shows tags) and no content-warning page.
  static const Map<String, String> _cookies = {'Cookie': 'sl=dm_l; nw=1'};

  @override
  String get base => home;

  @override
  bool get needsDetail => false;

  @override
  int get maxListPages => 400; // newest ~10,000 galleries; search covers the rest

  @override
  bool get canWebSearch => true;

  /// E-Hentai's category filter: with Comics Only, hide Misc, Artist CG,
  /// Game CG, Image Set, Cosplay and Asian Porn (1+8+16+32+64+128).
  String get _cats => store.comicsOnly ? 'f_cats=249' : '';

  @override
  Future<ListResult> listPage(String? url, int page) async {
    final f = await fetch(url ?? (_cats.isEmpty ? home : '$home?$_cats'), referer: home, headers: _cookies);
    return ListResult(await _withFullTags(parseEhList(f.doc, f.url, source.id)), parseEhNext(f.doc));
  }

  @override
  Future<ListResult> webSearch(String query, String? url) async {
    final q = Uri.encodeQueryComponent(ehSearchText(query));
    final target = url ?? '$home?f_search=$q${_cats.isEmpty ? '' : '&$_cats'}';
    final f = await fetch(target, referer: home, headers: _cookies);
    return ListResult(await _withFullTags(parseEhList(f.doc, f.url, source.id)), parseEhNext(f.doc));
  }

  /// Replaces list-page tags with the complete set from E-Hentai's API
  /// (gdata, up to 25 galleries per request). Keeps the list's tags if the
  /// API doesn't answer.
  Future<List<Article>> _withFullTags(List<Article> items) async {
    final ids = <List<Object>>[];
    for (final a in items) {
      final m = RegExp(r'/g/(\d+)/([0-9a-f]+)').firstMatch(a.url);
      if (m != null) ids.add([int.parse(m.group(1)!), m.group(2)!]);
    }
    if (ids.isEmpty) return items;
    final full = <String, List<Tag>>{};
    try {
      for (var i = 0; i < ids.length; i += 25) {
        final text = await postJson('https://api.e-hentai.org/api.php', {
          'method': 'gdata',
          'gidlist': ids.sublist(i, i + 25 > ids.length ? ids.length : i + 25),
          'namespace': 1,
        });
        full.addAll(parseEhGdata(text));
      }
    } catch (_) {
      return items;
    }
    return [
      for (final a in items)
        if (full[_gid(a.url)] case final tags?)
          Article(sourceId: a.sourceId, url: a.url, title: a.title, cover: a.cover, tags: tags)
        else
          a,
    ];
  }

  String _gid(String url) => RegExp(r'/g/(\d+)/').firstMatch(url)?.group(1) ?? '';

  @override
  Future<Detail> detail(Article a) async {
    final f = await fetch(a.url, referer: home, headers: _cookies);
    final doc = f.doc;
    final tags = parseEhTags(doc);
    final category = collapse(doc.querySelector('#gdc .cs, #gdc div')?.text ?? '').toLowerCase();
    if (category.isNotEmpty) tags.add(Tag('type', category));
    return Detail(tags: tags, chapters: [Chapter(id: a.url, title: 'Read')], pageCount: ehPageCount(doc));
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final gallery = c.id.split('?').first;
    final first = await fetch('$gallery?p=0', referer: home, headers: _cookies);
    final links = parseEhThumbLinks(first.doc, first.url);
    if (links.isEmpty) throw SiteException('No pages found in this gallery.');
    final total = ehPageCount(first.doc) ?? links.length;
    final perPage = links.length;
    final thumbPages = (total + perPage - 1) ~/ perPage;
    for (var p = 1; p < thumbPages && p < 200; p++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final f = await fetch('$gallery?p=$p', referer: gallery, headers: _cookies);
      final more = parseEhThumbLinks(f.doc, f.url);
      if (more.isEmpty) break;
      links.addAll(more.where((u) => !links.contains(u)));
    }
    return [for (final u in links) PageRef(u, isHtml: true)];
  }

  @override
  Future<String> resolvePage(PageRef p) async {
    if (!p.isHtml) return p.url;
    final f = await fetch(p.url, referer: home, headers: _cookies);
    final src = f.doc.querySelector('#img')?.attributes['src'] ?? '';
    if (src.isEmpty) throw SiteException('No image on this page.');
    return src;
  }
}

// ---------------------------------------------------------------------------
// Parsing (public for tests)

/// E-Hentai namespaces → the app's namespaces. Null = not kept.
String? ehNamespace(String ns) => switch (ns) {
      'parody' => 'series',
      'cosplayer' => 'artist',
      'reclass' => null,
      'temp' => 'tag',
      'female' || 'male' || 'mixed' || 'other' || 'language' || 'character' || 'group' ||
      'artist' =>
        ns,
      _ => 'tag',
    };

Tag? ehTag(String raw) {
  final s = raw.trim().replaceAll('_', ' ').toLowerCase();
  if (s.isEmpty) return null;
  final colon = s.indexOf(':');
  if (colon < 0) return Tag('other', s);
  final ns = ehNamespace(s.substring(0, colon));
  final name = s.substring(colon + 1).trim();
  if (ns == null || name.isEmpty) return null;
  return Tag(ns, name);
}

List<Article> parseEhList(Document doc, String pageUrl, String sourceId) {
  final out = <Article>[];
  final seen = <String>{};
  for (final a in doc.querySelectorAll('a[href*="/g/"]')) {
    final url = absoluteUrl(pageUrl, a.attributes['href']);
    if (!RegExp(r'/g/\d+/[0-9a-f]+/?$').hasMatch(url) || !seen.add(url)) continue;
    // The row (compact/extended/minimal) or card (thumbnail layout).
    Element? row = a.parent;
    while (row != null && row.localName != 'tr' && !row.classes.contains('gl1t')) {
      row = row.parent;
    }
    final scope = row ?? a;
    var title = collapse(scope.querySelector('.glink')?.text ?? a.text);
    if (title.isEmpty) {
      title = collapse(scope.querySelector('img')?.attributes['title'] ?? '');
    }
    if (title.isEmpty) continue;
    var cover = '';
    final img = scope.querySelector('.glthumb img, .gl3t img, .gl1e img, img');
    if (img != null) cover = imageUrlOf(img, pageUrl);
    final tags = <Tag>{};
    for (final t in scope.querySelectorAll('.gt[title], .gtl[title], .gtw[title]')) {
      final tag = ehTag(t.attributes['title'] ?? '');
      if (tag != null) tags.add(tag);
    }
    final category = collapse(scope.querySelector('.cn, .cs')?.text ?? '').toLowerCase();
    if (category.isNotEmpty) tags.add(Tag('type', category));
    final uploader = collapse(scope.querySelector('a[href*="/uploader/"]')?.text ?? '');
    if (uploader.isNotEmpty) tags.add(Tag('uploader', uploader.toLowerCase()));
    out.add(Article(
      sourceId: sourceId,
      url: url,
      title: title,
      cover: cover,
      tags: tags.toList(),
    ));
  }
  return out;
}

/// gid → tags (with category and uploader) from an api.php gdata answer.
Map<String, List<Tag>> parseEhGdata(String json) {
  final out = <String, List<Tag>>{};
  final data = jsonDecode(json);
  if (data is! Map || data['gmetadata'] is! List) return out;
  for (final g in data['gmetadata'] as List) {
    if (g is! Map || g['gid'] == null || g['error'] != null) continue;
    final tags = <Tag>[];
    for (final t in (g['tags'] as List?) ?? const []) {
      final tag = ehTag(t.toString());
      if (tag != null && !tags.contains(tag)) tags.add(tag);
    }
    final cat = (g['category'] ?? '').toString().trim().toLowerCase();
    if (cat.isNotEmpty) tags.add(Tag('type', cat));
    final up = (g['uploader'] ?? '').toString().trim().toLowerCase();
    if (up.isNotEmpty) tags.add(Tag('uploader', up));
    out[g['gid'].toString()] = tags;
  }
  return out;
}

String? parseEhNext(Document doc) {
  final a = doc.querySelector('a#dnext, a#unext');
  final href = a?.attributes['href'];
  return (href == null || href.isEmpty) ? null : href;
}

List<Tag> parseEhTags(Document doc) {
  final tags = <Tag>[];
  for (final a in doc.querySelectorAll('#taglist a[id^="ta_"]')) {
    final tag = ehTag(a.id.substring(3));
    if (tag != null && !tags.contains(tag)) tags.add(tag);
  }
  return tags;
}

List<String> parseEhThumbLinks(Document doc, String pageUrl) {
  final out = <String>[];
  for (final a in doc.querySelectorAll('#gdt a[href*="/s/"]')) {
    final u = absoluteUrl(pageUrl, a.attributes['href']);
    if (u.isNotEmpty && !out.contains(u)) out.add(u);
  }
  return out;
}

int? ehPageCount(Document doc) {
  final text = doc.querySelector('#gdd')?.text ?? '';
  final m = RegExp(r'Length:\s*(\d+)\s*page').firstMatch(text);
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// The app's search → E-Hentai search text:
/// `tag:x` → `"x$"`, `female:big_breasts` → `female:"big breasts$"`,
/// `series:x` → `parody:"x$"`, `-…` kept as exclusion.
String ehSearchText(String query) {
  final parts = <String>[];
  for (final t in parseQuery(query)) {
    final neg = t.exclude ? '-' : '';
    if (t.ns == null) {
      parts.add('$neg${t.value.contains(' ') ? '"${t.value}"' : t.value}');
      continue;
    }
    switch (t.ns) {
      case 'source':
      case 'type':
        continue;
      case 'tag':
        parts.add('$neg"${t.value}\$"');
      case 'series':
        parts.add('${neg}parody:"${t.value}\$"');
      default:
        parts.add('$neg${t.ns}:"${t.value}\$"');
    }
  }
  return parts.join(' ');
}
