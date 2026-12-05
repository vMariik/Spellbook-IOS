/// Finding the same comic in other languages: same artist (or group) and
/// the same core title once the bracketed extras sites add are removed
/// ("[Artist] Title (Parody) [Spanish] [Group]" → "title").
library;

import 'db.dart';
import 'engine/engine.dart';
import 'models.dart';
import 'store.dart';
import 'tags.dart';

/// The title without bracketed parts, lower case, words only.
String coreTitle(String title) {
  var t = title;
  for (final re in [
    RegExp(r'\[[^\]]*\]'),
    RegExp(r'\([^)]*\)'),
    RegExp(r'\{[^}]*\}'),
    RegExp(r'【[^】]*】'),
    RegExp(r'（[^）]*）'),
  ]) {
    t = t.replaceAll(re, ' ');
  }
  // A " | " often separates the original and translated titles.
  t = t.split(RegExp(r'\s[|｜]\s')).first;
  return t
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

Set<String> _words(String core) =>
    core.split(' ').where((w) => w.length > 1 || RegExp(r'^\d$').hasMatch(w)).toSet();

/// Whether two titles name the same comic.
bool sameComic(String a, String b) {
  final x = _words(coreTitle(a));
  final y = _words(coreTitle(b));
  if (x.isEmpty || y.isEmpty) return false;
  // Different volume/part numbers are different comics.
  bool isNum(String w) => RegExp(r'^\d+$').hasMatch(w);
  if (x.where(isNum).toSet().difference(y.where(isNum).toSet()).isNotEmpty ||
      y.where(isNum).toSet().difference(x.where(isNum).toSet()).isNotEmpty) {
    return false;
  }
  final common = x.intersection(y).length;
  final union = x.union(y).length;
  if (common / union >= 0.6) return true;
  // One title contains the other (extra subtitle words).
  final small = x.length <= y.length ? x : y;
  return small.length >= 2 && common == small.length;
}

/// The language of a comic from its tags ('unknown' when it has none).
String languageOf(List<Tag> tags) {
  for (final t in violetTags(tags)) {
    if (t.ns == 'language') return t.name;
  }
  return 'unknown';
}

/// Versions of [a] found in the local index, by language.
Future<Map<String, List<Article>>> localVersions(Article a, List<Tag> tags) async {
  final queries = _queries(a, tags);
  final found = <String, Article>{};
  for (final q in queries) {
    final results = await db.search(q, sources: store.enabledSourceNames, limit: 400);
    for (final r in results) {
      if (r.key != a.key && sameComic(a.title, r.title)) found[r.key] = r;
    }
  }
  return _byLanguage(found.values, languageOf(tags));
}

/// Asks every site that has a search for this comic, saves what it finds
/// to the index, and returns all versions by language.
Future<Map<String, List<Article>>> siteVersions(Article a, List<Tag> tags) async {
  final words = _words(coreTitle(a.title)).toList()..sort((x, y) => y.length.compareTo(x.length));
  final titleWords = words.take(4).join(' ');
  final artists = [for (final t in violetTags(tags)) if (t.ns == 'artist') t.token];
  final query = [if (artists.isNotEmpty) artists.first, titleWords].join(' ').trim();
  if (query.isEmpty) return localVersions(a, tags);
  final top = await db.maxOrder() + 1000;
  var seq = 0;
  await Future.wait([
    for (final s in store.enabledSources)
      () async {
        final engine = createEngine(s);
        if (!engine.canWebSearch) return;
        try {
          // Site searches don't all understand artist:, so also try the
          // plain title words.
          for (final q in {query, titleWords}) {
            if (q.isEmpty) continue;
            final r = await engine.webSearch(q, null);
            final keep = [for (final x in r.items) if (sameComic(a.title, x.title)) x];
            if (keep.isNotEmpty) {
              await db.addListed(keep, order: () => top - (seq++), detailDone: !engine.needsDetail);
              break;
            }
          }
        } catch (_) {}
      }(),
  ]);
  return localVersions(a, tags);
}

List<String> _queries(Article a, List<Tag> tags) {
  final clean = violetTags(tags);
  final out = <String>[
    for (final t in clean.where((t) => t.ns == 'artist').take(2)) t.token,
    for (final t in clean.where((t) => t.ns == 'group').take(1)) t.token,
  ];
  final words = _words(coreTitle(a.title)).toList()..sort((x, y) => y.length.compareTo(x.length));
  if (words.isNotEmpty) out.add(words.take(2).join(' '));
  return out;
}

Map<String, List<Article>> _byLanguage(Iterable<Article> items, String own) {
  final out = <String, List<Article>>{};
  for (final r in items) {
    final lang = languageOf(r.tags);
    (out[lang] ??= <Article>[]).add(r);
  }
  // The comic's own language first, then alphabetical.
  final keys = out.keys.toList()
    ..sort((x, y) => x == own ? -1 : (y == own ? 1 : x.compareTo(y)));
  return {for (final k in keys) k: out[k]!};
}
