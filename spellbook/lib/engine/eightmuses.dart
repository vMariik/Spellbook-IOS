import 'dart:convert';

import '../models.dart';
import '../net.dart';
import '../query.dart';
import 'engine.dart';

/// 8muses (comics.8muses.com). Every page carries its data as obfuscated
/// JSON in <script id="ractive-public"> (read the way gallery-dl does).
/// Albums nest: artist → comic → issue. An album with pictures is a comic;
/// the index walks the tree from the top to find them all.
class EightMusesEngine extends SiteEngine {
  EightMusesEngine(super.source);

  static const String root = 'https://comics.8muses.com';

  @override
  bool get needsDetail => false; // tags come with each comic while listing

  @override
  bool get canWebSearch => true;

  @override
  Map<String, String> get imageHeaders => {...super.imageHeaders, 'Referer': '$root/'};

  @override
  String siteUrl(Article a) => a.url;

  // Album pages read during this run, by address.
  final Map<String, Map<String, dynamic>> _cache = {};

  static String albumUrl(String permalink, [int page = 1]) {
    final base = permalink.isEmpty ? '$root/comics' : '$root/comics/album/$permalink';
    return page <= 1 ? base : '$base/$page';
  }

  Future<Map<String, dynamic>> _data(String url) async {
    final have = _cache[url];
    if (have != null) return have;
    final f = await fetch(url, referer: '$root/');
    final d = eightMusesData(f.body);
    if (_cache.length > 64) _cache.clear();
    _cache[url] = d;
    return d;
  }

