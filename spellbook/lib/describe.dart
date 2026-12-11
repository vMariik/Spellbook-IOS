import 'db.dart';
import 'models.dart';

/// Turns a plain description ("a blue slime girl buys a defective android
/// boy, sci-fi, western") into tags the catalog actually has, offline.
///
/// Words and two- or three-word phrases are looked up as tag names (with a
/// few everyday synonyms), the most specific match wins, and gendered tags
/// are kept generic unless the phrase itself says girl or boy.
class Describer {
  Describer(this.db);
  final AppDb db;

  static const _stop = {
    'a', 'an', 'the', 'and', 'or', 'of', 'to', 'in', 'on', 'at', 'for', 'with', 'by', 'from', 'is', 'are', 'was',
    'were', 'be', 'been', 'it', 'its', 'that', 'this', 'who', 'which', 'what', 'where', 'when', 'his', 'her', 'their',
    'they', 'them', 'he', 'she', 'him', 'i', 'me', 'my', 'you', 'kind', 'sort', 'like', 'looks', 'look', 'looking',
    'some', 'one', 'into', 'gets', 'get', 'got', 'has', 'have', 'had', 'could', 'would', 'maybe', 'about', 'very',
    'really', 'just', 'comic', 'comics', 'story', 'manga', 'doujin', 'doujinshi', 'thing', 'both', 'buys', 'buy',
    'bought', 'remember', 'think', 'dont', 'not', 'there', 'then', 'also', 'setting', 'set', 'kinda', 'lot',
  };

  /// Everyday words → tag names to try (first that exists wins).
  static const _synonyms = <String, List<String>>{
    'futa': ['futanari'],
    'dickgirl': ['futanari'],
    'trap': ['femboy', 'trap'],
    'femboy': ['femboy', 'tomgirl'],
    'android': ['robot', 'android'],
    'robot': ['robot'],
    'cyborg': ['cyborg', 'robot'],
    'defective': ['robot'],
    'alien': ['alien girl', 'alien', 'aliens'],
    'aliens': ['aliens', 'alien'],
    'slime': ['slime girl', 'slime'],
    'goo': ['slime girl', 'slime'],
    'futuristic': ['sci-fi', 'science fiction'],
    'future': ['sci-fi', 'science fiction'],
    'scifi': ['sci-fi', 'science fiction'],
    'space': ['sci-fi', 'science fiction'],
    'western': ['western'],
    'boobs': ['big breasts'],
    'busty': ['big breasts'],
    'milf': ['milf'],
    'mom': ['mother', 'milf'],
    'teacher': ['teacher'],
    'nurse': ['nurse'],
    'maid': ['maid'],
    'elf': ['elf'],
    'demon': ['demon girl', 'demon'],
    'succubus': ['succubus'],
    'monster': ['monster girl', 'monster'],
    'tentacle': ['tentacles'],
    'tentacles': ['tentacles'],
    'yuri': ['yuri', 'lesbians'],
    'lesbian': ['yuri', 'lesbians'],
    'gay': ['yaoi', 'males only'],
    'colour': ['full color'],
    'color': ['full color'],
    'colored': ['full color'],
    'cheating': ['netorare', 'cheating'],
    'ntr': ['netorare'],
    'pregnant': ['pregnant'],
    'shrink': ['shrinking', 'giantess'],
    'giant': ['giantess'],
    'blue': ['blue skin'],
    'catgirl': ['catgirl'],
    'cat': ['catgirl'],
    'bunny': ['bunny girl'],
    'vampire': ['vampire'],
    'witch': ['witch'],
    'school': ['schoolgirl uniform', 'school'],
    'office': ['office lady'],
    'beach': ['swimsuit', 'beach'],
    'pokemon': ['pokemon'],
  };

  static const _girl = {'girl', 'girls', 'woman', 'women', 'lady', 'female', 'she', 'her'};
  static const _boy = {'boy', 'boys', 'man', 'men', 'guy', 'male', 'he', 'him', 'shota'};

  static String _singular(String w) {
    if (w.length > 4 && w.endsWith('ies')) return '${w.substring(0, w.length - 3)}y';
    if (w.length > 3 && w.endsWith('s') && !w.endsWith('ss')) return w.substring(0, w.length - 1);
    return w;
  }

