import 'dart:convert';

import '../models.dart';
import '../net.dart';
import '../query.dart';
import '../store.dart';
import 'engine.dart';
import 'heuristics.dart';

/// Luscious through its GraphQL API (the same requests its website makes;
/// queries as used by gallery-dl). Every luscious host sits behind
/// Cloudflare, so requests run through the built-in browser.
class LusciousEngine extends SiteEngine {
  LusciousEngine(super.source);

  static const String root = 'https://members.luscious.net';

  @override
  String get base => '$root/';

  @override
  bool get needsDetail => false;

  @override
  int get maxListPages => 1000000;

  @override
  bool get canWebSearch => true;

  Future<Map<String, dynamic>> _gql(String op, String query, Map<String, dynamic> variables) async {
    final String text;
    try {
      text = await postJson(
        '$root/graphql/nobatch/?operationName=$op',
        {'id': 1, 'operationName': op, 'query': query, 'variables': variables},
        referer: base,
      );
    } on HttpStatusException catch (e) {
      throw SiteException('Luscious ($op) answered HTTP ${e.status}: ${graphqlError(e.body) ?? 'no details'}');
    }
    final data = jsonDecode(text);
    if (data is! Map || data['data'] is! Map) {
      final err = data is Map && data['errors'] is List && (data['errors'] as List).isNotEmpty
          ? ((data['errors'] as List).first as Map)['message']
          : null;
      throw SiteException('Luscious answered with an error${err == null ? '' : ': $err'}');
    }
    return Map<String, dynamic>.from(data['data'] as Map);
  }

  Future<ListResult> _list(List<Map<String, String>> filters, int page) async {
    final all = [
      ...filters,
      if (store.comicsOnly) {'name': 'album_type', 'value': 'manga'},
    ];
    final d = await _gql('AlbumListWithPeek', _albumListQuery, {
      'input': {'display': 'date_newest', 'filters': all, 'page': page},
    });
    final list = (d['album'] as Map?)?['list'] as Map?;
    final items = <Article>[
      for (final it in (list?['items'] as List?) ?? const [])
        if (it is Map) parseLusciousAlbum(Map<String, dynamic>.from(it), source.id),
    ];
    final info = list?['info'] as Map?;
    final hasNext = info?['has_next_page'] == true;
    return ListResult(items, hasNext && items.isNotEmpty ? '${page + 1}' : null);
  }

  @override
  Future<ListResult> listPage(String? url, int page) => _list(const [], page);

  @override
  Future<ListResult> webSearch(String query, String? url) {
    final words = [
      for (final t in parseQuery(query))
        if (!t.exclude && t.ns != 'source' && t.ns != 'type') t.value,
    ].join(' ');
    if (words.isEmpty) return Future.value(const ListResult([], null));
    final page = url == null ? 1 : int.tryParse(url) ?? 1;
    return _list([
      {'name': 'search_query', 'value': words},
    ], page);
  }

