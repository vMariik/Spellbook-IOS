import '../models.dart';
import '../net.dart';
import 'engine.dart';

/// MangaDex through its public API. Tags come with the list, so comic pages
/// don't need to be opened while indexing.
class MangaDexEngine extends SiteEngine {
  MangaDexEngine(super.source);

  static const String _api = 'https://api.mangadex.org';
  static const Map<String, String> _h = {'User-Agent': 'Spellbook/2.2 (personal reader)'};
  static const int _pageSize = 100;

  String get _lang => source.p('lang').isEmpty ? 'en' : source.p('lang');

  @override
  Map<String, String> get imageHeaders => _h;

  @override
  bool get needsDetail => false;

  @override
  String siteUrl(Article a) => 'https://mangadex.org/title/${a.url}';

  @override
  bool get canWebSearch => true;

  @override
  Future<ListResult> webSearch(String query, String? url) async {
    final words = plainWords(query);
    if (words.isEmpty) return const ListResult([], null);
    final page = url == null ? 1 : int.tryParse(url) ?? 1;
    final data = await fetchJson(
      '$_api/manga?title=${Uri.encodeQueryComponent(words)}&limit=50&offset=${(page - 1) * 50}'
      '&includes[]=cover_art&includes[]=author&includes[]=artist&order[relevance]=desc'
      '&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic',
      headers: _h,
    );
    final list = (data['data'] as List?) ?? const [];
    final items = [
      for (final m in list)
        if (m is Map) _toArticle(Map<String, dynamic>.from(m)),
    ];
    return ListResult(items, list.length == 50 ? '${page + 1}' : null);
  }

  @override
  Future<ListResult> listPage(String? url, int page) async {
    final offset = (page - 1) * _pageSize;
    if (offset + _pageSize > 10000) return const ListResult([], null); // API limit
    final data = await fetchJson(
      '$_api/manga?limit=$_pageSize&offset=$offset'
      '&includes[]=cover_art&includes[]=author&includes[]=artist'
      '&availableTranslatedLanguage[]=$_lang'
      '&order[latestUploadedChapter]=desc'
      '&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic',
      headers: _h,
    );
    final list = (data['data'] as List?) ?? const [];
    final items = [
      for (final m in list)
        if (m is Map) _toArticle(Map<String, dynamic>.from(m)),
    ];
    return ListResult(items, list.length == _pageSize ? 'next' : null);
  }

  Article _toArticle(Map<String, dynamic> m) {
    final id = m['id'].toString();
    final attrs = (m['attributes'] is Map)
        ? Map<String, dynamic>.from(m['attributes'] as Map)
        : <String, dynamic>{};
    final titles = (attrs['title'] is Map)
        ? Map<String, dynamic>.from(attrs['title'] as Map)
        : <String, dynamic>{};
    final Object? rawTitle = titles['en'] ?? (titles.isNotEmpty ? titles.values.first : null);
    final tags = <Tag>{};
    for (final t in (attrs['tags'] as List?) ?? const []) {
      if (t is! Map) continue;
      final ta = t['attributes'];
      if (ta is! Map) continue;
      final names = ta['name'];
      final name = names is Map ? (names['en'] ?? names.values.first).toString() : '';
      final group = ta['group']?.toString() ?? '';
      if (name.isNotEmpty) tags.add(Tag(group == 'format' ? 'type' : 'tag', name.toLowerCase()));
    }
    final lang = attrs['originalLanguage']?.toString() ?? '';
    if (lang.isNotEmpty) tags.add(Tag('language', lang));
    var cover = '';
    for (final r in (m['relationships'] as List?) ?? const []) {
      if (r is! Map) continue;
      final ra = r['attributes'];
      if (r['type'] == 'cover_art' && ra is Map && ra['fileName'] is String) {
        cover = 'https://uploads.mangadex.org/covers/$id/${ra['fileName']}.256.jpg';
      }
      if ((r['type'] == 'author' || r['type'] == 'artist') && ra is Map && ra['name'] is String) {
        tags.add(Tag('artist', (ra['name'] as String).toLowerCase()));
      }
    }
    return Article(
      sourceId: source.id,
      url: id,
      title: rawTitle?.toString() ?? 'Untitled',
      cover: cover,
      tags: tags.toList(),
    );
  }

  @override
  Future<Detail> detail(Article a) async {
    final data = await fetchJson(
        '$_api/manga/${a.url}?includes[]=author&includes[]=artist&includes[]=cover_art',
        headers: _h);
    final tags = (data['data'] is Map)
        ? _toArticle(Map<String, dynamic>.from(data['data'] as Map)).tags
        : const <Tag>[];
    final out = <Chapter>[];
    final seen = <String>{};
    var offset = 0;
    var total = 1;
    while (offset < total && offset < 5000) {
      final feed = await fetchJson(
        '$_api/manga/${a.url}/feed?translatedLanguage[]=$_lang'
        '&order[volume]=asc&order[chapter]=asc&limit=500&offset=$offset&includeExternalUrl=0'
        '&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic',
        headers: _h,
      );
      total = (feed['total'] as num?)?.toInt() ?? 0;
      final list = (feed['data'] as List?) ?? const [];
      if (list.isEmpty) break;
      for (final c in list) {
        if (c is! Map) continue;
        final ca = c['attributes'];
        if (ca is! Map) continue;
        if (((ca['pages'] as num?)?.toInt() ?? 0) == 0) continue;
        final chNum = ca['chapter']?.toString();
        final id = c['id'].toString();
        if (!seen.add(chNum ?? id)) continue;
        final name = (ca['title'] as String?)?.trim() ?? '';
        var title = chNum == null ? 'Oneshot' : 'Ch. $chNum';
        if (name.isNotEmpty) title = '$title – $name';
        out.add(Chapter(id: id, title: title));
      }
      offset += list.length;
    }
    return Detail(tags: tags, chapters: out);
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final data = await fetchJson('$_api/at-home/server/${c.id}', headers: _h);
    final baseUrl = data['baseUrl'] as String?;
    final ch = data['chapter'];
    if (baseUrl == null || ch is! Map) throw SiteException('MangaDex did not return pages.');
    final hash = ch['hash'];
    final files = (ch['data'] as List?) ?? const [];
    return [for (final f in files) PageRef('$baseUrl/data/$hash/$f')];
  }
}
