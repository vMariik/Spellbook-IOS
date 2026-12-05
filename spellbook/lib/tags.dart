/// Violet's tag model, applied to every site's tags before they're saved.
///
/// Violet (from its Hitomi/E-Hentai data) uses these namespaces:
///   female:  male:  tag:  artist:  group:  series:  character:
///   language: (searched as lang:)  type:  uploader:
/// Names are lower case with spaces, written with `_` in searches
/// (`female:big_breasts`). Types are Violet's: doujinshi, manga, artistcg,
/// gamecg, imageset, western, non-h, cosplay, asianporn, misc.
library;

import 'models.dart';

const Map<String, String> _nsMap = {
  'female': 'female',
  'f': 'female',
  'male': 'male',
  'm': 'male',
  'tag': 'tag',
  'tags': 'tag',
  'mixed': 'tag',
  'x': 'tag',
  'other': 'tag',
  'o': 'tag',
  'misc': 'tag',
  'temp': 'tag',
  'genre': 'tag',
  'content': 'tag',
  'artist': 'artist',
  'artists': 'artist',
  'author': 'artist',
  'cosplayer': 'artist',
  'group': 'group',
  'groups': 'group',
  'circle': 'group',
  'series': 'series',
  'parody': 'series',
  'character': 'character',
  'characters': 'character',
  'language': 'language',
  'lang': 'language',
  'type': 'type',
  'category': 'type',
  'uploader': 'uploader',
};

/// E-Hentai "language:" values that aren't languages.
const Set<String> _languageFlags = {'translated', 'rewrite', 'speechless', 'text cleaned'};

/// Types that are picture sets rather than comics.
const Set<String> pictureSetTypes = {
  'imageset',
  'artistcg',
  'gamecg',
  'cosplay',
  'asianporn',
  'misc',
  'pictures',
  'picture',
  'photo',
  'photos',
  'real',
};

String normalizeType(String v) {
  final t = v.toLowerCase().replaceAll(RegExp(r'[\s_]+'), '');
  return switch (t) {
    'artistcgsets' || 'artistcgs' => 'artistcg',
    'gamecgsets' || 'gamecgs' => 'gamecg',
    'imagesets' || 'pictureset' || 'picturesets' => 'imageset',
    'nonh' => 'non-h',
    'doujin' => 'doujinshi',
    _ => t,
  };
}

/// One tag in Violet's form, or null to drop it.
Tag? violetTag(String ns, String name) {
  final mapped = _nsMap[ns.trim().toLowerCase()];
  var n = name.trim().toLowerCase().replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ');
  if (n.isEmpty || n.length > 80) return null;
  if (mapped == null) return Tag('tag', n);
  if (mapped == 'type') return Tag('type', normalizeType(n));
  if (mapped == 'language') {
    if (_languageFlags.contains(n)) return Tag('tag', n);
    n = n.split(' ').first; // "english language" → "english"
  }
  return Tag(mapped, n);
}

List<Tag> violetTags(Iterable<Tag> tags) {
  final out = <Tag>[];
  for (final t in tags) {
    final v = violetTag(t.ns, t.name);
    if (v != null && !out.contains(v)) out.add(v);
  }
  return out;
}

/// E-Hentai marks picture sets inside comic categories with these tags.
const Set<String> pictureSetTags = {
  'western imageset',
  'western cg',
  'variant set',
  'artbook',
  'game sprite',
  'photo set',
};

bool isPictureSet(Iterable<Tag> tags) => tags.any((t) =>
    (t.ns == 'type' && pictureSetTypes.contains(normalizeType(t.name))) ||
    (t.ns != 'type' && pictureSetTags.contains(t.name.toLowerCase().replaceAll('_', ' '))));


/// Some sites (HentaiFox and its sisters) list several languages per
/// comic: "english" on nearly everything, plus the original's language.
/// Keeps the one language the comic is actually in:
///  * a language other than English/Japanese wins (spanish, chinese, …);
///  * else English when marked translated or the title isn't Japanese;
///  * else Japanese.
List<Tag> keepReadingLanguage(List<Tag> tags, String title) {
  final langs = [for (final t in tags) if (t.ns == 'language') t.name];
  if (langs.length <= 1) return tags;
  final translated = tags.any((t) => t.name == 'translated');
  final others = langs.where((l) => l != 'english' && l != 'japanese').toList();
  String keep;
  if (others.isNotEmpty) {
    keep = others.first;
  } else if (translated || !RegExp(r'[぀-ヿ一-鿿]').hasMatch(title)) {
    keep = langs.contains('english') ? 'english' : langs.first;
  } else {
    keep = 'japanese';
  }
  return [
    for (final t in tags)
      if (t.ns != 'language' || t.name == keep) t,
  ];
}
