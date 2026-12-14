/// Violet-style search queries.
///
///   romance                 title or any tag contains / equals "romance"
///   tag:school_life         has the tag "school life"
///   artist:oda -tag:horror  by that artist, without the horror tag
///   source:mangadex         only that site
library;

import 'models.dart';

const Map<String, String> namespaceAliases = {
  'genre': 'tag',
  'genres': 'tag',
  'tags': 'tag',
  'theme': 'tag',
  'author': 'artist',
  'authors': 'artist',
  'artists': 'artist',
  'lang': 'language',
  'parody': 'series',
  'circle': 'group',
  'groups': 'group',
  'characters': 'character',
  'site': 'source',
  'f': 'female',
  'm': 'male',
  'mixed': 'tag',
  'x': 'tag',
  'other': 'tag',
  'o': 'tag',
  'misc': 'tag',
  'category': 'type',
  'cosplayer': 'artist',
};

class QueryTerm {
  const QueryTerm({required this.value, this.ns, this.exclude = false});
  final String? ns;
  final String value;
  final bool exclude;
}

List<QueryTerm> parseQuery(String query) {
  final out = <QueryTerm>[];
  for (var tok in query.trim().split(RegExp(r'\s+'))) {
    if (tok.isEmpty) continue;
    var exclude = false;
    if (tok.startsWith('-') && tok.length > 1) {
      exclude = true;
      tok = tok.substring(1);
    }
    final colon = tok.indexOf(':');
    if (colon > 0 && colon < tok.length - 1) {
      var ns = tok.substring(0, colon).toLowerCase();
      ns = namespaceAliases[ns] ?? ns;
      final value = tok.substring(colon + 1).replaceAll('_', ' ').toLowerCase();
      out.add(QueryTerm(ns: ns, value: value, exclude: exclude));
    } else {
      out.add(QueryTerm(value: tok.replaceAll('_', ' ').toLowerCase(), exclude: exclude));
    }
  }
  return out;
}

class SqlWhere {
  const SqlWhere(this.sql, this.args);
  final String sql;
  final List<Object?> args;
}

/// The stored namespaces a search namespace matches.
List<String> tagNamespacesFor(String ns) => switch (ns) {
      'tag' => const ['tag', 'female', 'male'],
      'female' => const ['female', 'tag'],
      'male' => const ['male', 'tag'],
      _ => [ns],
    };

String _likeEscape(String s) =>
    s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

/// Builds the WHERE clause for the `articles a` table.
/// [sources] maps enabled source ids to their names.
SqlWhere buildWhere(
  List<QueryTerm> terms, {
  required Map<String, String> sources,
  List<Tag> excluded = const [],
  bool Function(String ns, String name, bool exclude)? perRow,
  bool Function(String word)? ftsWord,
}) {
  if (sources.isEmpty) return const SqlWhere('0', []);
  final parts = <String>[];
  final args = <Object?>[];

  // Sites: any of the "source:" ones asked for (several add up), minus any
  // "-source:" ones.
  Set<String> matching(String v) => sources.entries
      .where((e) => e.value.toLowerCase().contains(v) || e.key == v)
      .map((e) => e.key)
      .toSet();
  final wanted = terms.where((t) => t.ns == 'source' && !t.exclude).toList();
  var ids = wanted.isEmpty
      ? sources.keys.toList()
      : sources.keys.where({for (final t in wanted) ...matching(t.value)}.contains).toList();
  for (final t in terms.where((t) => t.ns == 'source' && t.exclude)) {
    final m = matching(t.value);
    ids = ids.where((id) => !m.contains(id)).toList();
  }
  if (ids.isEmpty) return const SqlWhere('0', []);
  parts.add('a.source_id IN (${List.filled(ids.length, '?').join(',')})');
  args.addAll(ids);

  // Sites file the same tag differently: e-hentai as female:/male:, most
  // others as a plain tag:. So tag:x matches all three, and female:x /
  // male:x also match a plain tag:x. Tags live in tag_names (one row per
  // distinct tag) and article_tags (comic id, tag id): each condition is a
  // set of comic ids SQLite builds once per search.
  //
  // A rare tag is best looked up as a set of comics; a common one (tens of
  // thousands of comics) is faster checked comic by comic while walking
  // the results in order.
  String tagSet(String ns, String name, [bool exclude = false]) {
    final nss = tagNamespacesFor(ns);
    final tids = 'SELECT id FROM tag_names WHERE ns IN (${List.filled(nss.length, '?').join(',')}) AND name = ?';
    return (perRow?.call(ns, name, exclude) ?? false)
        ? 'EXISTS (SELECT 1 FROM article_tags at WHERE at.aid = a.id AND at.tid IN ($tids))'
        : 'a.id IN (SELECT aid FROM article_tags WHERE tid IN ($tids))';
  }

  const anyTag =
      'a.id IN (SELECT aid FROM article_tags WHERE tid IN (SELECT id FROM tag_names WHERE name = ?))';

  for (final t in terms) {
    if (t.ns == 'source') continue;
    if (t.ns == 'language' && !t.exclude) {
      // Many sites don't say a comic's language (MultPorn, 8muses…);
      // those stay in a language search instead of all vanishing.
      parts.add("(a.lang = ? OR a.lang = '')");
      args.add(t.value);
    } else if (t.ns != null) {
      final cond = tagSet(t.ns!, t.value, t.exclude);
      parts.add(t.exclude ? 'NOT ($cond)' : cond);
      args
        ..addAll(tagNamespacesFor(t.ns!))
        ..add(t.value);
    } else if (ftsWord?.call(t.value) ?? false) {
      // Title words through the full-text index: whole words or their start.
      final cond = '(a.id IN (SELECT rowid FROM articles_fts WHERE articles_fts MATCH ?) OR $anyTag)';
      parts.add(t.exclude ? 'NOT $cond' : cond);
      args..add('"${t.value.replaceAll('"', '""')}"${t.value.length >= 3 ? '*' : ''}')..add(t.value);
    } else {
      final cond = "(a.title_lc LIKE ? ESCAPE '\\' OR $anyTag)";
      parts.add(t.exclude ? 'NOT $cond' : cond);
      args..add('%${_likeEscape(t.value)}%')..add(t.value);
    }
  }
  for (final tag in excluded) {
    parts.add('NOT (${tagSet(tag.ns, tag.name, true)})');
    args
      ..addAll(tagNamespacesFor(tag.ns))
      ..add(tag.name);
  }
  return SqlWhere(parts.join(' AND '), args);
}

/// The last word of a query, which autocomplete works on.
String lastToken(String query) {
  if (query.isEmpty || query.endsWith(' ')) return '';
  final i = query.lastIndexOf(' ');
  return i < 0 ? query : query.substring(i + 1);
}

/// Replaces the last word of [query] with [token] and adds a space.
String replaceLastToken(String query, String token) {
  final last = lastToken(query);
  final keep = query.substring(0, query.length - last.length);
  final neg = last.startsWith('-') ? '-' : '';
  return '$keep$neg$token ';
}
