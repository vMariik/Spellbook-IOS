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

/// Recent related-comic searches, so opening a comic runs each only once
/// (versions and volumes use the same ones).
final Map<String, (DateTime, List<Article>)> _related = {};

Future<List<Article>> _relatedSearch(String q) async {
  final have = _related[q];
  if (have != null && DateTime.now().difference(have.$1).inSeconds < 20) return have.$2;
  final r = q.startsWith(_sameTitle)
      ? await db.sameTitle(q.substring(_sameTitle.length), sources: store.enabledSourceNames)
      : await db.search(q, sources: store.enabledSourceNames, limit: 200);
  if (_related.length > 40) _related.clear();
  _related[q] = (DateTime.now(), r);
  return r;
}

const String _sameTitle = '\u0000same:';

/// Forgets cached related searches (after new comics were saved).
void forgetRelated() => _related.clear();

/// Versions of [a] found in the local index, by language.
Future<Map<String, List<Article>>> localVersions(Article a, List<Tag> tags) async {
  final queries = _queries(a, tags);
  final found = <String, Article>{};
  for (final q in queries) {
    final results = await _relatedSearch(q);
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
            final keep = [
              for (final x in r.items)
                if (sameComic(a.title, x.title) || sameSeries(a.title, x.title)) x,
            ];
            if (keep.isNotEmpty) {
              await db.addListed(keep, order: () => top - (seq++), detailDone: !engine.needsDetail);
              break;
            }
          }
        } catch (_) {}
      }(),
  ]);
  forgetRelated();
  return localVersions(a, tags);
}

List<String> _queries(Article a, List<Tag> tags) {
  final clean = violetTags(tags);
  final out = <String>[
    for (final t in clean.where((t) => t.ns == 'artist').take(2)) t.token,
    for (final t in clean.where((t) => t.ns == 'group').take(1)) t.token,
  ];
  // Same title: found through the duplicate index (fast at any size).
  final same = dupTitle(a.title);
  if (same.replaceAll(' ', '').length >= 4) out.add('$_sameTitle$same');
  // A title-word search reads every comic, so it's only used when the
  // comic has no artist or group to go by.
  if (out.length <= 1) {
    final words = _words(coreTitle(a.title)).toList()..sort((x, y) => y.length.compareTo(x.length));
    if (words.isNotEmpty) out.add(words.take(2).join(' '));
  }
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


// ---------------------------------------------------------------------------
// Other volumes of a series

const Set<String> _volumeWords = {
  'vol', 'volume', 'ch', 'chapter', 'chap', 'part', 'pt', 'ep', 'episode',
  'no', 'act', 'book', 'season', 'story', 'kan', 'wa', 'hen',
  'zenpen', 'chuuhen', 'kouhen', 'kohen', 'joukan', 'gekan', 'final',
};

final RegExp _roman = RegExp(r'^(i|ii|iii|iv|v|vi|vii|viii|ix|x|xi|xii)$');

/// The title with volume/part markers removed: what all volumes share.
String seriesKey(String title) {
  final core = coreTitle(title.replaceAll('前編', ' zenpen ').replaceAll('後編', ' kouhen ')
      .replaceAll('中編', ' chuuhen '));
  return core
      .split(' ')
      .where((w) =>
          w.isNotEmpty &&
          !RegExp(r'^\d+$').hasMatch(w) &&
          !_roman.hasMatch(w) &&
          !_volumeWords.contains(w))
      .join(' ');
}

/// Another volume or part of the same series (not the same comic).
bool sameSeries(String a, String b) {
  final ka = seriesKey(a).split(' ').where((w) => w.length > 1).toSet();
  final kb = seriesKey(b).split(' ').where((w) => w.length > 1).toSet();
  if (ka.isEmpty || kb.isEmpty) return false;
  final common = ka.intersection(kb).length;
  if (common / ka.union(kb).length < 0.8) return false;
  return !sameComic(a, b);
}

/// Japanese part words: 1st half, middle, 2nd half.
int? _partOf(String title) {
  final t = title.toLowerCase();
  if (t.contains('zenpen') || title.contains('前編') || t.contains('joukan') || title.contains('上巻')) return 1;
  if (t.contains('chuuhen') || title.contains('中編')) return 2;
  if (t.contains('kouhen') || t.contains('kohen') || title.contains('後編') || t.contains('gekan') || title.contains('下巻')) {
    return 3;
  }
  return null;
}

/// The volume number in a title (null if none), ignoring part words.
double? _baseNumber(String title) {
  final t = title.replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)|\{[^}]*\}'), ' ').split(RegExp(r'\s[|｜]\s')).first.toLowerCase();
  final marked = RegExp(r'(?:vol(?:ume)?|ch(?:apter)?|part|pt|ep(?:isode)?|act|book|no)\.?\s*#?(\d+(?:\.\d+)?)')
      .firstMatch(t);
  if (marked != null) return double.tryParse(marked.group(1)!);
  final words = t.split(RegExp(r'[^a-z0-9.]+')).map((w) => w.replaceAll(RegExp(r'^\.+|\.+$'), '')).where((w) => w.isNotEmpty).toList();
  for (final w in words.reversed) {
    final n = double.tryParse(w);
    if (n != null && n < 1000) return n;
    if (_roman.hasMatch(w)) {
      const values = ['i', 'ii', 'iii', 'iv', 'v', 'vi', 'vii', 'viii', 'ix', 'x', 'xi', 'xii'];
      return values.indexOf(w) + 1.0;
    }
  }
  return null;
}

/// A sort value for a volume: "3 Zenpen" → 3.1, "Kouhen" → 2,
/// "Vol. 4" → 4 (null if the title has no number or part word).
double? volumeNumber(String title) {
  final base = _baseNumber(title);
  final part = _partOf(title);
  if (base != null && part != null) return base + part / 10;
  if (part != null) return part == 1 ? 1 : (part == 2 ? 1.5 : 2);
  return base;
}

/// A short label: "#3", "#3 · Part 1", "Part 2".
String? volumeLabel(String title) {
  final base = _baseNumber(title);
  final part = _partOf(title);
  final partText = part == null ? null : (part == 1 ? 'Part 1' : (part == 2 ? 'Middle' : 'Part 2'));
  if (base != null) {
    final n = base == base.roundToDouble() ? '${base.toInt()}' : '$base';
    return partText == null ? '#$n' : '#$n · $partText';
  }
  return partText;
}

/// The series this comic belongs to (including itself), in order, from
/// the local index. Only volumes in the comic's own language (or with no
/// language tag). Empty when no other volume is known.
Future<List<Article>> localVolumes(Article a, List<Tag> tags) async {
  final own = languageOf(tags);
  final found = <String, Article>{};
  for (final q in _queries(a, tags)) {
    final results = await _relatedSearch(q);
    for (final r in results) {
      if (r.key == a.key || !sameSeries(a.title, r.title)) continue;
      final lang = languageOf(r.tags);
      if (own != 'unknown' && lang != 'unknown' && lang != own) continue;
      // One copy per volume number (the same volume can be on several sites).
      found.putIfAbsent('${volumeNumber(r.title) ?? r.title}', () => r);
    }
  }
  if (found.isEmpty) return const [];
  found.remove('${volumeNumber(a.title) ?? a.title}');
  final all = [a, ...found.values];
  all.sort((x, y) => (volumeNumber(x.title) ?? 1).compareTo(volumeNumber(y.title) ?? 1));
  return all;
}