  Future<List<Tag>> describe(String text) async {
    final words = text
        .toLowerCase()
        .replaceAll(RegExp(r"[’']"), '')
        .split(RegExp(r'[^a-z0-9\-]+'))
        .where((w) => w.isNotEmpty)
        .toList();
    titleWords.clear();
    if (words.isEmpty) return const [];
    // Phrases to look up, longest first, remembering which words they cover.
    final phrases = <(String, int, int)>[];
    for (var n = 3; n >= 1; n--) {
      for (var i = 0; i + n <= words.length; i++) {
        final ws = words.sublist(i, i + n);
        if (n == 1 && _stop.contains(ws.first)) continue;
        if (ws.first == 'a' || ws.last == 'a') continue;
        phrases.add((ws.join(' '), i, i + n));
        if (n == 1) phrases.add((_singular(ws.first), i, i + 1));
        if (n == 2) phrases.add(('${ws[0]} ${_singular(ws[1])}', i, i + 2));
      }
    }
    final names = <String>{for (final p in phrases) p.$1};
    for (final w in words) {
      names.addAll(_synonyms[w] ?? const []);
      names.addAll(_synonyms[_singular(w)] ?? const []);
    }
    final found = await db.tagsNamed(names.toList());
    final byName = <String, List<TagCount>>{};
    for (final t in found) {
      byName.putIfAbsent(t.tag.name, () => []).add(t);
    }

    final used = List.filled(words.length, false);
    final picked = <Tag>[];
    final pickedNames = <String>{};

    bool genderNear(Set<String> g, int from, int to) {
      for (var k = from - 1; k <= to; k++) {
        if (k >= 0 && k < words.length && g.contains(words[k])) return true;
      }
      return false;
    }

    void take(String name, int from, int to) {
      final options = byName[name];
      if (options == null || pickedNames.contains(name)) return;
      final girl = name.contains('girl') || genderNear(_girl, from, to);
      final boy = !girl && genderNear(_boy, from, to);
      // Who-type tags first (artist, series, character), then gendered, then plain tags.
      TagCount? best;
      // What the comic is about beats who made it: single everyday words
      // ("blue", "android") are also artist and series names.
      final single = to - from == 1;
      int rank(TagCount t) => switch (t.tag.ns) {
            'female' => girl ? 7 : 5,
            'male' => boy ? 7 : 5,
            'tag' || 'type' || 'mixed' || 'other' => 6,
            'series' || 'character' => single ? (t.count >= 30 ? 2 : -1) : 4,
            'artist' || 'group' => single ? -1 : 3,
            _ => 0,
          };
      for (final o in options) {
        if (rank(o) < 0) continue;
        if (best == null || rank(o) > rank(best) || (rank(o) == rank(best) && o.count > best.count)) best = o;
      }
      if (best == null) return;
      var tag = best.tag;
      // A gendered tag the description doesn't gender: search it generically.
      if ((tag.ns == 'female' && !girl) || (tag.ns == 'male' && !boy)) tag = Tag('tag', tag.name);
      picked.add(tag);
      pickedNames.add(name);
      for (var k = from; k < to; k++) {
        used[k] = true;
      }
    }

    for (final (name, from, to) in phrases) {
      if (used.sublist(from, to).any((u) => u)) continue;
      if (to - from == 1) {
        // An everyday word: its usual tag first ("futa" → futanari).
        final syn = _synonyms[words[from]] ?? _synonyms[_singular(words[from])];
        final hit = syn?.firstWhere(byName.containsKey, orElse: () => '');
        if (hit != null && hit.isNotEmpty) {
          take(hit, from, to);
          // Other names for the same thing count too ("alien girl", "aliens").
          for (final other in syn!) {
            if (other != hit && byName.containsKey(other)) {
              take(other, from, to);
            }
          }
          if (used[from]) continue;
        }
      }
      if (byName.containsKey(name)) take(name, from, to);
    }
    for (var i = 0; i < words.length; i++) {
      if (used[i]) continue;
      for (final syn in _synonyms[words[i]] ?? _synonyms[_singular(words[i])] ?? const <String>[]) {
        if (byName.containsKey(syn)) {
          take(syn, i, i + 1);
          break;
        }
      }
    }
    // Words still unexplained: tags built on them ("spaceship" → "spaceship
    // sex"), and the word itself in titles.
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (used[i] || _stop.contains(w) || w.length < 3 || _girl.contains(w) || _boy.contains(w)) continue;
      final more = await db.tagsContaining(_singular(w));
      for (final t in more) {
        if (pickedNames.add(t.tag.name)) picked.add(Tag(t.tag.ns == 'female' || t.tag.ns == 'male' ? 'tag' : t.tag.ns, t.tag.name));
      }
      titleWords.add(w);
    }
    return picked;
  }

  /// Words of the last description that matched no tag; searched in titles.
  final List<String> titleWords = [];

  /// The search for a description: comics with any of the tags, those with
  /// the most of them first ("~tag" terms).
  String looseQuery(List<Tag> tags) =>
      [for (final t in tags) '~${t.token}', for (final w in titleWords) '~$w'].join(' ');
}
