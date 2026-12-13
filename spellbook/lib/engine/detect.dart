import 'package:html/dom.dart';

import '../models.dart';
import '../net.dart';
import '../store.dart';
import 'e621.dart';
import 'engine.dart';
import 'manhwa18.dart';
import 'heuristics.dart';
import 'imhentai.dart';

/// What adding a site found, to show the user.
class DetectResult {
  const DetectResult(this.source, this.firstPage, this.sample);
  final SourceConfig source;
  final List<Article> firstPage;
  final Detail? sample;
}

const _listWords = [
  'manga list',
  'manga-list',
  'mangalist',
  'all manga',
  'all comics',
  'comic list',
  'comics',
  'directory',
  'browse',
  'catalog',
  'library',
  'series',
  'az-list',
  'a-z',
  'latest',
  'manga',
  'manhwa',
  'webtoon',
  'popular',
];

String _normalize(String input) {
  var s = input.trim();
  if (!s.contains('://')) s = 'https://$s';
  final u = Uri.parse(s);
  return u.path.isEmpty ? '$s/' : s;
}

/// Works out how to read a site from just its address.
Future<DetectResult> detectSite(String input) async {
  final url = _normalize(input);
  final uri = Uri.parse(url);
  final id = newId('src');

  if (normHost(uri.host).endsWith('mangadex.org')) {
    final s = SourceConfig(
      id: id,
      name: 'MangaDex',
      url: 'https://mangadex.org/',
      engine: 'mangadex',
      profile: {'lang': 'en'},
    );
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('MangaDex returned no comics.');
    return DetectResult(s, first.items, null);
  }

  if (normHost(uri.host) == 'e-hentai.org' || normHost(uri.host) == 'g.e-hentai.org') {
    final s = SourceConfig(id: id, name: 'E-Hentai', url: 'https://e-hentai.org/', engine: 'ehentai');
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('E-Hentai returned no galleries.');
    return DetectResult(s, first.items, null);
  }
  if (normHost(uri.host) == 'hentai2read.com') {
    final s = SourceConfig(id: id, name: 'Hentai2Read', url: 'https://hentai2read.com/', engine: 'hentai2read');
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('Hentai2Read returned no comics.');
    return DetectResult(s, first.items, null);
  }
  if (normHost(uri.host).endsWith('luscious.net')) {
    final s = SourceConfig(id: id, name: 'Luscious', url: 'https://members.luscious.net/', engine: 'luscious');
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('Luscious returned no albums.');
    return DetectResult(s, first.items, null);
  }
  if (normHost(uri.host) == 'hitomi.la') {
    final s = SourceConfig(id: id, name: 'Hitomi', url: 'https://hitomi.la/', engine: 'hitomi');
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('Hitomi returned no comics.');
    return DetectResult(s, first.items, null);
  }
  if (normHost(uri.host) == 'nhentai.net') {
    final s = SourceConfig(id: id, name: 'nhentai', url: 'https://nhentai.net/', engine: 'nhentai');
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('nhentai returned no comics.');
    return DetectResult(s, first.items, null);
  }
  if (normHost(uri.host) == 'multporn.net') {
    final s = SourceConfig(id: id, name: 'MultPorn', url: 'https://multporn.net/', engine: 'multporn');
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('MultPorn returned no comics.');
    return DetectResult(s, first.items, null);
  }
  if (normHost(uri.host).endsWith('8muses.com')) {
    final s = SourceConfig(id: id, name: '8muses', url: 'https://comics.8muses.com/', engine: 'eightmuses');
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('8muses returned no comics.');
    return DetectResult(s, first.items, null);
  }
  if (normHost(uri.host) == Manhwa18Engine.host || normHost(uri.host) == E621Engine.host) {
    final e621 = normHost(uri.host) == E621Engine.host;
    final s = SourceConfig(
        id: id,
        name: e621 ? 'e621 Comics' : 'Manhwa18',
        url: e621 ? 'https://e621.net/' : 'https://manhwa18.cc/',
        engine: e621 ? 'e621' : 'manhwa18');
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('${s.name} returned no comics.');
    return DetectResult(s, first.items, null);
  }
  if (normHost(uri.host) == 'allporncomic.com') {
    final s = SourceConfig(id: id, name: 'AllPornComic', url: 'https://allporncomic.com/', engine: 'madara');
    final first = await createEngine(s).listPage(null, 1);
    if (first.items.isEmpty) throw SiteException('AllPornComic returned no comics.');
    return DetectResult(s, first.items, null);
  }
  if (normHost(uri.host) == 'exhentai.org') {
    throw SiteException('ExHentai needs a logged-in account, which this app does not support. Add e-hentai.org instead.');
  }

  final f = await fetch(url);
  final doc = f.doc;
  final finalUri = Uri.parse(f.url);
  final base = '${finalUri.scheme}://${finalUri.authority}/';
  final name = siteNameFrom(doc, normHost(finalUri.host));
  final lower = f.body.toLowerCase();

  Future<DetectResult?> tryEngine(SourceConfig s) async {
    try {
      final first = await createEngine(s).listPage(null, 1);
      if (first.items.length < 2) return null;
      Detail? sample;
      try {
        sample = await createEngine(s).detail(first.items.first);
      } catch (_) {}
      return DetectResult(s, first.items, sample);
    } catch (_) {
      return null;
    }
  }

  // Known WordPress manga themes first.
  if (lower.contains('wp-manga') || lower.contains('madara')) {
    final r = await tryEngine(SourceConfig(id: id, name: name, url: base, engine: 'madara'));
    if (r != null) return r;
  }
  if (lower.contains('ts_reader') ||
      lower.contains('mangastream') ||
      lower.contains('themesia') ||
      lower.contains('class="bsx"')) {
    final path = _themesiaPath(doc, f.url) ?? 'manga';
    final r = await tryEngine(SourceConfig(
        id: id, name: name, url: base, engine: 'themesia', profile: {'mangaPath': path}));
    if (r != null) return r;
  }

  // Generic: the page itself, or a "list of all comics" page linked from it.
  final candidates = <String>[f.url];
  for (final a in doc.querySelectorAll('a[href]')) {
    final href = absoluteUrl(f.url, a.attributes['href']);
    if (href.isEmpty || candidates.contains(href)) continue;
    if (!sameSite(Uri.parse(href), finalUri)) continue;
    final text = '${collapse(a.text)} ${Uri.parse(href).path}'.toLowerCase();
    if (_listWords.any(text.contains)) candidates.add(href);
    if (candidates.length >= 8) break;
  }

  DetectResult? best;
  var bestScore = 0;
  for (final c in candidates) {
    try {
      final page = c == f.url ? f : await fetch(c, referer: base);
      final items = findItems(page.doc, page.url, id);
      final next = findNextUrl(page.doc, page.url);
      final score = items.length + (next != null ? 15 : 0) + (c == f.url ? 2 : 0);
      if (items.length >= 3 && score > bestScore) {
        bestScore = score;
        final template = _templateFor(page.url);
        best = DetectResult(
          SourceConfig(
            id: id,
            name: name,
            url: base,
            engine: 'generic',
            profile: {
              'listUrl': page.url,
              if (template != null) 'pageTemplate': template,
            },
          ),
          items,
          null,
        );
        if (items.length >= 12 && next != null) break;
      }
    } catch (_) {}
  }
  if (best == null) {
    throw SiteException(
        "Couldn't find a list of comics on this site. Try adding the address of the site's page "
        'that lists all its comics (often called "Manga list", "Directory" or "Browse").');
  }
  final chosen = best.source;
  upgradeEngine(chosen);
  Detail? sample;
  try {
    sample = await createEngine(chosen).detail(best.firstPage.first);
  } catch (_) {}
  return DetectResult(chosen, best.firstPage, sample);
}

