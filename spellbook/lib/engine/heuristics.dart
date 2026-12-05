/// Generic page reading that works without per-site configuration:
/// finding the comic list on a page, the "next page" link, a comic's tags
/// and chapters, and a chapter's images.
library;

import 'dart:convert';

import 'package:html/dom.dart';

import '../models.dart';

// ---------------------------------------------------------------------------
// Addresses

String normHost(String h) => h.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

bool sameSite(Uri a, Uri b) => normHost(a.host) == normHost(b.host);

/// Resolves a link against the page it's on. Returns '' for useless links.
String absoluteUrl(String base, String? href) {
  if (href == null) return '';
  final h = href.trim();
  if (h.isEmpty ||
      h.startsWith('#') ||
      h.startsWith('javascript:') ||
      h.startsWith('data:') ||
      h.startsWith('mailto:')) {
    return '';
  }
  try {
    final u = Uri.parse(base).resolve(h);
    if (u.scheme != 'http' && u.scheme != 'https') return '';
    return u.removeFragment().toString();
  } catch (_) {
    return '';
  }
}

String collapse(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

// ---------------------------------------------------------------------------
// Site chrome (menus, headers, footers, sidebars) is ignored everywhere,
// otherwise every comic would get every genre from the site menu.

const _chromeTags = {'nav', 'footer', 'aside'};

bool _isChromeClass(String token) {
  final t = token.toLowerCase();
  return t == 'nav' ||
      t == 'navbar' ||
      t == 'navigation' ||
      t == 'header' ||
      t == 'site-header' ||
      t == 'breadcrumb' ||
      t == 'breadcrumbs' ||
      t == 'pagination' ||
      t.contains('menu') ||
      t.contains('sidebar') ||
      t.contains('widget') ||
      t.contains('footer') ||
      t.contains('dropdown') ||
      t.contains('navbar');
}

/// True when [el] sits inside a menu, header, footer or sidebar.
bool inChrome(Element el) {
  Element? cur = el.parent;
  var depth = 0;
  while (cur != null && depth < 40) {
    final name = cur.localName ?? '';
    if (_chromeTags.contains(name)) return true;
    if (name == 'header' && cur.querySelector('nav, [class*="menu"]') != null) {
      return true;
    }
    for (final c in cur.classes) {
      if (_isChromeClass(c)) return true;
    }
    final id = cur.id.toLowerCase();
    if (id.isNotEmpty && (id.contains('menu') || id.contains('sidebar') || id.contains('footer') || id == 'header' || id == 'nav')) {
      return true;
    }
    cur = cur.parent;
    depth++;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Tags

const Map<String, String> _tagSegments = {
  'genre': 'tag',
  'genres': 'tag',
  'manga-genre': 'tag',
  'manga-genres': 'tag',
  'tag': 'tag',
  'tags': 'tag',
  'manga-tag': 'tag',
  'category': 'tag',
  'categories': 'tag',
  'theme': 'tag',
  'themes': 'tag',
  'author': 'artist',
  'authors': 'artist',
  'manga-author': 'artist',
  'artist': 'artist',
  'artists': 'artist',
  'manga-artist': 'artist',
  'writer': 'artist',
  'group': 'group',
  'groups': 'group',
  'circle': 'group',
  'circles': 'group',
  'parody': 'series',
  'parodies': 'series',
  'character': 'character',
  'characters': 'character',
  'language': 'language',
  'languages': 'language',
  'type': 'type',
  'types': 'type',
};

const Map<String, String> _tagQueryKeys = {
  'genre': 'tag',
  'genres': 'tag',
  'genre[]': 'tag',
  'tag': 'tag',
  'tags': 'tag',
  'author': 'artist',
  'artist': 'artist',
};

/// Which tag namespace a link points to, judging by its address
/// (`/genre/action/` → `tag`, `/artist/name/` → `artist`), or null.
String? tagNamespaceOf(Uri u) {
  final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();
  for (var i = 0; i < segs.length - 1; i++) {
    final ns = _tagSegments[segs[i].toLowerCase()];
    if (ns != null) return ns;
  }
  for (final k in u.queryParameters.keys) {
    final ns = _tagQueryKeys[k.toLowerCase()];
    if (ns != null) return ns;
  }
  return null;
}

/// Text of [el] without count badges ("Action (1,234)" → "action").
String tagText(Element el) {
  final named = el.querySelector('.name, .tag-name');
  var text = named != null ? named.text : _textWithoutCounts(el);
  text = collapse(text)
      .replaceAll(RegExp(r'\s*[\(\[]\s*[\d.,]+\s*[KkMm]?\s*[\)\]]\s*$'), '')
      .replaceAll(RegExp(r'[,;]+$'), '')
      .trim()
      .toLowerCase();
  return text;
}

String _textWithoutCounts(Node node) {
  final b = StringBuffer();
  for (final n in node.nodes) {
    if (n is Text) {
      b.write(n.data);
    } else if (n is Element) {
      final cls = n.className.toLowerCase();
      if (cls.contains('count') || cls.contains('badge') || cls.contains('num')) continue;
      b.write(_textWithoutCounts(n));
      b.write(' ');
    }
  }
  return b.toString();
}

/// Finds tag links under [root]. A namespace with more than 80 links is
/// dropped as it's almost certainly a site-wide list.
List<Tag> extractTags(Element root, String pageUrl, {bool skipChrome = true}) {
  final page = Uri.parse(pageUrl);
  final byNs = <String, List<Tag>>{};
  final seen = <Tag>{};
  for (final a in root.querySelectorAll('a[href]')) {
    final url = absoluteUrl(pageUrl, a.attributes['href']);
    if (url.isEmpty) continue;
    final u = Uri.parse(url);
    if (!sameSite(u, page)) continue;
    final ns = tagNamespaceOf(u);
    if (ns == null) continue;
    if (skipChrome && inChrome(a)) continue;
    final name = tagText(a);
    if (name.isEmpty || name.length > 60) continue;
    final tag = Tag(ns, name);
    if (seen.add(tag)) (byNs[ns] ??= <Tag>[]).add(tag);
  }
  return [
    for (final e in byNs.entries)
      if (e.value.length <= 80) ...e.value,
  ];
}

/// Tags written as "Label: a, b, c" rows (author / artist / genres) for
/// sites that don't link their tags.
List<Tag> extractLabelledTags(Element root) {
  const labels = {
    'author': 'artist',
    'authors': 'artist',
    'artist': 'artist',
    'artists': 'artist',
    'genre': 'tag',
    'genres': 'tag',
    'tags': 'tag',
    'tag': 'tag',
    'type': 'type',
    'language': 'language',
  };
  final out = <Tag>{};
  for (final el in root.querySelectorAll('b, strong, dt, th, span, h5, .summary-heading, .label')) {
    final label = collapse(el.text).toLowerCase().replaceAll(RegExp(r'[:\s(s)]+$'), '');
    final ns = labels[label] ?? labels[label.replaceAll(RegExp(r's$'), '')];
    if (ns == null) continue;
    var value = '';
    final next = el.nextElementSibling;
    if (next != null) {
      value = next.text;
    } else {
      final parentText = collapse(el.parent?.text ?? '');
      final own = collapse(el.text);
      if (parentText.startsWith(own)) value = parentText.substring(own.length);
    }
    for (final part in value.split(RegExp(r'[,/;]|\s\|\s'))) {
      final name = collapse(part).replaceAll(RegExp(r'^[:\-\s]+'), '').toLowerCase();
      if (name.isNotEmpty && name.length <= 60 && name != 'n/a' && name != 'updating') {
        out.add(Tag(ns, name));
      }
    }
  }
  return out.toList();
}

// ---------------------------------------------------------------------------
// Images

const _imageAttrs = [
  'data-src',
  'data-lazy-src',
  'data-original',
  'data-cfsrc',
  'data-url',
  'data-srcset',
  'src',
  'srcset',
];

const _junkImageWords = [
  'logo',
  'icon',
  'avatar',
  'banner',
  '/ads',
  'ads/',
  'button',
  'emoji',
  'loading',
  'loader',
  'spinner',
  'placeholder',
  'blank.',
  'pixel.',
  'sprite',
  'gravatar',
  'badge',
  'flag',
];

bool isJunkImage(String url) {
  final u = url.toLowerCase();
  if (u.endsWith('.svg') || u.contains('.svg?')) return true;
  return _junkImageWords.any(u.contains);
}

/// The largest picture listed in a srcset ("a.jpg 320w, b.jpg 1280w").
String largestFromSrcset(String srcset) {
  var best = '';
  var bestSize = -1.0;
  for (final part in srcset.split(RegExp(r',\s+'))) {
    final bits = part.trim().split(RegExp(r'\s+'));
    if (bits.isEmpty || bits.first.isEmpty) continue;
    var size = 0.0;
    if (bits.length > 1) {
      final d = bits[1];
      size = double.tryParse(d.substring(0, d.length - 1)) ?? 0;
      if (d.endsWith('x')) size *= 1000;
    }
    if (size >= bestSize) {
      bestSize = size;
      best = bits.first;
    }
  }
  return best;
}

/// Address of the picture in an <img>: the largest srcset candidate, else
/// the lazy-load attributes, else src.
String imageUrlOf(Element img, String base) {
  for (final a in const ['data-srcset', 'srcset']) {
    final v = img.attributes[a];
    if (v == null || v.trim().isEmpty) continue;
    final url = absoluteUrl(base, largestFromSrcset(v));
    if (url.isNotEmpty) return url;
  }
  for (final a in _imageAttrs) {
    if (a.contains('srcset')) continue;
    final v = img.attributes[a];
    if (v == null) continue;
    final url = absoluteUrl(base, v.trim());
    if (url.isNotEmpty) return url;
  }
  return '';
}

final RegExp _imageFileRe = RegExp(r'\.(jpe?g|png|webp|avif|gif)(\?.*)?$', caseSensitive: false);

/// When a thumbnail links straight to its full-size picture, that picture.
String fullImageOf(Element img, String base) {
  Element? cur = img.parent;
  for (var d = 0; cur != null && d < 3; d++) {
    if (cur.localName == 'a') {
      final href = absoluteUrl(base, cur.attributes['href']);
      if (href.isNotEmpty && _imageFileRe.hasMatch(Uri.parse(href).path)) return href;
      break;
    }
    cur = cur.parent;
  }
  return imageUrlOf(img, base);
}

int? _dim(Element img, String attr) =>
    int.tryParse((img.attributes[attr] ?? '').replaceAll('px', '').trim());

bool _tooSmall(Element img) {
  final w = _dim(img, 'width');
  final h = _dim(img, 'height');
  return (w != null && w < 80) || (h != null && h < 80);
}

// ---------------------------------------------------------------------------
// Comic list on a page

final RegExp _chapterRe = RegExp(
    r'(chapter|chap[-_.]|episode|/ch[-_.]?\d|/ep[-_.]?\d|-ch-\d|/c\d+)',
    caseSensitive: false);

final RegExp _junkPathRe = RegExp(
    r'(/page/\d+|/login|/register|/signup|/sign-in|/account|/user/|/users/|/profile|/search|'
    r'/contact|/about|/privacy|/terms|/dmca|/feed|/wp-|/tos|/faq|/forum|/comments?/|/cart|'
    r'\.(xml|jpg|jpeg|png|webp|gif|css|js|zip|pdf)$)',
    caseSensitive: false);

const _genericTitles = {
  'read',
  'read more',
  'more',
  'view',
  'details',
  'detail',
  'new',
  'hot',
  'latest',
  'start reading',
  'read now',
  'continue',
  'bookmark',
  'first chapter',
  'last chapter',
};

bool _goodTitle(String t) {
  final s = t.toLowerCase();
  if (s.length < 2 || s.length > 200) return false;
  if (_genericTitles.contains(s)) return false;
  if (RegExp(r'^[\d.,\s/]+$').hasMatch(s)) return false; // ratings, counts
  if (RegExp(r'^(chapter|ch\.?|episode|ep\.?)\s*[\d.]+', caseSensitive: false).hasMatch(s)) {
    return false;
  }
  return true;
}

class _Cand {
  _Cand(this.url);
  final String url;
  final List<Element> anchors = [];
  final List<String> titles = [];
  String cover = '';
}

/// Finds the repeated "comic card" links on a list page.
List<Article> findItems(Document doc, String pageUrl, String sourceId) {
  final page = Uri.parse(pageUrl);
  final pagePath = page.path.replaceAll(RegExp(r'/+$'), '');
  final groups = <String, Map<String, _Cand>>{};

  for (final a in doc.querySelectorAll('a[href]')) {
    final url = absoluteUrl(pageUrl, a.attributes['href']);
    if (url.isEmpty) continue;
    final u = Uri.parse(url);
    if (!sameSite(u, page)) continue;
    final path = u.path.replaceAll(RegExp(r'/+$'), '');
    if (path.isEmpty || path == pagePath) continue;
    if (_junkPathRe.hasMatch(u.path) || _chapterRe.hasMatch(u.path)) continue;
    if (tagNamespaceOf(u) != null) continue;
    if (u.queryParameters.containsKey('page') || u.queryParameters.containsKey('s')) continue;
    if (inChrome(a)) continue;
    final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();
    final key = segs.length >= 2 ? '${segs.length}|${segs.first}' : '1|*';
    final cand = (groups[key] ??= <String, _Cand>{}).putIfAbsent(url, () => _Cand(url));
    cand.anchors.add(a);
    final title = collapse(a.attributes['title'] ?? '');
    if (_goodTitle(title)) cand.titles.add(title);
    final text = collapse(a.text);
    if (_goodTitle(text)) cand.titles.add(text);
    for (final img in a.querySelectorAll('img')) {
      final alt = collapse(img.attributes['alt'] ?? '');
      if (_goodTitle(alt)) cand.titles.add(alt);
      final src = imageUrlOf(img, pageUrl);
      if (cand.cover.isEmpty && src.isNotEmpty && !isJunkImage(src)) cand.cover = src;
    }
  }

  // Pick the group that looks most like a list of comics.
  Map<String, _Cand>? best;
  var bestScore = 0;
  for (final g in groups.values) {
    final withCover = g.values.where((c) => c.cover.isNotEmpty).length;
    final n = g.length;
    if (n < 3 || (withCover < 2 && n < 6)) continue;
    final score = n + withCover * 2;
    if (score > bestScore) {
      bestScore = score;
      best = g;
    }
  }
  if (best == null) return const [];

  final urls = best.keys.toSet();
  final urlOf = <Element, String>{};
  for (final c in best.values) {
    for (final a in c.anchors) {
      urlOf[a] = c.url;
    }
  }

  final out = <Article>[];
  for (final c in best.values) {
    final container = _containerFor(c.anchors.first, c.url, urls, pageUrl);
    var cover = c.cover;
    if (cover.isEmpty && container != null) {
      for (final img in container.querySelectorAll('img')) {
        final src = imageUrlOf(img, pageUrl);
        if (src.isNotEmpty && !isJunkImage(src)) {
          cover = src;
          break;
        }
      }
    }
    final titles = [...c.titles];
    if (container != null) {
      for (final h in container.querySelectorAll('h1, h2, h3, h4, h5, .title, [class*="title"]')) {
        final t = collapse(h.text);
        if (_goodTitle(t)) titles.add(t);
      }
    }
    var title = '';
    for (final t in titles) {
      // Prefer the longest sensible title (alt texts are often shortened).
      if (t.length > title.length && t.length <= 150) title = t;
    }
    if (title.isEmpty) {
      final slug = Uri.parse(c.url).pathSegments.where((s) => s.isNotEmpty).last;
      try {
        title = Uri.decodeComponent(slug).replaceAll(RegExp(r'[-_]+'), ' ');
      } catch (_) {
        title = slug.replaceAll(RegExp(r'[-_]+'), ' ');
      }
    }
    final tags = container == null ? const <Tag>[] : extractTags(container, pageUrl, skipChrome: false);
    out.add(Article(sourceId: sourceId, url: c.url, title: title, cover: cover, tags: tags));
  }
  return out;
}

/// The largest element around [a] that only links to this one comic.
Element? _containerFor(Element a, String url, Set<String> groupUrls, String base) {
  Element? best;
  Element? cur = a.parent;
  for (var depth = 0; cur != null && depth < 6; depth++) {
    var ok = true;
    for (final other in cur.querySelectorAll('a[href]')) {
      final u = absoluteUrl(base, other.attributes['href']);
      if (u != url && groupUrls.contains(u)) {
        ok = false;
        break;
      }
    }
    if (!ok) break;
    best = cur;
    cur = cur.parent;
  }
  return best;
}

// ---------------------------------------------------------------------------
// Next page

const _nextTexts = {
  'next',
  'next page',
  'next ›',
  'next »',
  'next >',
  'next>',
  '›',
  '»',
  '>',
  '→',
  '>>',
  'older',
  'older posts',
  'older entries',
  'load more',
};

String? findNextUrl(Document doc, String pageUrl) {
  final page = Uri.parse(pageUrl);
  bool ok(String url) {
    if (url.isEmpty || url == pageUrl) return false;
    return sameSite(Uri.parse(url), page);
  }

  for (final el in doc.querySelectorAll('link[rel="next"], a[rel="next"]')) {
    final url = absoluteUrl(pageUrl, el.attributes['href']);
    if (ok(url)) return url;
  }
  for (final a in doc.querySelectorAll('a[href]')) {
    final text = collapse(a.text).toLowerCase();
    final cls = '${a.className} ${a.parent?.className ?? ''}'.toLowerCase();
    final label = (a.attributes['aria-label'] ?? a.attributes['title'] ?? '').toLowerCase();
    final looksNext = _nextTexts.contains(text) ||
        (text.startsWith('next') && text.length < 15) ||
        (cls.contains('next') && !cls.contains('prev')) ||
        label.startsWith('next');
    if (!looksNext) continue;
    if (_chapterRe.hasMatch(a.attributes['href'] ?? '')) continue;
    final url = absoluteUrl(pageUrl, a.attributes['href']);
    if (ok(url)) return url;
  }
  return null;
}

/// When a list address carries a page number, the address of page [n].
String? pageNumberUrl(String url, int n) {
  final q = RegExp(r'([?&](?:page|p|pg|paged)=)\d+');
  if (q.hasMatch(url)) return url.replaceFirstMapped(q, (m) => '${m[1]}$n');
  final p = RegExp(r'/page/\d+');
  if (p.hasMatch(url)) return url.replaceFirst(p, '/page/$n');
  return null;
}

// ---------------------------------------------------------------------------
// Chapters

double? chapterNumber(String s) {
  final m = RegExp(r'(?:chapter|chap|ch|episode|ep)[\s._-]*(\d+(?:[.,]\d+)?)',
          caseSensitive: false)
      .firstMatch(s);
  final raw = m?.group(1) ??
      RegExp(r'(\d+(?:\.\d+)?)(?!.*\d)').firstMatch(s)?.group(1);
  return raw == null ? null : double.tryParse(raw.replaceAll(',', '.'));
}

/// Finds a comic's chapters on its page, oldest first.
List<Chapter> findChapters(Document doc, String titleUrl) {
  final page = Uri.parse(titleUrl);
  final titlePath = page.path.replaceAll(RegExp(r'/+$'), '');

  // Gallery sites: thumbnails linking to one-image reader pages
  // (/g/123/1/, /view/123/2, /s/abc/123-3 …).
  final pageUrls = galleryPageLinks(doc, titleUrl);
  if (pageUrls.length >= 3) {
    return [Chapter(id: titleUrl, title: 'Read', pageUrls: pageUrls)];
  }

  final seen = <String>{};
  final found = <Chapter>[];
  for (final a in doc.querySelectorAll('a[href]')) {
    final url = absoluteUrl(titleUrl, a.attributes['href']);
    if (url.isEmpty || url == titleUrl) continue;
    final u = Uri.parse(url);
    if (!sameSite(u, page) || tagNamespaceOf(u) != null) continue;
    final path = u.path.replaceAll(RegExp(r'/+$'), '');
    final text = collapse(a.text);
    final isChild = titlePath.isNotEmpty &&
        path.startsWith('$titlePath/') &&
        !path.contains('/page/') &&
        !_junkPathRe.hasMatch(u.path);
    final isChapterish = _chapterRe.hasMatch(u.path) ||
        RegExp(r'^(chapter|ch\.?|episode|ep\.?)\s*\d', caseSensitive: false).hasMatch(text);
    if (!isChild && !isChapterish) continue;
    if (inChrome(a)) continue;
    if (!seen.add(url)) continue;
    var title = text;
    if (!_goodChapterTitle(title)) title = '';
    found.add(Chapter(id: url, title: title));
  }

  // Sort by chapter number when most chapters have one.
  final nums = [for (final c in found) chapterNumber(c.title.isNotEmpty ? c.title : c.id)];
  final numbered = nums.where((n) => n != null).length;
  List<Chapter> ordered;
  if (found.isNotEmpty && numbered >= found.length * 0.7) {
    final idx = List<int>.generate(found.length, (i) => i)
      ..sort((x, y) => (nums[x] ?? -1).compareTo(nums[y] ?? -1));
    ordered = [for (final i in idx) found[i]];
  } else {
    ordered = found;
  }
  return [
    for (var i = 0; i < ordered.length; i++)
      ordered[i].title.isEmpty
          ? Chapter(id: ordered[i].id, title: 'Chapter ${i + 1}')
          : ordered[i],
  ];
}

/// Thumbnail links to one-image reader pages, in page order. They must
/// share one address pattern that ends in the page number.
List<String> galleryPageLinks(Document doc, String titleUrl) {
  final page = Uri.parse(titleUrl);
  final groups = <String, Map<int, String>>{};
  for (final a in doc.querySelectorAll('a[href]')) {
    if (a.querySelector('img') == null && a.querySelector('[style*="background"]') == null) continue;
    final url = absoluteUrl(titleUrl, a.attributes['href']);
    if (url.isEmpty || url == titleUrl) continue;
    final u = Uri.parse(url);
    if (!sameSite(u, page) || _imageFileRe.hasMatch(u.path) || tagNamespaceOf(u) != null) continue;
    final path = u.path.replaceAll(RegExp(r'/+$'), '');
    final m = RegExp(r'^(.*?)(\d+)$').firstMatch(path);
    if (m == null) continue;
    // Pattern = path with the trailing number removed, and any hash-like
    // segment (/s/abc123/…) generalised.
    final pattern = m.group(1)!.replaceAll(RegExp(r'/[0-9a-f]{8,}/'), '/#/');
    final n = int.parse(m.group(2)!);
    (groups[pattern] ??= <int, String>{}).putIfAbsent(n, () => url);
  }
  Map<int, String>? best;
  for (final g in groups.values) {
    if (g.length < 3) continue;
    // Real page numbers start at 0/1 and run close together; links to
    // related galleries (large, scattered ids) don't.
    final nums = g.keys.toList()..sort();
    if (nums.first > 1 || nums.last - nums.first > g.length * 3) continue;
    if (best == null || g.length > best.length) best = g;
  }
  if (best == null) return const [];
  final nums = best.keys.toList()..sort();
  return [for (final n in nums) best[n]!];
}

bool _goodChapterTitle(String t) =>
    t.isNotEmpty && t.length <= 120 && !_genericTitles.contains(t.toLowerCase());

// ---------------------------------------------------------------------------
// Chapter images

final RegExp _scriptImageRe = RegExp(
    r'''https?:(?:\\?/){2}[^"'\s<>()]+?\.(?:jpe?g|png|webp|avif|gif)(?:\?[^"'\s<>()]*)?''',
    caseSensitive: false);

/// Finds a chapter's page images: the biggest group of images that share a
/// parent element, or image addresses listed in the page's scripts.
List<String> findPageImages(Document doc, String pageUrl) {
  final groups = <Element, List<String>>{};
  final order = <Element>[];
  for (final img in doc.querySelectorAll('img')) {
    if (_tooSmall(img) || inChrome(img)) continue;
    final url = fullImageOf(img, pageUrl);
    if (url.isEmpty || isJunkImage(url)) continue;
    var parent = img.parent;
    while (parent != null &&
        (parent.localName == 'a' ||
            parent.localName == 'picture' ||
            parent.localName == 'noscript' ||
            (parent.children.length == 1 && parent.localName == 'div'))) {
      parent = parent.parent;
    }
    if (parent == null) continue;
    final box = parent;
    final list = groups.putIfAbsent(box, () {
      order.add(box);
      return <String>[];
    });
    if (!list.contains(url)) list.add(url);
  }
  var best = <String>[];
  for (final p in order) {
    if (groups[p]!.length > best.length) best = groups[p]!;
  }

  final scriptImages = <String>[];
  for (final s in doc.querySelectorAll('script')) {
    for (final m in _scriptImageRe.allMatches(s.text)) {
      final url = m.group(0)!.replaceAll(r'\/', '/');
      if (!isJunkImage(url) && !scriptImages.contains(url)) scriptImages.add(url);
    }
  }

  if (best.length >= 3) return best;
  if (scriptImages.length >= 3 && scriptImages.length > best.length) return scriptImages;
  return best.isNotEmpty ? best : scriptImages;
}

/// On a one-image-per-page reader page, the main image.
String findMainImage(Document doc, String pageUrl) {
  var bestUrl = '';
  var bestScore = -1000;
  for (final img in doc.querySelectorAll('img')) {
    final url = imageUrlOf(img, pageUrl);
    if (url.isEmpty || isJunkImage(url)) continue;
    var score = 0;
    if (inChrome(img)) score -= 10;
    if (_tooSmall(img)) score -= 10;
    if (img.parent?.localName == 'a') score += 2;
    final w = _dim(img, 'width') ?? 0;
    final h = _dim(img, 'height') ?? 0;
    if (w >= 400 || h >= 500) score += 3;
    Element? cur = img.parent;
    for (var d = 0; cur != null && d < 4; d++) {
      final idc = '${cur.id} ${cur.className}'.toLowerCase();
      if (RegExp(r'image|img|reader|viewer|page|content|gallery').hasMatch(idc)) {
        score += 2;
        break;
      }
      cur = cur.parent;
    }
    if (score > bestScore) {
      bestScore = score;
      bestUrl = url;
    }
  }
  return bestUrl;
}

/// Picture arrays some readers keep in JSON (`"images":[...]`).
List<String> imagesFromJsonText(String text) {
  try {
    final data = jsonDecode(text);
    final out = <String>[];
    void walk(Object? v) {
      if (v is String && _scriptImageRe.hasMatch(v)) {
        out.add(v);
      } else if (v is List) {
        v.forEach(walk);
      } else if (v is Map) {
        v.values.forEach(walk);
      }
    }

    walk(data);
    return out;
  } catch (_) {
    return const [];
  }
}

/// A short name for a site from its page.
String siteNameFrom(Document doc, String fallback) {
  final og = doc.querySelector('meta[property="og:site_name"]')?.attributes['content'];
  if (og != null && collapse(og).isNotEmpty) return collapse(og);
  final title = collapse(doc.querySelector('title')?.text ?? '');
  if (title.isNotEmpty) {
    final first = title.split(RegExp(r'\s[|\-–—:]\s')).first.trim();
    if (first.isNotEmpty && first.length <= 40) return first;
  }
  return fallback;
}
