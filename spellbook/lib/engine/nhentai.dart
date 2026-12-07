import '../models.dart';
import '../net.dart';
import '../query.dart';
import 'engine.dart';

/// nhentai, read through its public JSON API (nhentai.net/api/v2), which
/// isn't behind Cloudflare and carries no ads.
///
/// * List: /galleries?page=N&per_page=100 (newest first). Each gallery
///   lists tag ids; those are turned into names with /tags/ids (100 at a
///   time, remembered for the rest of the run).
/// * Gallery: /galleries/{id} has the pages at full size on i1–i4.nhentai.net.
class NhentaiEngine extends SiteEngine {
  NhentaiEngine(super.source);

  static const String root = 'https://nhentai.net';
  static const String api = '$root/api/v2';

  @override
  String get base => '$root/';

  @override
  bool get needsDetail => false; // tags come with the list

  @override
  bool get canWebSearch => true;

  @override
  int get maxListPages => 1000000;

  @override
  String siteUrl(Article a) => a.url;

  final Map<int, Tag> _tags = {};
  List<String> _images = const ['https://i1.nhentai.net', 'https://i2.nhentai.net'];
  List<String> _thumbs = const ['https://t1.nhentai.net', 'https://t2.nhentai.net'];
  bool _cdnRead = false;

  Map<String, String> get _headers => {'User-Agent': browserUserAgent, 'Accept': 'application/json'};

  Future<void> _cdn() async {
    if (_cdnRead) return;
    _cdnRead = true;
    try {
      final c = await fetchJson('$api/cdn', headers: _headers);
      final i = [for (final s in (c['image_servers'] as List? ?? const [])) s.toString()];
      final t = [for (final s in (c['thumb_servers'] as List? ?? const [])) s.toString()];
      if (i.isNotEmpty) _images = i;
      if (t.isNotEmpty) _thumbs = t;
    } catch (_) {}
  }

  String _server(List<String> servers, int id) => servers[id % servers.length];

  /// Names for tag ids not seen yet this run.
  Future<void> _resolve(Iterable<int> ids) async {
    final missing = ids.where((i) => !_tags.containsKey(i)).toSet().toList();
    for (var i = 0; i < missing.length; i += 100) {
      final chunk = missing.sublist(i, i + 100 > missing.length ? missing.length : i + 100);
      final list = await fetchJsonAny('$api/tags/ids?ids=${chunk.join(',')}', headers: _headers);
      if (list is! List) continue;
      for (final t in list) {
        final tag = nhentaiTag(t as Map);
        if (tag != null) _tags[(t['id'] as num).toInt()] = tag;
      }
    }
  }

  Future<List<Article>> _articles(List results) async {
    await _cdn();
    await _resolve([
      for (final g in results)
        for (final id in ((g as Map)['tag_ids'] as List? ?? const [])) (id as num).toInt(),
    ]);
    return [
      for (final g in results)
        nhentaiArticle(
          g as Map,
          source.id,
          [
            for (final id in (g['tag_ids'] as List? ?? const []))
              if (_tags[(id as num).toInt()] != null) _tags[id.toInt()]!,
          ],
          _server(_thumbs, (g['id'] as num).toInt()),
        ),
    ];
  }

  @override
  Future<ListResult> listPage(String? url, int page) async {
    final d = await fetchJson('$api/galleries?page=$page&per_page=100', headers: _headers);
    final results = d['result'] as List? ?? const [];
    final pages = (d['num_pages'] as num?)?.toInt() ?? 0;
    final items = await _articles(results);
    return ListResult(items, page < pages ? '$api/galleries?page=${page + 1}' : null);
  }

  @override
  Future<ListResult> webSearch(String query, String? url) async {
    var page = 1;
    if (url != null) page = int.tryParse(Uri.parse(url).queryParameters['page'] ?? '') ?? 1;
    final q = nhentaiQuery(query);
    if (q.isEmpty) return const ListResult([], null);
    final d = await fetchJson('$api/search?query=${Uri.encodeQueryComponent(q)}&page=$page',
        headers: _headers);
    final results = d['result'] as List? ?? const [];
    final pages = (d['num_pages'] as num?)?.toInt() ?? 0;
    return ListResult(await _articles(results),
        page < pages && page < 10 ? '$api/search?page=${page + 1}' : null);
  }

  Future<Map<String, dynamic>> _gallery(Article a) {
    final id = RegExp(r'/g/(\d+)').firstMatch(a.url)?.group(1) ?? '';
    return fetchJson('$api/galleries/$id', headers: _headers);
  }

  @override
  Future<Detail> detail(Article a) async {
    final g = await _gallery(a);
    return Detail(
      tags: [
        for (final t in (g['tags'] as List? ?? const []))
          if (nhentaiTag(t as Map) != null) nhentaiTag(t)!,
      ],
      chapters: [Chapter(id: a.url, title: 'Read')],
      pageCount: (g['num_pages'] as num?)?.toInt(),
    );
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    await _cdn();
    final g = await _gallery(Article(sourceId: source.id, url: c.id, title: ''));
    final id = (g['id'] as num?)?.toInt() ?? 0;
    final server = _server(_images, id);
    final out = [
      for (final p in (g['pages'] as List? ?? const []))
        if ((p as Map)['path'] != null) PageRef('$server/${p['path']}'),
    ];
    if (out.isEmpty) throw SiteException('No pages found in this gallery.');
    return out;
  }
}

// ---------------------------------------------------------------------------
// Parsing (public for tests)

/// nhentai's tag types in Violet's namespaces.
Tag? nhentaiTag(Map t) {
  final name = t['name']?.toString().toLowerCase();
  if (name == null || name.isEmpty) return null;
  final ns = switch (t['type']?.toString()) {
    'tag' => 'tag',
    'artist' => 'artist',
    'group' => 'group',
    'parody' => 'series',
    'character' => 'character',
    'language' => 'language',
    'category' => 'type',
    _ => null,
  };
  if (ns == null) return null;
  if (ns == 'series' && name == 'original') return null;
  return Tag(ns, name);
}

/// A gallery from a list or search result.
Article nhentaiArticle(Map g, String sourceId, List<Tag> tags, String thumbServer) {
  final id = (g['id'] as num).toInt();
  final thumb = g['thumbnail'] is Map ? g['thumbnail']['path'] : g['thumbnail'];
  final title = (g['english_title'] ??
          (g['title'] is Map ? (g['title']['english'] ?? g['title']['pretty']) : null) ??
          g['japanese_title'] ??
          '#$id')
      .toString();
  return Article(
    sourceId: sourceId,
    url: '${NhentaiEngine.root}/g/$id/',
    title: title,
    cover: thumb == null ? '' : '$thumbServer/$thumb',
    tags: tags,
  );
}

/// A Spellbook search in nhentai's search syntax:
/// `female:big_breasts -tag:yaoi series:x words` →
/// `tag:"big breasts" -tag:"yaoi" parody:"x" words`.
String nhentaiQuery(String query) {
  final parts = <String>[];
  for (final t in parseQuery(query)) {
    final value = t.value.replaceAll('_', ' ');
    final ns = switch (t.ns) {
      null => null,
      'female' || 'male' || 'tag' => 'tag',
      'series' => 'parody',
      'type' => 'category',
      'lang' => 'language',
      final other => other,
    };
    if (ns == null) {
      parts.add(t.exclude ? '-$value' : value);
    } else if (const {'tag', 'artist', 'group', 'parody', 'character', 'language', 'category'}
        .contains(ns)) {
      parts.add('${t.exclude ? '-' : ''}$ns:"$value"');
    }
  }
  return parts.join(' ');
}