/// Switches a site added with an older version to its dedicated engine.
/// Returns true when it changed.
bool upgradeEngine(SourceConfig s) {
  final host = normHost(Uri.tryParse(s.url)?.host ?? '');
  String? engine;
  if (ImhentaiEngine.hosts.contains(host)) engine = 'imhentai';
  if (host == 'hentai2read.com') engine = 'hentai2read';
  if (host == 'e-hentai.org') engine = 'ehentai';
  if (host.endsWith('luscious.net')) engine = 'luscious';
  if (host == 'multporn.net') engine = 'multporn';
  if (host == 'nhentai.net') engine = 'nhentai';
  if (host == 'hitomi.la') engine = 'hitomi';
  if (host.endsWith('8muses.com')) engine = 'eightmuses';
  if (host == 'allporncomic.com' || host == 'toonily.com') engine = 'madara';
  if (host == Manhwa18Engine.host) engine = 'manhwa18';
  if (host == E621Engine.host) engine = 'e621';
  if (engine == null || s.engine == engine) return false;
  s.engine = engine;
  if (engine == 'luscious') s.url = 'https://members.luscious.net/';
  if (engine == 'hentai2read') s.url = 'https://hentai2read.com/';
  if (engine == 'eightmuses') s.url = 'https://comics.8muses.com/';
  if (engine == 'nhentai') s.url = 'https://nhentai.net/';
  // Start its index over with the new engine.
  for (final k in ['listDone', 'nextUrl', 'page', 'lastUpdate']) {
    s.profile.remove(k);
  }
  return true;
}

String? _themesiaPath(Document doc, String pageUrl) {
  for (final a in doc.querySelectorAll('.bsx a, .bs a')) {
    final u = Uri.tryParse(absoluteUrl(pageUrl, a.attributes['href']));
    final segs = u?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const <String>[];
    if (segs.length >= 2) return segs.first;
  }
  return null;
}

/// For list pages without a "next" link but with a page number in the
/// address, a template with `{page}`.
String? _templateFor(String url) {
  final t = pageNumberUrl(url, 999999);
  return t?.replaceAll('999999', '{page}');
}