  @override
  Future<Detail> detail(Article a) async {
    final id = lusciousAlbumId(a.url);
    if (id == null) throw SiteException('Not a Luscious album address.');
    final d = await _gql('AlbumGet', _albumGetQuery, {'id': id});
    final album = (d['album'] as Map?)?['get'];
    if (album is! Map || album['errors'] != null) throw SiteException('Album not found.');
    final parsed = parseLusciousAlbum(Map<String, dynamic>.from(album), source.id);
    return Detail(
      tags: parsed.tags,
      chapters: [Chapter(id: id, title: 'Read')],
      pageCount: (album['number_of_pictures'] as num?)?.toInt(),
    );
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final id = lusciousAlbumId(c.id) ?? c.id;
    final out = <PageRef>[];
    // Luscious has rejected display:'position' at times (HTTP 400), so fall
    // back to its default order and sort by position here.
    String? display = 'position';
    final pics = <(int, String)>[];
    for (var page = 1; page <= 200; page++) {
      final input = <String, dynamic>{
        'filters': [
          {'name': 'album_id', 'value': id},
        ],
        if (display != null) 'display': display,
        'page': page,
      };
      Map<String, dynamic> d;
      try {
        d = await _gql('AlbumListOwnPictures', _picturesQuery, {'input': input});
      } on SiteException catch (e) {
        if (display != null && page == 1 && e.message.contains('400')) {
          display = null;
          page = 0;
          continue;
        }
        rethrow;
      }
      final list = (d['picture'] as Map?)?['list'] as Map?;
      for (final p in (list?['items'] as List?) ?? const []) {
        if (p is! Map) continue;
        final m = Map<String, dynamic>.from(p);
        final url = lusciousPictureUrl(m);
        final pos = (m['position'] as num?)?.toInt() ?? pics.length;
        if (url.isNotEmpty) pics.add((pos, url));
      }
      if ((list?['info'] as Map?)?['has_next_page'] != true) break;
    }
    if (pics.isEmpty) throw SiteException('No pictures found in this album.');
    pics.sort((a, b) => a.$1.compareTo(b.$1));
    out.addAll([for (final p in pics) PageRef(p.$2)]);
    return out;
  }
}

// ---------------------------------------------------------------------------
// Parsing (public for tests)

/// The first error message in a GraphQL answer.
String? graphqlError(String body) {
  try {
    final d = jsonDecode(body);
    if (d is Map && d['errors'] is List && (d['errors'] as List).isNotEmpty) {
      final e = (d['errors'] as List).first;
      if (e is Map && e['message'] != null) {
        final msg = e['message'].toString();
        return msg.length > 200 ? '${msg.substring(0, 200)}…' : msg;
      }
    }
  } catch (_) {}
  final t = body.trim();
  return t.isEmpty ? null : (t.length > 160 ? '${t.substring(0, 160)}…' : t);
}

String? lusciousAlbumId(String urlOrId) {
  if (RegExp(r'^\d+$').hasMatch(urlOrId)) return urlOrId;
  return RegExp(r'_(\d+)/?(?:[?#].*)?$').firstMatch(urlOrId)?.group(1);
}

String _fix(Object? u) {
  final s = (u ?? '').toString().trim();
  if (s.isEmpty) return '';
  if (s.startsWith('//')) return 'https:$s';
  return absoluteUrl('${LusciousEngine.root}/', s);
}

String lusciousNamespace(String raw) => switch (raw.trim().toLowerCase()) {
      'female' || 'male' || 'mixed' || 'other' || 'artist' || 'character' || 'group' ||
      'language' =>
        raw.trim().toLowerCase(),
      'parody' || 'series' => 'series',
      'author' || 'artists' => 'artist',
      'characters' => 'character',
      _ => 'tag',
    };

Article parseLusciousAlbum(Map<String, dynamic> m, String sourceId) {
  final tags = <Tag>{};
  for (final t in (m['tags'] as List?) ?? const []) {
    if (t is! Map) continue;
    final text = (t['text'] ?? '').toString().trim();
    if (text.isEmpty) continue;
    final colon = text.indexOf(':');
    String ns;
    String name;
    if (colon > 0) {
      ns = lusciousNamespace(text.substring(0, colon));
      name = text.substring(colon + 1);
    } else {
      ns = lusciousNamespace((t['category'] ?? '').toString());
      name = text;
    }
    name = name.trim().toLowerCase();
    if (name.isNotEmpty && name.length <= 60) tags.add(Tag(ns, name));
  }
  for (final g in (m['genres'] as List?) ?? const []) {
    if (g is Map && g['title'] != null) tags.add(Tag('tag', g['title'].toString().toLowerCase()));
  }
  final lang = (m['language'] as Map?)?['title']?.toString() ?? '';
  if (lang.isNotEmpty) tags.add(Tag('language', lang.split(' ').first.toLowerCase()));
  final content = (m['content'] as Map?)?['title']?.toString() ?? '';
  if (content.isNotEmpty) tags.add(Tag('type', content.toLowerCase()));
  tags.add(Tag('type', m['is_manga'] == true ? 'manga' : 'pictures'));

  return Article(
    sourceId: sourceId,
    url: _fix(m['url']),
    title: (m['title'] ?? 'Untitled').toString(),
    cover: _fix((m['cover'] as Map?)?['url']),
    tags: tags.toList(),
  );
}

