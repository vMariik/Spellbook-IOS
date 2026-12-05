import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'models.dart';
import 'query.dart';
import 'tags.dart';
import 'versions.dart' show coreTitle;

/// The local index of every comic and tag found on the user's sites.
final AppDb db = AppDb();

class SourceCounts {
  const SourceCounts(this.total, this.detailed);
  final int total;
  final int detailed;
}

String _esc(String s) => s.replaceAll(r'\', r'\\').replaceAll('%', r'\%');

class AppDb {
  Database? _db;

  Database get _d {
    final d = _db;
    if (d == null) throw StateError('Database not open');
    return d;
  }

  Future<void> open() async {
    final path = p.join(await getDatabasesPath(), 'folio_index.db');
    _db = await openDatabase(
      path,
      version: 4,
      onUpgrade: (d, from, to) async {
        if (from < 2) {
          // Violet's namespaces: mixed/other → tag; "artist cg" → artistcg.
          await d.execute("UPDATE OR IGNORE tags SET ns = 'tag' WHERE ns IN ('mixed', 'other')");
          await d.execute("DELETE FROM tags WHERE ns IN ('mixed', 'other')");
          await d.execute("UPDATE OR IGNORE tags SET name = REPLACE(name, ' ', '') WHERE ns = 'type'");
        }
        if (from < 3) {
          // One reading language per comic (HentaiFox tags nearly everything
          // "english" too).
          final rows = await d.rawQuery(
              "SELECT article_key FROM tags WHERE ns = 'language' GROUP BY article_key HAVING COUNT(*) > 1");
          for (final r in rows) {
            final key = r['article_key'] as String;
            final title = (await d.rawQuery('SELECT title FROM articles WHERE key = ?', [key]))
                    .firstOrNull?['title'] as String? ??
                '';
            final tags = [
              for (final t in await d.rawQuery('SELECT ns, name FROM tags WHERE article_key = ?', [key]))
                Tag(t['ns'] as String, t['name'] as String),
            ];
            final keep = keepReadingLanguage(tags, title);
            for (final t in tags) {
              if (t.ns == 'language' && !keep.contains(t)) {
                await d.rawDelete(
                    "DELETE FROM tags WHERE article_key = ? AND ns = 'language' AND name = ?", [key, t.name]);
              }
            }
          }
        }
        if (from < 4) {
          await d.execute("ALTER TABLE articles ADD COLUMN dup TEXT NOT NULL DEFAULT ''");
          await d.execute('CREATE INDEX idx_articles_dup ON articles(dup)');
          await _fillDupKeys(d);
        }
      },
      onCreate: (d, v) async {
        await d.execute('CREATE TABLE articles('
            'key TEXT PRIMARY KEY, source_id TEXT NOT NULL, url TEXT NOT NULL, '
            'title TEXT NOT NULL, title_lc TEXT NOT NULL, cover TEXT NOT NULL DEFAULT \'\', '
            'detail INTEGER NOT NULL DEFAULT 0, added INTEGER NOT NULL, '
            "dup TEXT NOT NULL DEFAULT '')");
        await d.execute('CREATE INDEX idx_articles_dup ON articles(dup)');
        await d.execute('CREATE INDEX idx_articles_source ON articles(source_id, detail)');
        await d.execute('CREATE INDEX idx_articles_added ON articles(added)');
        await d.execute('CREATE TABLE tags('
            'article_key TEXT NOT NULL, ns TEXT NOT NULL, name TEXT NOT NULL, '
            'PRIMARY KEY(article_key, ns, name))');
        await d.execute('CREATE INDEX idx_tags_name ON tags(ns, name)');
        await d.execute('CREATE INDEX idx_tags_plain ON tags(name)');
      },
    );
  }

  Article _row(Map<String, Object?> r) => Article(
        sourceId: r['source_id'] as String,
        url: r['url'] as String,
        title: r['title'] as String,
        cover: (r['cover'] as String?) ?? '',
      );

  /// Saves comics found on a list page. Returns how many were new.
  /// [order] gives each new comic a sort value (higher = newer).
  Future<int> addListed(
    List<Article> items, {
    required int Function() order,
    bool detailDone = false,
  }) {
    return _d.transaction((txn) async {
      var added = 0;
      for (final a in items) {
        final existing = await txn.rawQuery(
            'SELECT cover FROM articles WHERE key = ?', [a.key]);
        if (existing.isEmpty) {
          await txn.rawInsert(
            'INSERT INTO articles(key, source_id, url, title, title_lc, cover, detail, added, dup) '
            'VALUES(?,?,?,?,?,?,?,?,?)',
            [
              a.key,
              a.sourceId,
              a.url,
              a.title,
              a.title.toLowerCase(),
              a.cover,
              detailDone ? 1 : 0,
              order(),
              dupKey(a.title, violetTags(a.tags)),
            ],
          );
          added++;
        } else if (((existing.first['cover'] as String?) ?? '').isEmpty &&
            a.cover.isNotEmpty) {
          await txn.rawUpdate(
              'UPDATE articles SET cover = ? WHERE key = ?', [a.cover, a.key]);
        }
        for (final t in violetTags(a.tags)) {
          await txn.rawInsert(
              'INSERT OR IGNORE INTO tags(article_key, ns, name) VALUES(?,?,?)',
              [a.key, t.ns, t.name]);
        }
      }
      return added;
    });
  }

  /// Stores the full tag list from a comic's page.
  Future<void> saveDetail(String key, List<Tag> tags) {
    return _d.transaction((txn) async {
      final clean = violetTags(tags);
      if (clean.isNotEmpty) {
        // Character tags may come from a site's character pages rather than
        // the comic's own page (MultPorn): keep them unless replaced.
        await txn.rawDelete(
            clean.any((t) => t.ns == 'character')
                ? 'DELETE FROM tags WHERE article_key = ?'
                : "DELETE FROM tags WHERE article_key = ? AND ns != 'character'",
            [key]);
        for (final t in clean) {
          await txn.rawInsert(
              'INSERT OR IGNORE INTO tags(article_key, ns, name) VALUES(?,?,?)',
              [key, t.ns, t.name]);
        }
      }
      await txn.rawUpdate('UPDATE articles SET detail = 1 WHERE key = ?', [key]);
      if (clean.isNotEmpty) {
        final row = await txn.rawQuery('SELECT title FROM articles WHERE key = ?', [key]);
        final title = row.firstOrNull?['title'] as String?;
        if (title != null) {
          await txn.rawUpdate('UPDATE articles SET dup = ? WHERE key = ?', [dupKey(title, clean), key]);
        }
      }
    });
  }

  Future<void> markDetailFailed(String key) =>
      _d.rawUpdate('UPDATE articles SET detail = -1 WHERE key = ?', [key]);

  Future<void> retryFailed(String sourceId) => _d.rawUpdate(
      'UPDATE articles SET detail = 0 WHERE source_id = ? AND detail = -1', [sourceId]);

  Future<List<Article>> pendingDetails(String sourceId, int limit) async {
    final rows = await _d.rawQuery(
        'SELECT * FROM articles WHERE source_id = ? AND detail = 0 ORDER BY added DESC LIMIT ?',
        [sourceId, limit]);
    return rows.map(_row).toList();
  }

  Future<SourceCounts> counts(String sourceId) async {
    final rows = await _d.rawQuery(
        'SELECT COUNT(*) AS total, SUM(CASE WHEN detail <> 0 THEN 1 ELSE 0 END) AS done '
        'FROM articles WHERE source_id = ?',
        [sourceId]);
    final r = rows.first;
    return SourceCounts(
        (r['total'] as num?)?.toInt() ?? 0, (r['done'] as num?)?.toInt() ?? 0);
  }

  /// The newest row so far: a search limited to rows up to it stays the
  /// same while indexing adds more, so scrolling never jumps.
  Future<int> lastRow() async {
    final r = await _d.rawQuery('SELECT MAX(rowid) AS m FROM articles');
    return (r.first['m'] as int?) ?? 0;
  }

  SqlWhere _cut(SqlWhere w, int? upTo) =>
      upTo == null ? w : SqlWhere('(${w.sql}) AND a.rowid <= ?', [...w.args, upTo]);

  Future<int> maxOrder() async {
    final rows = await _d.rawQuery('SELECT MAX(added) AS m FROM articles');
    return (rows.first['m'] as num?)?.toInt() ?? 0;
  }

  /// Merges a pack (see packs.dart) into the index of [sourceId]. Its comics
  /// go above everything already indexed, in the site's order. Returns how
  /// many were new.
  Future<int> importPack(String sourceId, String path) async {
    final before = (await _d.rawQuery('SELECT COUNT(*) AS c FROM articles WHERE source_id = ?', [sourceId]))
        .first['c'] as int;
    final top = await maxOrder();
    await _d.execute('ATTACH DATABASE ? AS pack', [path]);
    try {
      final maxOrd = ((await _d.rawQuery('SELECT MAX(ord) AS m FROM pack.articles')).first['m'] as int?) ?? 0;
      final base = top + maxOrd + 1000;
      await _d.transaction((txn) async {
        // The pack's tags are the complete ones: they replace what an earlier
        // on-phone index saved for the same comics.
        await txn.execute(
          "DELETE FROM tags WHERE article_key IN (SELECT ? || '::' || url FROM pack.articles)",
          [sourceId],
        );
        await txn.execute(
          'INSERT OR REPLACE INTO articles(key, source_id, url, title, title_lc, cover, detail, added, dup) '
          "SELECT ? || '::' || url, ?, url, title, title_lc, cover, detail, ? - ord, dup FROM pack.articles",
          [sourceId, sourceId, base],
        );
        await txn.execute(
          "INSERT OR IGNORE INTO tags(article_key, ns, name) SELECT ? || '::' || url, ns, name FROM pack.tags",
          [sourceId],
        );
      });
    } finally {
      await _d.execute('DETACH DATABASE pack');
    }
    final after = (await _d.rawQuery('SELECT COUNT(*) AS c FROM articles WHERE source_id = ?', [sourceId]))
        .first['c'] as int;
    return after - before;
  }

  Future<void> deleteSource(String sourceId) => _d.transaction((txn) async {
        await txn.rawDelete(
            'DELETE FROM tags WHERE article_key IN (SELECT key FROM articles WHERE source_id = ?)',
            [sourceId]);
        await txn.rawDelete('DELETE FROM articles WHERE source_id = ?', [sourceId]);
      });

  Future<void> clearAll() => _d.transaction((txn) async {
        await txn.rawDelete('DELETE FROM tags');
        await txn.rawDelete('DELETE FROM articles');
      });

  Future<List<Tag>> tagsFor(String key) async {
    final rows = await _d.rawQuery(
        'SELECT ns, name FROM tags WHERE article_key = ? ORDER BY ns, name', [key]);
    return [for (final r in rows) Tag(r['ns'] as String, r['name'] as String)];
  }

  Future<Map<String, List<Tag>>> tagsForKeys(List<String> keys) async {
    final out = <String, List<Tag>>{};
    for (var i = 0; i < keys.length; i += 400) {
      final chunk = keys.sublist(i, i + 400 > keys.length ? keys.length : i + 400);
      final rows = await _d.rawQuery(
          'SELECT article_key, ns, name FROM tags WHERE article_key IN '
          '(${List.filled(chunk.length, '?').join(',')})',
          chunk);
      for (final r in rows) {
        (out[r['article_key'] as String] ??= <Tag>[])
            .add(Tag(r['ns'] as String, r['name'] as String));
      }
    }
    return out;
  }

  /// Runs a search. [sort] is `latest`, `title` or `random`.
  Future<List<Article>> search(
    String query, {
    required Map<String, String> sources,
    List<Tag> excluded = const [],
    String sort = 'latest',
    int limit = 60,
    int offset = 0,
    bool dedupe = false,
    int? upTo,
  }) async {
    final where = _cut(buildWhere(parseQuery(query), sources: sources, excluded: excluded), upTo);
    final List<Map<String, Object?>> rows;
    if (dedupe) {
      // One row per duplicate group: the newest copy (SQLite returns the
      // other columns from the row that has the MAX).
      final order = switch (sort) {
        'title' => 'a.title_lc ASC',
        'random' => 'RANDOM()',
        _ => 'newest DESC',
      };
      rows = await _d.rawQuery(
        'SELECT a.*, MAX(a.added) AS newest FROM articles a WHERE ${where.sql} '
        'GROUP BY $_group ORDER BY $order LIMIT ? OFFSET ?',
        [...where.args, limit, offset],
      );
    } else {
      final order = switch (sort) {
        'title' => 'a.title_lc ASC',
        'random' => 'RANDOM()',
        _ => 'a.added DESC',
      };
      rows = await _d.rawQuery(
        'SELECT a.* FROM articles a WHERE ${where.sql} ORDER BY $order LIMIT ? OFFSET ?',
        [...where.args, limit, offset],
      );
    }
    final items = rows.map(_row).toList();
    final tags = await tagsForKeys([for (final a in items) a.key]);
    return [for (final a in items) a.withTags(tags[a.key] ?? const [])];
  }

  Future<int> searchCount(
    String query, {
    required Map<String, String> sources,
    List<Tag> excluded = const [],
    bool dedupe = false,
    int? upTo,
  }) async {
    final where = _cut(buildWhere(parseQuery(query), sources: sources, excluded: excluded), upTo);
    final rows = await _d.rawQuery(
        'SELECT COUNT(${dedupe ? 'DISTINCT $_group' : '*'}) AS c FROM articles a WHERE ${where.sql}',
        where.args);
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  /// Tags for autocomplete, most used first. Empty [text] = most popular.
  Future<List<TagCount>> suggest(String text, {String? ns, int limit = 40}) async {
    final t = text.replaceAll('_', ' ').toLowerCase();
    final args = <Object?>[];
    var where = '1';
    if (t.isNotEmpty) {
      where = "name LIKE ? ESCAPE '\\'";
      args.add('%${_esc(t)}%');
    }
    if (ns != null && ns.isNotEmpty) {
      where += ' AND ns = ?';
      args.add(ns);
    }
    final prefixRank = t.isEmpty ? '0' : "CASE WHEN name LIKE ? ESCAPE '\\' THEN 1 ELSE 0 END";
    final rankArgs = t.isEmpty
        ? const <Object?>[]
        : ['${_esc(t)}%'];
    final rows = await _d.rawQuery(
      'SELECT ns, name, COUNT(*) AS c, $prefixRank AS pr FROM tags WHERE $where '
      'GROUP BY ns, name ORDER BY pr DESC, c DESC LIMIT ?',
      [...rankArgs, ...args, limit],
    );
    return [
      for (final r in rows)
        TagCount(Tag(r['ns'] as String, r['name'] as String), (r['c'] as num).toInt()),
    ];
  }

  Future<Map<String, int>> totals() async {
    final a = await _d.rawQuery('SELECT COUNT(*) AS c FROM articles');
    final t = await _d.rawQuery('SELECT COUNT(DISTINCT ns || \':\' || name) AS c FROM tags');
    return {
      'articles': (a.first['c'] as num?)?.toInt() ?? 0,
      'tags': (t.first['c'] as num?)?.toInt() ?? 0,
    };
  }
}

/// Rows with an empty duplicate key are never grouped.
const String _group = "CASE WHEN a.dup = '' THEN a.key ELSE a.dup END";

/// Fills the duplicate key of comics saved by older versions.
Future<void> _fillDupKeys(DatabaseExecutor d) async {
  final rows = await d.rawQuery('SELECT key, title FROM articles');
  final langs = <String, List<Tag>>{};
  for (final r in await d.rawQuery(
      "SELECT article_key, ns, name FROM tags WHERE ns IN ('language', 'artist')")) {
    (langs[r['article_key'] as String] ??= []).add(Tag(r['ns'] as String, r['name'] as String));
  }
  final batch = d.batch();
  for (final r in rows) {
    final key = r['key'] as String;
    batch.rawUpdate('UPDATE articles SET dup = ? WHERE key = ?',
        [dupKey(r['title'] as String, langs[key] ?? const []), key]);
  }
  await batch.commit(noResult: true);
}

/// Comics share this key when they're the same comic in the same language:
/// the title without bracketed extras ("[Artist] Title (Parody) [English]"
/// → "title") plus the language. Empty when the title is too short to tell.
String dupKey(String title, List<Tag> tags) {
  final core = coreTitle(title);
  if (core.replaceAll(' ', '').length < 4) return '';
  var lang = '';
  for (final t in tags) {
    if (t.ns == 'language' && t.name != 'translated' && t.name != 'rewrite') {
      lang = t.name;
      break;
    }
  }
  // The artist, when known, keeps different comics with the same plain
  // title ("Summer Vacation") apart.
  final artists = [for (final t in tags) if (t.ns == 'artist') t.name]..sort();
  return '$core|$lang|${artists.isEmpty ? '' : artists.first}';
}
