/// Data types shared across the app.
library;

/// Tag namespaces, in the order they're shown (like Violet's article info).
const List<String> tagNamespaces = [
  'artist',
  'group',
  'series',
  'character',
  'female',
  'male',
  'tag',
  'type',
  'language',
  'uploader',
];

const Map<String, String> namespaceLabels = {
  'artist': 'Artists',
  'group': 'Groups',
  'series': 'Series',
  'character': 'Characters',
  'female': 'Female',
  'male': 'Male',
  'uploader': 'Uploader',
  'tag': 'Tags',
  'type': 'Type',
  'language': 'Language',
};

/// A site the user added. `engine` is chosen automatically when the site is
/// added: `madara`, `themesia`, `mangadex` or `generic`. `profile` holds
/// what detection learned plus the indexer's saved progress.
class SourceConfig {
  SourceConfig({
    required this.id,
    required this.name,
    required this.url,
    this.engine = 'generic',
    Map<String, dynamic>? profile,
    this.enabled = true,
  }) : profile = profile ?? <String, dynamic>{};

  final String id;
  String name;
  String url;
  String engine;
  Map<String, dynamic> profile;
  bool enabled;

  String get host {
    final u = Uri.tryParse(url);
    return (u == null) ? '' : u.host;
  }

  String p(String key) => (profile[key] ?? '').toString();

  String get engineLabel => switch (engine) {
        'madara' => 'Madara site',
        'themesia' => 'MangaThemesia site',
        'mangadex' => 'MangaDex',
        'ehentai' => 'E-Hentai',
        'luscious' => 'Luscious',
        'hentai2read' => 'Hentai2Read',
        'imhentai' => 'HentaiFox-family site',
        'multporn' => 'MultPorn',
        'nhentai' => 'nhentai',
        'hitomi' => 'Hitomi',
        'eightmuses' => '8muses',
        _ => 'Auto-detected',
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'engine': engine,
        'profile': profile,
        'enabled': enabled,
      };

  factory SourceConfig.fromJson(Map<String, dynamic> j) => SourceConfig(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? 'Site',
        url: j['url'] as String? ?? '',
        engine: j['engine'] as String? ?? 'generic',
        profile: (j['profile'] is Map)
            ? Map<String, dynamic>.from(j['profile'] as Map)
            : <String, dynamic>{},
        enabled: j['enabled'] as bool? ?? true,
      );
}

class Tag {
  const Tag(this.ns, this.name);
  final String ns;
  final String name;

  /// How the tag is written in a search, e.g. `tag:school_life`.
  String get token => '$ns:${name.replaceAll(' ', '_')}';

  @override
  bool operator ==(Object other) =>
      other is Tag && other.ns == ns && other.name == name;

  @override
  int get hashCode => Object.hash(ns, name);

  @override
  String toString() => token;
}

class TagCount {
  const TagCount(this.tag, this.count);
  final Tag tag;
  final int count;
}

/// A comic on a site. `url` is its page on the site (for MangaDex, the
/// manga id).
class Article {
  const Article({
    required this.sourceId,
    required this.url,
    required this.title,
    this.cover = '',
    this.tags = const [],
  });

  final String sourceId;
  final String url;
  final String title;
  final String cover;
  final List<Tag> tags;

  String get key => '$sourceId::$url';

  List<String> namesIn(String ns) =>
      [for (final t in tags) if (t.ns == ns) t.name];

  Article withTags(List<Tag> t) =>
      Article(sourceId: sourceId, url: url, title: title, cover: cover, tags: t);

  Map<String, dynamic> toJson() => {
        'sourceId': sourceId,
        'url': url,
        'title': title,
        'cover': cover,
      };

  factory Article.fromJson(Map<String, dynamic> j) => Article(
        sourceId: j['sourceId'] as String? ?? '',
        url: j['url'] as String? ?? '',
        title: j['title'] as String? ?? 'Untitled',
        cover: j['cover'] as String? ?? '',
      );
}

class Chapter {
  const Chapter({required this.id, required this.title, this.pageUrls});

  /// Chapter page address (or MangaDex chapter id).
  final String id;
  final String title;

  /// For galleries that show one image per page: the page addresses.
  final List<String>? pageUrls;
}

/// One page of a chapter: either an image address, or (when `isHtml`) a
/// web page that has to be opened to find the image.
class PageRef {
  const PageRef(this.url, {this.isHtml = false});
  final String url;
  final bool isHtml;
}

/// What a comic's own page tells us.
class Detail {
  const Detail({this.tags = const [], this.chapters = const [], this.pageCount});
  final List<Tag> tags;
  final List<Chapter> chapters;

  /// Number of pages, when the site says (single-gallery comics).
  final int? pageCount;
}

/// One page of a site's comic list.
class ListResult {
  const ListResult(this.items, this.nextUrl);
  final List<Article> items;

  /// Address of the next list page, or null when this was the last one.
  final String? nextUrl;
}