  /// State: a JSON stack of [permalink, page, next album index].
  @override
  Future<ListResult> listPage(String? url, int page) async {
    List<List<dynamic>> stack;
    try {
      stack = url == null
          ? [
              ['', 1, 0]
            ]
          : [for (final f in jsonDecode(url) as List) List<dynamic>.from(f as List)];
    } catch (_) {
      stack = [
        ['', 1, 0]
      ];
    }
    final found = <Article>[];
    var fetches = 0;
    while (stack.isNotEmpty && found.length < 12 && fetches < 60) {
      final top = stack.last;
      final path = top[0] as String;
      final pg = (top[1] as num).toInt();
      final i = (top[2] as num).toInt();
      final d = await _data(albumUrl(path, pg));
      final albums = (d['albums'] as List?) ?? const [];
      if (i >= albums.length) {
        final pages = (d['pages'] as num?)?.toInt() ?? 1;
        if (pg < pages && albums.isNotEmpty) {
          stack[stack.length - 1] = [path, pg + 1, 0];
        } else {
          stack.removeLast();
        }
        continue;
      }
      stack[stack.length - 1] = [path, pg, i + 1];
      final child = (albums[i] as Map)['permalink']?.toString() ?? '';
      if (child.isEmpty || ((albums[i] as Map)['isPrivate'] == true)) continue;
      Map<String, dynamic> cd;
      try {
        fetches++;
        cd = await _data(albumUrl(child));
      } on CloudflareException {
        rethrow;
      } catch (_) {
        continue;
      }
      final pics = (cd['pictures'] as List?) ?? const [];
      if (pics.isNotEmpty) {
        found.add(eightMusesArticle(cd, source.id));
      } else if (((cd['albums'] as List?) ?? const []).isNotEmpty) {
        stack.add([child, 1, 0]);
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (found.isEmpty && stack.isEmpty) return const ListResult([], null);
    return ListResult(found, stack.isEmpty ? null : jsonEncode(stack));
  }

  /// New and changed albums come from the sitemap (each album with its
  /// last-changed date), so an update doesn't walk the whole tree.
  @override
  bool get updateListsChanges => true;

  @override
  Future<ListResult> updatePage(String? url, int page, DateTime since) async {
    List<String> todo;
    if (url == null) {
      final idx = await fetch('$root/sitemap/index.xml', referer: '$root/');
      final maps = [
        for (final m in RegExp(r'<loc>([^<]+)</loc>').allMatches(idx.body))
          if (RegExp(r'/sitemap/\d+\.xml$').hasMatch(m.group(1)!)) m.group(1)!,
      ];
      final cutoff = since.subtract(const Duration(days: 2));
      final changed = <String>{};
      for (final map in maps.isEmpty ? ['$root/sitemap/1.xml'] : maps) {
        final f = await fetch(map, referer: '$root/');
        changed.addAll(eightMusesChanged(f.body, cutoff));
      }
      todo = changed.toList();
    } else {
      todo = [for (final p in jsonDecode(url) as List) p.toString()];
    }
    final found = <Article>[];
    var i = 0;
    for (; i < todo.length && i < 12; i++) {
      try {
        final d = await _data(albumUrl(todo[i]));
        if (((d['pictures'] as List?) ?? const []).isNotEmpty) found.add(eightMusesArticle(d, source.id));
      } on CloudflareException {
        rethrow;
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    final rest = todo.sublist(i);
    return ListResult(found, rest.isEmpty ? null : jsonEncode(rest));
  }

  @override
  Future<ListResult> webSearch(String query, String? url) async {
    if (url != null) return const ListResult([], null);
    String target;
    final tag = parseQuery(query).where((t) =>
        !t.exclude && (t.ns == 'tag' || t.ns == 'female' || t.ns == 'male')).firstOrNull;
    final words = plainWords(query);
    if (words.isNotEmpty) {
      target = '$root/search?q=${Uri.encodeQueryComponent(words)}';
    } else if (tag != null) {
      target = '$root/comics/tag/${tag.value.toLowerCase().replaceAll(RegExp(r'[\s_]+'), '-')}';
    } else {
      return const ListResult([], null);
    }
    final d = await _data(target);
    return ListResult([
      for (final a in (d['albums'] as List?) ?? const [])
        if ((a as Map)['permalink'] != null)
          Article(
            sourceId: source.id,
            url: albumUrl(a['permalink'].toString()),
            title: eightMusesTitle(a['permalink'].toString(), a['displayName']?.toString() ?? ''),
            cover: eightMusesCover(a),
          ),
    ], null);
  }

  @override
  Future<Detail> detail(Article a) async {
    final d = await _data(a.url);
    final pics = (d['pictures'] as List?) ?? const [];
    if (pics.isNotEmpty) {
      return Detail(
        tags: eightMusesArticle(d, source.id).tags,
        chapters: [Chapter(id: a.url, title: 'Read')],
        pageCount: pics.length,
      );
    }
    // A series album: its issues are the chapters.
    final chapters = <Chapter>[];
    var pg = 1;
    while (true) {
      final pd = pg == 1 ? d : await _data('${a.url}/$pg');
      for (final c in (pd['albums'] as List?) ?? const []) {
        final perm = (c as Map)['permalink']?.toString();
        if (perm == null) continue;
        chapters.add(Chapter(id: albumUrl(perm), title: c['displayName']?.toString() ?? perm));
      }
      final pages = (pd['pages'] as num?)?.toInt() ?? 1;
      if (pg >= pages || pg > 20) break;
      pg++;
    }
    final parents = (d['parents'] as List?) ?? const [];
    return Detail(
      tags: [
        if (parents.isNotEmpty) Tag('artist', eightMusesArtist((parents.first as Map)['displayName'].toString()))
        else if (d['album'] is Map) Tag('artist', eightMusesArtist((d['album']['displayName'] ?? '').toString())),
      ],
      chapters: chapters,
    );
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final out = <PageRef>[];
    var pg = 1;
    while (true) {
      final d = await _data(pg == 1 ? c.id : '${c.id}/$pg');
      final pics = (d['pictures'] as List?) ?? const [];
      for (final p in pics) {
        final uri = (p as Map)['publicUri']?.toString();
        if (uri != null && uri.isNotEmpty) out.add(PageRef('$root/image/fl/$uri.jpg'));
      }
      final pages = (d['pages'] as num?)?.toInt() ?? 0;
      if (pics.isEmpty || pg >= pages || pg > 30) break;
      pg++;
    }
    if (out.isEmpty) throw SiteException('No pages found in this album.');
    return out;
  }
}

// ---------------------------------------------------------------------------
// Parsing (public for tests)

/// The page's data: the ractive-public script, unscrambled.
Map<String, dynamic> eightMusesData(String html) {
  final m = RegExp(r'<script id="ractive-public"[^>]*>([\s\S]*?)</script>').firstMatch(html);
  if (m == null) throw SiteException('8muses changed its page layout.');
  var s = _unescape(m.group(1)!.trim());
  if (s.startsWith('!')) s = s.substring(1);
  final b = StringBuffer();
  for (final c in s.codeUnits) {
    b.writeCharCode(c >= 33 && c <= 126 ? 33 + (c + 14) % 94 : c);
  }
  return jsonDecode(b.toString()) as Map<String, dynamic>;
}

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'")
    .replaceAll('&amp;', '&');

String eightMusesCover(Map a) {
  final uri = (a['cover'] is Map) ? a['cover']['publicUri']?.toString() : null;
  return uri == null || uri.isEmpty ? '' : '${EightMusesEngine.root}/image/th/$uri.jpg';
}

/// "Artist/Series/Issue-3" + "Issue 3" → "Series - Issue 3" (the artist
/// becomes a tag, not part of the title).
String eightMusesTitle(String permalink, String name) {
  final parts = permalink.split('/');
  final middle = parts.length > 2
      ? parts.sublist(1, parts.length - 1).map((p) => p.replaceAll('-', ' ')).toList()
      : <String>[];
  final title = name.isEmpty ? parts.last.replaceAll('-', ' ') : name;
  if (middle.isEmpty) return title;
  final series = middle.join(' - ');
  if (title.toLowerCase().startsWith(middle.last.toLowerCase())) {
    return [...middle.sublist(0, middle.length - 1), title].join(' - ');
  }
  return '$series - $title';
}

/// A comic (an album with pictures) from its page data.
Article eightMusesArticle(Map<String, dynamic> d, String sourceId) {
  final album = (d['album'] as Map?) ?? const {};
  final perm = album['permalink']?.toString() ?? '';
  var parents = [
    for (final p in (d['parents'] as List?) ?? const []) (p as Map)['displayName']?.toString() ?? '',
  ];
  // Collections and publishers hold one folder per artist: the artist is
  // the next level down.
  String? group;
  var english = false;
  if (parents.length >= 2 && eightMusesCollection(parents.first)) {
    final top = parents.first.toLowerCase();
    english = top.contains('english');
    if (!top.contains('various') && !top.contains('collection') && !top.contains('hentai and manga')) {
      group = eightMusesArtist(parents.first);
    }
    parents = parents.sublist(1);
  }
  final name = (album['displayName'] ?? '').toString();
  final artwork = RegExp(r'^(artwork|pin-?ups?|sketch|gallery|illustrations?)', caseSensitive: false)
      .hasMatch(name);
  final pics = (d['pictures'] as List?) ?? const [];
  final coverUri = pics.isEmpty ? null : (pics.first as Map)['publicUri']?.toString();
  final tags = <Tag>[
    if (parents.isNotEmpty && parents.first.isNotEmpty) Tag('artist', eightMusesArtist(parents.first)),
    if (group != null) Tag('group', group),
    if (english) const Tag('language', 'english'),
    if (parents.length >= 2) Tag('series', parents[1].toLowerCase()),
    if (artwork) const Tag('type', 'image set'),
    for (final t in (d['tags'] as List?) ?? const [])
      if (((t as Map)['displayName'] ?? t['slug'])?.toString().isNotEmpty == true)
        Tag('tag', (t['displayName'] ?? t['slug']).toString().toLowerCase()),
  ];
  return Article(
    sourceId: sourceId,
    url: EightMusesEngine.albumUrl(perm),
    title: eightMusesTitle(perm, album['displayName']?.toString() ?? ''),
    cover: coverUri == null ? '' : '${EightMusesEngine.root}/image/th/$coverUri.jpg',
    tags: tags,
  );
}

/// Top-level folders that hold many artists rather than being one.
bool eightMusesCollection(String name) {
  final n = name.toLowerCase().trim();
  return n.endsWith('collection') ||
      n.endsWith('collections') ||
      const {
        'various authors',
        'hentai and manga english',
        'renderotica comics',
        '8muses comics',
        'affect3d comics',
        'y3df - your3dfantasy.com comics',
        'fansadox comics',
        'kirtu.com comics',
        'slipshine comics',
        'palcomix comics',
        'allporncomics.com comics',
      }.contains(n);
}

/// "MilfToon Comics" → "milftoon": the folder name without the "Comics" suffix.
String eightMusesArtist(String folder) {
  final n = folder.toLowerCase().replaceAll(RegExp(r'\s+(comics?|comix|collection)$'), '').trim();
  return n.isEmpty ? folder.toLowerCase() : n;
}

/// Album permalinks in a sitemap changed on or after [cutoff].
List<String> eightMusesChanged(String xml, DateTime cutoff) {
  final out = <String>[];
  for (final m in RegExp(r'<url><loc>[^<]*?/album/([^<]+)</loc>\s*<lastmod>([^<]+)</lastmod>').allMatches(xml)) {
    final when = DateTime.tryParse(m.group(2)!);
    if (when != null && !when.isBefore(cutoff)) out.add(Uri.decodeFull(m.group(1)!));
  }
  return out;
}
