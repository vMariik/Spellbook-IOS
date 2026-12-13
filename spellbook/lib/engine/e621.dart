import '../models.dart';
import '../net.dart';
import 'engine.dart';

/// e621 comic pools (category "series"): each pool is one comic, its posts
/// in order are the pages. Uses e621's public JSON API, which asks for a
/// descriptive User-Agent.
class E621Engine extends SiteEngine {
  E621Engine(super.source);

  static const host = 'e621.net';
  static const _api = 'https://e621.net';
  static const _headers = {'User-Agent': 'Spellbook/2.22 (by vMariik on github)'};

  @override
  Map<String, String> get imageHeaders => const {'User-Agent': 'Spellbook/2.22 (by vMariik on github)'};

  @override
  bool get needsDetail => true;

  Future<Map<int, Map<String, dynamic>>> _posts(List<int> ids) async {
    final out = <int, Map<String, dynamic>>{};
    for (var i = 0; i < ids.length; i += 100) {
      final chunk = ids.sublist(i, i + 100 > ids.length ? ids.length : i + 100);
      final j = await fetchJsonAny(
          '$_api/posts.json?limit=100&tags=${Uri.encodeQueryComponent('id:${chunk.join(',')}')}',
          headers: _headers);
      final list = j is List ? j : (j is Map ? j['posts'] as List? ?? const [] : const []);
      for (final p in list) {
        if (p is Map<String, dynamic> && p['id'] is int) out[p['id'] as int] = p;
      }
    }
    return out;
  }

  @override
  Future<ListResult> listPage(String? url, int page) async {
    final n = url == null ? 1 : int.tryParse(url) ?? 1;
    final list = await fetchJsonAny('$_api/pools.json?search%5Bcategory%5D=series&limit=75&page=$n', headers: _headers)
        as List;
    final pools = [
      for (final p in list)
        if ((p as Map)['post_count'] is int && (p['post_count'] as int) >= 4 && (p['post_ids'] as List).isNotEmpty) p
    ];
    final firsts = await _posts([for (final p in pools) (p['post_ids'] as List).first as int]);
    final items = <Article>[];
    for (final p in pools) {
      final post = firsts[(p['post_ids'] as List).first as int];
      if (post == null) continue;
      items.add(Article(
        sourceId: source.id,
        url: '$_api/pools/${p['id']}',
        title: (p['name'] as String).replaceAll('_', ' '),
        cover: e621Image(post, 'preview'),
        tags: e621Tags(post, const {}),
      ));
    }
    return ListResult(items, list.isEmpty ? null : '${n + 1}');
  }

  /// Tag name → e621 category (artist, character…), for one post's tags.
  Future<Map<String, int>> _categories(Map<String, dynamic> post) async {
    final names = postTagNames(post);
    final out = <String, int>{};
    for (var i = 0; i < names.length; i += 100) {
      final chunk = names.sublist(i, i + 100 > names.length ? names.length : i + 100);
      try {
        final j = await fetchJsonAny(
            '$_api/tags.json?limit=100&search%5Bname%5D=${Uri.encodeQueryComponent(chunk.join(','))}',
            headers: _headers);
        for (final t in (j is List ? j : const [])) {
          if (t is Map && t['name'] is String) out[t['name'] as String] = (t['category'] as num?)?.toInt() ?? 0;
        }
      } catch (_) {}
    }
    return out;
  }

  Future<Map<String, dynamic>> _pool(String url) async =>
      fetchJson('$_api/pools/${url.split('/').last}.json', headers: _headers);

  @override
  Future<Detail> detail(Article a) async {
    final pool = await _pool(a.url);
    final ids = [for (final i in pool['post_ids'] as List) i as int];
    final first = ids.isEmpty ? null : (await _posts([ids.first]))[ids.first];
    final cats = first == null ? const <String, int>{} : await _categories(first);
    return Detail(
      tags: first == null ? a.tags : e621Tags(first, cats),
      chapters: [Chapter(id: a.url, title: 'Read')],
      pageCount: ids.length,
    );
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final pool = await _pool(c.id);
    final ids = [for (final i in pool['post_ids'] as List) i as int];
    final posts = await _posts(ids);
    return [
      for (final id in ids)
        if (posts[id] case final p? when e621Image(p, 'original').isNotEmpty) PageRef(e621Image(p, 'original'))
    ];
  }
}

/// A post's image of [kind] ('preview', 'sample' or 'original').
String e621Image(Map<String, dynamic> post, String kind) {
  final files = post['files'] as Map?;
  final f = files?[kind] as Map?;
  final u = f?['url'] ?? f?['jpg'] ?? f?['webp'];
  if (u is String) return u;
  // The older API shape.
  final old = post[kind == 'original' ? 'file' : kind] as Map?;
  return old?['url'] as String? ?? '';
}

/// A post's tag names (the API now gives one flat list).
List<String> postTagNames(Map<String, dynamic> post) {
  final t = post['tags'];
  if (t is List) return [for (final x in t) x.toString()];
  if (t is Map) return [for (final v in t.values) if (v is List) ...v.map((x) => x.toString())];
  return const [];
}

/// Tags from a post, sorted into artists, characters and series by e621's
/// tag categories (1 artist, 3 copyright, 4 character; others are tags).
List<Tag> e621Tags(Map<String, dynamic> post, Map<String, int> categories) {
  const skip = {'conditional_dnp', 'sound_warning', 'unknown_artist', 'anonymous_artist', 'avoid_posting'};
  const ns = {0: 'tag', 1: 'artist', 3: 'series', 4: 'character', 5: 'tag'};
  final out = <Tag>[];
  for (final name in postTagNames(post)) {
    if (skip.contains(name)) continue;
    final n = ns[categories[name] ?? 0];
    if (n == null) continue; // meta, lore, invalid
    out.add(Tag(n, name.replaceAll('_', ' ')));
  }
  out
    ..add(const Tag('type', 'western'))
    ..add(const Tag('language', 'english'));
  return out;
}