String lusciousPictureUrl(Map<String, dynamic> p) {
  final original = _fix(p['url_to_original']);
  if (original.isNotEmpty) return original;
  final video = _fix(p['url_to_video']);
  if (video.isNotEmpty) return video;
  final thumbs = p['thumbnails'];
  if (thumbs is List && thumbs.isNotEmpty && thumbs.first is Map) {
    return _fix((thumbs.first as Map)['url']);
  }
  return '';
}

// ---------------------------------------------------------------------------
// GraphQL queries: gallery-dl's luscious_graphql.py (2026-12), unchanged.

const String _albumGetQuery = '''
query AlbumGet(\$id: ID!) {
    album {
        get(id: \$id) {
            ... on Album {
                ...AlbumStandard
            }
            ... on MutationError {
                errors {
                    code
                    message
                }
            }
        }
    }
}

fragment AlbumStandard on Album {
    __typename
    id
    title
    labels
    description
    created
    modified
    like_status
    number_of_favorites
    rating
    status
    marked_for_deletion
    marked_for_processing
    number_of_pictures
    number_of_animated_pictures
    slug
    is_manga
    url
    download_url
    permissions
    cover {
        width
        height
        size
        url
    }
    created_by {
        id
        name
        display_name
        user_title
        avatar {
            url
            size
        }
        url
    }
    content {
        id
        title
        url
    }
    language {
        id
        title
        url
    }
    tags {
        id
        category
        text
        url
        count
    }
    genres {
        id
        title
        slug
        url
    }
    audiences {
        id
        title
        url
        url
    }
    last_viewed_picture {
        id
        position
        url
    }
}
''';

const String _picturesQuery = '''
query AlbumListOwnPictures(\$input: PictureListInput!) {
    picture {
        list(input: \$input) {
            info {
                ...FacetCollectionInfo
            }
            items {
                ...PictureStandardWithoutAlbum
            }
        }
    }
}

fragment FacetCollectionInfo on FacetCollectionInfo {
    page
    has_next_page
    has_previous_page
    total_items
    total_pages
    items_per_page
    url_complete
    url_filters_only
}

fragment PictureStandardWithoutAlbum on Picture {
    __typename
    id
    title
    created
    like_status
    number_of_comments
    number_of_favorites
    status
    width
    height
    resolution
    aspect_ratio
    url_to_original
    url_to_video
    is_animated
    position
    tags {
        id
        category
        text
        url
    }
    permissions
    url
    thumbnails {
        width
        height
        size
        url
    }
}
''';

const String _albumListQuery = '''
query AlbumListWithPeek(\$input: AlbumListInput!) {
    album {
        list(input: \$input) {
            info {
                ...FacetCollectionInfo
            }
            items {
                ...AlbumMinimal
                peek_thumbnails {
                    width
                    height
                    size
                    url
                }
            }
        }
    }
}

fragment FacetCollectionInfo on FacetCollectionInfo {
    page
    has_next_page
    has_previous_page
    total_items
    total_pages
    items_per_page
    url_complete
    url_filters_only
}

fragment AlbumMinimal on Album {
    __typename
    id
    title
    labels
    description
    created
    modified
    number_of_favorites
    number_of_pictures
    slug
    is_manga
    url
    download_url
    cover {
        width
        height
        size
        url
    }
    content {
        id
        title
        url
    }
    language {
        id
        title
        url
    }
    tags {
        id
        category
        text
        url
        count
    }
    genres {
        id
        title
        slug
        url
    }
    audiences {
        id
        title
        url
    }
}
''';
