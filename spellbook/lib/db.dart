import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'models.dart';
import 'query.dart';
import 'tags.dart';

/// The local index of every comic and tag found on the user's sites.
final AppDb db = AppDb();

class SourceCounts {
  const SourceCounts(this.total, this.detailed);
  final int total;
  final int detailed;
}

String _esc(String s) => s.replaceAll(r'\', r'\\').replaceAll('%', r'\%');

/// Searches count at most this many results (an exact count of hundreds of
/// thousands of comics takes longer than the search itself).
const int countCap = 10000;

/// Schema (built for millions of comics):
/// * articles: one row per comic, `id` is its number; `lang` its reading
///   language ('' when the site doesn't say).
/// * tag_names: one row per distinct tag, with how many comics have it.
/// * article_tags: (comic id, tag id) pairs, stored compactly.
class AppDb {
  Database? _db;

  Database get _d {
    final d = _db;
    if (d == null) throw StateError('Database not open');
    return d;
  }

  /// Progress of moving an older library into the new format (null when
  /// there's nothing to move, 0..1 while it runs).
  final ValueNotifier<double?> upgrade = ValueNotifier(null);

  final Map<String, int> _tids = {};
  String? _path;
  Database? _counter;
  Future<int>? _counting;
  Future<int> Function()? _nextCount;

  /// A second, read-only connection used only for exact counts, so a long
  /// count never holds up showing or scrolling results.
  Future<Database> _counterDb() async =>
      _counter ??= await openDatabase(_path!, readOnly: true, singleInstance: false);

  /// The exact number of matches (no 10,000 limit), counted on the second
  /// connection. If several are asked for while one runs, only the latest
  /// is counted next.
  Future<int> exactCount(
    String query, {
    required Map<String, String> sources,
    List<Tag> excluded = const [],
    bool dedupe = false,
    int? upTo,
  }) async {
    if (isLooseQuery(query)) return (await _looseIds(query, sources, dedupe)).length;
    final where = await _where(query, sources, excluded, dedupe, upTo, forCount: true);
    final sql = where.sql.replaceFirst('a.source_id IN', '+a.source_id IN');
    Future<int> run() async {
      final rows = await (await _counterDb()).rawQuery('SELECT COUNT(*) AS c FROM articles a WHERE $sql', where.args);
      return (rows.first['c'] as num?)?.toInt() ?? 0;
    }

    while (_counting != null) {
      final mine = run;
      _nextCount = mine;
      try {
        await _counting;
      } catch (_) {}
      if (_nextCount != mine) throw StateError('superseded');
    }
    final f = run();
    _counting = f;
    try {
      return await f;
    } finally {
      _counting = null;
      _nextCount = null;
    }
  }

  // --- Library file (export / replace) ---------------------------------------

  /// The library file, complete (recent changes written in), for copying.
  Future<String> libraryFileForExport() async {
    await _d.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    return _path!;
  }

  /// Checks that [path] is a Spellbook library. Returns how many comics it
  /// holds, or null if it isn't one.
  static Future<int?> libraryComics(String path) async {
    Database? d;
    try {
      // Opened writable: a library saved in WAL mode can't be opened
      // read-only without its companion files.
      d = await openDatabase(path, singleInstance: false);
      final t = await d.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('articles', 'tag_names', 'article_tags')");
      if (t.length < 3) return null;
      final cols = {for (final c in await d.rawQuery('PRAGMA table_info(articles)')) c['name']};
      if (!cols.containsAll(['key', 'source_id', 'url', 'title', 'added', 'dup'])) return null;
      final n = await d.rawQuery('SELECT MAX(id) AS n FROM articles');
      return (n.first['n'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return null;
    } finally {
      await d?.close();
    }
  }

  /// This install's own library: file size in bytes and number of comics.
  Future<(int, int)> libraryStats() async {
    var bytes = 0;
    for (final ext in ['', '-wal']) {
      final f = File('${_path!}$ext');
      if (f.existsSync()) bytes += f.lengthSync();
    }
    final n = await _d.rawQuery('SELECT COUNT(*) AS n FROM articles');
    return (bytes, (n.first['n'] as num).toInt());
  }

  /// Where picked library files are copied before they're checked (same
  /// volume as the library, so the swap is a quick move).
  Future<String> incomingDir() async => getDatabasesPath();

  /// Swaps the library for the file at [path] (moved, not copied), then
  /// reopens it. The caller has checked it with [libraryComics].
  Future<void> replaceLibrary(String path) async {
    final target = _path!;
    await _counter?.close();
    _counter = null;
    await _db?.close();
    _db = null;
    _tids.clear();
    _tagCounts.clear();
    _even.clear();
    _loose.clear();
    for (final ext in ['', '-wal', '-shm', '-journal']) {
      final f = File('$target$ext');
      if (f.existsSync()) f.deleteSync();
    }
    for (final ext in ['', '-wal']) {
      final from = File('$path$ext');
      if (!from.existsSync()) continue;
      try {
        await from.rename('$target$ext');
      } on FileSystemException {
        await from.copy('$target$ext');
        await from.delete();
      }
    }
    fts = false;
    await open();
  }

  Future<String> get _oldPath async => p.join(await getDatabasesPath(), 'folio_index.db');

  Future<void> open() async {
    final path = p.join(await getDatabasesPath(), 'spellbook_v5.db');
    _path = path;
    _db = await openDatabase(path, onCreate: null);
    try {
      // Write-ahead logging: the counting connection can read while the
      // app writes, without either waiting for the other.
      await _db!.rawQuery('PRAGMA journal_mode=WAL');
    } catch (_) {}
    if ((await _db!.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'articles'")).isEmpty) {
      await createSchema(_db!);
      await _db!.execute('PRAGMA user_version = ${dupVersion + 1}');
    }
    await _db!.execute('CREATE INDEX IF NOT EXISTS idx_articles_added ON articles(added)');
    await _db!.execute('CREATE INDEX IF NOT EXISTS idx_articles_dup ON articles(dup, added)');
    final cols = await _db!.rawQuery('PRAGMA table_info(articles)');
    if (!cols.any((c) => c['name'] == 'rating')) {
      await _db!.execute('ALTER TABLE articles ADD COLUMN rating REAL');
    }
    await _db!.execute('CREATE INDEX IF NOT EXISTS idx_articles_rating ON articles(rating)');
    if (File(await _oldPath).existsSync()) upgrade.value = 0;
  }

  // --- Full-text title index (SQLite FTS5) -----------------------------------

  /// Whether title words are looked up in the full-text index (built once,
  /// then kept up to date by triggers). Until then, titles are scanned.
  bool fts = false;

  static const _ftsTriggers = [
    'CREATE TRIGGER IF NOT EXISTS articles_fts_ai AFTER INSERT ON articles BEGIN '
        'INSERT INTO articles_fts(rowid, title) VALUES (new.id, new.title); END',
    'CREATE TRIGGER IF NOT EXISTS articles_fts_ad AFTER DELETE ON articles BEGIN '
        "INSERT INTO articles_fts(articles_fts, rowid, title) VALUES ('delete', old.id, old.title); END",
    'CREATE TRIGGER IF NOT EXISTS articles_fts_au AFTER UPDATE OF title ON articles BEGIN '
        "INSERT INTO articles_fts(articles_fts, rowid, title) VALUES ('delete', old.id, old.title); "
        'INSERT INTO articles_fts(rowid, title) VALUES (new.id, new.title); END',
  ];

  Future<void> _dropFtsTriggers() async {
    for (final t in ['articles_fts_ai', 'articles_fts_ad', 'articles_fts_au']) {
      await _d.execute('DROP TRIGGER IF EXISTS $t');
    }
  }

  Future<void> _ftsRebuild() async {
    await _d.execute("INSERT INTO articles_fts(articles_fts) VALUES ('rebuild')");
    for (final t in _ftsTriggers) {
      await _d.execute(t);
    }
  }

  /// Builds the title index the first time (a minute or two on a phone with
  /// a big library, with progress shown). [ready] says a build finished
  /// before (it's remembered outside the database, in case the app closed
  /// halfway through one).
  Future<bool> ensureFts({required bool ready}) async {
    try {
      final have = await _d.rawQuery("SELECT 1 FROM sqlite_master WHERE name = 'articles_fts'");
      if (have.isEmpty) {
        await _d.execute("CREATE VIRTUAL TABLE articles_fts USING fts5(title, content='articles', "
            "content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3')");
        ready = false;
      }
      if (ready) {
        // A library copied in from another install may have no index, or a
        // half-built one: the newest comic must be in it.
        final a = await _d.rawQuery('SELECT MAX(id) AS m FROM articles');
        final f = await _d.rawQuery('SELECT MAX(id) AS m FROM articles_fts_docsize');
        if (a.first['m'] != f.first['m']) ready = false;
      }
      if (!ready) {
        upgrade.value = 0.5;
        try {
          await _dropFtsTriggers();
          await _ftsRebuild();
        } finally {
          upgrade.value = null;
        }
      }
      fts = true;
    } catch (e) {
      // This phone's SQLite has no FTS5: titles are scanned as before.
      fts = false;
    }
    return fts;
  }

  /// The plain words of a query that the title index can rank by.
  List<String> _rankWords(String query) => [
        for (final t in parseQuery(query))
          if (t.ns == null && !t.exclude && fts && ftsWord(t.value)) t.value
      ];

  /// The words of a title search, as a full-text query: every word, each
  /// also matching longer words it starts ("drag" finds "dragon").
  static String ftsMatch(List<String> words) =>
      [for (final w in words) ftsTerm(w)].join(' ');

  /// One word for the full-text index: words of three letters or more also
  /// match longer words they start; short ones ("a", "to") only themselves.
  static String ftsTerm(String w) => '"${w.replaceAll('"', '""')}"${w.length >= 3 ? '*' : ''}';

  /// Words the full-text index can handle: Latin letters and digits. Others
  /// (Japanese, Chinese…) are matched inside titles as before.
  static bool ftsWord(String w) => RegExp(r'^[\p{L}\p{N}\-\.]+$', unicode: true).hasMatch(w) &&
      !RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]').hasMatch(w);

  // --- Ratings ---------------------------------------------------------------

  /// Whether the library has comics but none rated yet (e.g. a library
  /// copied in from another install).
  Future<bool> needsRatings() async {
    final any = await _d.rawQuery('SELECT 1 FROM articles LIMIT 1');
    if (any.isEmpty) return false;
    final rated = await _d.rawQuery('SELECT 1 FROM articles WHERE rating IS NOT NULL LIMIT 1');
    return rated.isEmpty;
  }

  /// Copies ratings (by duplicate key, so every site's copy of a gallery
  /// gets it) from a ratings file into the library.
  Future<int> importRatings(String path) async {
    await _d.execute('ATTACH DATABASE ? AS rt', [path]);
    try {
      return await _d.rawUpdate(
          'UPDATE articles SET rating = (SELECT r.rating FROM rt.ratings r WHERE r.dup = articles.dup) '
          // Only comics without one yet (re-checking all takes minutes).
          'WHERE rating IS NULL AND dup IN (SELECT dup FROM rt.ratings)');
    } finally {
      await _d.execute('DETACH DATABASE rt');
    }
  }

  // --- "Did you mean" ----------------------------------------------------------

  /// Close spellings of [word] among title words and tag names, most used
  /// first. Empty if nothing is close.
  Future<List<String>> closeWords(String word) async {
    final w = word.toLowerCase();
    if (w.length < 3) return const [];
    final cands = <String, int>{};
    final pre = w.substring(0, 1);
    final rows = await _d.rawQuery(
        'SELECT name, cnt FROM tag_names WHERE name >= ? AND name < ? AND length(name) BETWEEN ? AND ? '
        'ORDER BY cnt DESC LIMIT 3000',
        [pre, '$pre\uffff', w.length - 2, w.length + 2]);
    for (final r in rows) {
      cands[r['name'] as String] = (r['cnt'] as num).toInt();
    }
    if (fts) {
      try {
        await _d.execute('CREATE VIRTUAL TABLE IF NOT EXISTS temp.fts_vocab USING fts5vocab(main, articles_fts, row)');
        for (final r in await _d.rawQuery(
            'SELECT term, doc FROM temp.fts_vocab WHERE term >= ? AND term < ? AND length(term) BETWEEN ? AND ? '
            'ORDER BY doc DESC LIMIT 3000',
            [pre, '$pre\uffff', w.length - 2, w.length + 2])) {
          final t = r['term'] as String;
          cands[t] = (cands[t] ?? 0) + (r['doc'] as num).toInt();
        }
      } catch (_) {}
    }
    final limit = w.length <= 5 ? 1 : 2;
    final close = [
      for (final e in cands.entries)
        if (e.key != w && _distance(w, e.key, limit) <= limit) e
    ]..sort((a, b) => b.value.compareTo(a.value));
    return [for (final e in close.take(3)) e.key];
  }

  static int _distance(String a, String b, int limit) {
    if ((a.length - b.length).abs() > limit) return limit + 1;
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
      var best = cur[0];
      for (var j = 1; j <= b.length; j++) {
        final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
        cur[j] = math.min(math.min(cur[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost);
        if (cur[j] < best) best = cur[j];
      }
      if (best > limit) return limit + 1;
      prev = cur;
    }
    return prev[b.length];
  }

  static Future<void> createSchema(DatabaseExecutor d) async {
    await d.execute('CREATE TABLE articles('
        'id INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE, source_id TEXT NOT NULL, url TEXT NOT NULL, '
        "title TEXT NOT NULL, title_lc TEXT NOT NULL, cover TEXT NOT NULL DEFAULT '', "
        'detail INTEGER NOT NULL DEFAULT 0, added INTEGER NOT NULL, '
        "dup TEXT NOT NULL DEFAULT '', lang TEXT NOT NULL DEFAULT '')");
    await d.execute('CREATE INDEX idx_articles_added ON articles(added)');
    await d.execute('CREATE INDEX idx_articles_source ON articles(source_id, detail)');
    await d.execute("CREATE INDEX idx_articles_site_added ON articles((source_id || ''), added)");
    await d.execute('CREATE INDEX idx_articles_dup ON articles(dup, added)');
    await d.execute('CREATE INDEX idx_articles_title ON articles(title_lc)');
    await d.execute('CREATE TABLE tag_names('
        'id INTEGER PRIMARY KEY, ns TEXT NOT NULL, name TEXT NOT NULL, cnt INTEGER NOT NULL DEFAULT 0, '
        'UNIQUE(ns, name))');
    await d.execute('CREATE INDEX idx_tag_names_name ON tag_names(name)');
    await d.execute('CREATE TABLE article_tags(aid INTEGER NOT NULL, tid INTEGER NOT NULL, '
        'PRIMARY KEY(aid, tid)) WITHOUT ROWID');
    await d.execute('CREATE INDEX idx_article_tags_tid ON article_tags(tid, aid)');
  }

  /// Moves a library saved by Spellbook 2.11 or older into the new format,
  /// a slice at a time so the app stays usable. Safe to interrupt: it
  /// carries on next time.
  Future<void> upgradeOldLibrary() async {
    final old = await _oldPath;
    if (!File(old).existsSync()) {
      upgrade.value = null;
      return;
    }
    upgrade.value = 0;
    await _d.execute('ATTACH DATABASE ? AS old', [old]);
    try {
      final cols = [for (final r in await _d.rawQuery('PRAGMA old.table_info(articles)')) r['name']];
      final hasDup = cols.contains('dup');
      final total = ((await _d.rawQuery('SELECT MAX(rowid) AS m FROM old.articles')).first['m'] as int?) ?? 0;
      await _d.execute('INSERT OR IGNORE INTO tag_names(ns, name) SELECT DISTINCT ns, name FROM old.tags');
      const step = 5000;
      for (var from = 0; from <= total; from += step) {
        await _d.transaction((txn) async {
          await txn.execute(
            'INSERT OR IGNORE INTO articles(key, source_id, url, title, title_lc, cover, detail, added, dup) '
            'SELECT key, source_id, url, title, title_lc, cover, detail, added, ${hasDup ? 'dup' : "''"} '
            'FROM old.articles WHERE rowid > ? AND rowid <= ?',
            [from, from + step],
          );
          await txn.execute(
            'INSERT OR IGNORE INTO article_tags(aid, tid) '
            'SELECT a.id, tn.id FROM old.articles o '
            'JOIN old.tags t ON t.article_key = o.key '
            'JOIN articles a ON a.key = o.key '
            'JOIN tag_names tn ON tn.ns = t.ns AND tn.name = t.name '
            'WHERE o.rowid > ? AND o.rowid <= ?',
            [from, from + step],
          );
        });
        upgrade.value = total == 0 ? 1 : ((from + step) / total).clamp(0, 1).toDouble();
        await Future<void>.delayed(Duration.zero);
      }
      await _fillLanguages();
      await recountTags();
      await _d.execute('PRAGMA user_version = 0'); // duplicate keys get refreshed next
    } finally {
      await _d.execute('DETACH DATABASE old');
    }
    for (final suffix in ['', '-journal', '-wal', '-shm']) {
      final f = File('$old$suffix');
      if (f.existsSync()) f.deleteSync();
    }
    upgrade.value = null;
  }

  static const int dupVersion = 3;

  /// Re-computes every comic's duplicate key after the rules changed
  /// (stored with PRAGMA user_version). Runs in slices with progress.
  Future<void> refreshDupKeys() async {
    final v = (await _d.rawQuery('PRAGMA user_version')).first.values.first as int;
    if (v >= dupVersion + 1) return;
    final total = ((await _d.rawQuery('SELECT MAX(id) AS m FROM articles')).first['m'] as int?) ?? 0;
    if (total > 0) upgrade.value = 0;
    const step = 4000;
    for (var from = 0; from <= total; from += step) {
      final rows = await _d.rawQuery('SELECT id, title FROM articles WHERE id > ? AND id <= ?', [from, from + step]);
      final tags = await _tagsForIds([for (final r in rows) r['id'] as int]);
      final batch = _d.batch();
      for (final r in rows) {
        final id = r['id'] as int;
        batch.rawUpdate('UPDATE articles SET dup = ? WHERE id = ?', [dupKey(r['title'] as String, tags[id] ?? const []), id]);
      }
      await batch.commit(noResult: true);
      upgrade.value = total == 0 ? 1 : ((from + step) / total).clamp(0, 1).toDouble();
    }
    await _d.execute('PRAGMA user_version = ${dupVersion + 1}');
    upgrade.value = null;
  }

  /// Hitomi's textless editions came without a language, so a search for
  /// English included them. Tags them "textless" (once).
  Future<void> tagTextless() async {
    final rows = await _d.rawQuery(
        "SELECT id, title FROM articles WHERE lang = '' AND url LIKE 'https://hitomi.la/%'");
    if (rows.isEmpty) return;
    await _d.transaction((txn) async {
      final tid = await _tid(txn, const Tag('language', 'textless'));
      for (final r in rows) {
        await txn.rawInsert('INSERT OR IGNORE INTO article_tags(aid, tid) VALUES(?, ?)', [r['id'], tid]);
      }
      await txn.execute(
          "UPDATE articles SET lang = 'textless' WHERE lang = '' AND url LIKE 'https://hitomi.la/%'");
    });
    await recountTouched();
  }

  Future<void> _fillLanguages() => _d.execute(
      "UPDATE articles SET lang = COALESCE((SELECT tn.name FROM article_tags at JOIN tag_names tn ON tn.id = at.tid "
      "WHERE at.aid = articles.id AND tn.ns = 'language' AND tn.name NOT IN ('translated', 'rewrite') LIMIT 1), '')");

  // Tags given to comics since the last recount.
  final Set<int> _touched = {};

  /// Refreshes the counts of tags given out since last time (cheap, after
  /// each indexing run).
  Future<void> recountTouched() async {
    if (_touched.isEmpty) return;
    final ids = _touched.toList();
    _touched.clear();
    for (var i = 0; i < ids.length; i += 500) {
      final chunk = ids.sublist(i, i + 500 > ids.length ? ids.length : i + 500);
      await _d.execute('UPDATE tag_names SET cnt = (SELECT COUNT(*) FROM article_tags WHERE tid = tag_names.id) '
          'WHERE id IN (${chunk.join(',')})');
    }
  }

  /// Refreshes how many comics have each tag (for autocomplete).
  Future<void> recountTags() => _d.execute(
      'UPDATE tag_names SET cnt = (SELECT COUNT(*) FROM article_tags WHERE tid = tag_names.id)');

  Article _row(Map<String, Object?> r) => Article(
        sourceId: r['source_id'] as String,
        url: r['url'] as String,
        title: r['title'] as String,
        cover: (r['cover'] as String?) ?? '',
      );

  Future<int> _tid(DatabaseExecutor txn, Tag t) async {
    final k = '${t.ns}\u0000${t.name}';
    final have = _tids[k];
    if (have != null) {
      _touched.add(have);
      return have;
    }
    await txn.rawInsert('INSERT OR IGNORE INTO tag_names(ns, name) VALUES(?, ?)', [t.ns, t.name]);
    final id = (await txn.rawQuery('SELECT id FROM tag_names WHERE ns = ? AND name = ?', [t.ns, t.name]))
        .first['id'] as int;
    if (_tids.length > 50000) _tids.clear();
    _tids[k] = id;
    _touched.add(id);
    return id;
  }

  static String _langOf(List<Tag> tags) {
    for (final t in tags) {
      if (t.ns == 'language' && t.name != 'translated' && t.name != 'rewrite') return t.name;
    }
    return '';
  }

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
        final tags = violetTags(a.tags);
        final existing = await txn.rawQuery('SELECT id, cover FROM articles WHERE key = ?', [a.key]);
        int id;
        if (existing.isEmpty) {
          id = await txn.rawInsert(
            'INSERT INTO articles(key, source_id, url, title, title_lc, cover, detail, added, dup, lang) '
            'VALUES(?,?,?,?,?,?,?,?,?,?)',
            [
              a.key, a.sourceId, a.url, a.title, a.title.toLowerCase(), a.cover,
              detailDone ? 1 : 0, order(), dupKey(a.title, tags), _langOf(tags),
            ],
          );
          added++;
        } else {
          id = existing.first['id'] as int;
          if (((existing.first['cover'] as String?) ?? '').isEmpty && a.cover.isNotEmpty) {
            await txn.rawUpdate('UPDATE articles SET cover = ? WHERE id = ?', [a.cover, id]);
          }
        }
        for (final t in tags) {
          await txn.rawInsert(
              'INSERT OR IGNORE INTO article_tags(aid, tid) VALUES(?, ?)', [id, await _tid(txn, t)]);
        }
      }
      return added;
    });
  }

  /// Stores the full tag list from a comic's page.
  Future<void> saveDetail(String key, List<Tag> tags) {
    return _d.transaction((txn) async {
      final row = await txn.rawQuery('SELECT id, title FROM articles WHERE key = ?', [key]);
      if (row.isEmpty) return;
      final id = row.first['id'] as int;
      final clean = violetTags(tags);
      if (clean.isNotEmpty) {
        // Character tags may come from a site's character pages rather than
        // the comic's own page (MultPorn): keep them unless replaced.
        await txn.rawDelete(
            clean.any((t) => t.ns == 'character')
                ? 'DELETE FROM article_tags WHERE aid = ?'
                : "DELETE FROM article_tags WHERE aid = ? AND tid NOT IN "
                    "(SELECT id FROM tag_names WHERE ns = 'character')",
            [id]);
        for (final t in clean) {
          await txn.rawInsert(
              'INSERT OR IGNORE INTO article_tags(aid, tid) VALUES(?, ?)', [id, await _tid(txn, t)]);
        }
        await txn.rawUpdate('UPDATE articles SET detail = 1, dup = ?, lang = ? WHERE id = ?',
            [dupKey(row.first['title'] as String, clean), _langOf(clean), id]);
      } else {
        await txn.rawUpdate('UPDATE articles SET detail = 1 WHERE id = ?', [id]);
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
    return SourceCounts((r['total'] as num?)?.toInt() ?? 0, (r['done'] as num?)?.toInt() ?? 0);
  }

  /// The newest row so far: a search limited to rows up to it stays the
  /// same while indexing adds more, so scrolling never jumps.
  Future<int> lastRow() async {
    final r = await _d.rawQuery('SELECT MAX(id) AS m FROM articles');
    return (r.first['m'] as int?) ?? 0;
  }

  Future<int> minOrder() async {
    final rows = await _d.rawQuery('SELECT MIN(added) AS m FROM articles');
    return (rows.first['m'] as num?)?.toInt() ?? 0;
  }

  /// Sort position of the newest comics after [rebalance]; updates add
  /// newer comics above it.
  static const int balancedTop = 1000000000000;

  /// Spreads every site evenly through "Latest": each site keeps its own
  /// order, and a comic's place is how far down its own site it is (the
  /// newest of every site first, then the next, and so on), so one big
  /// site never fills the first pages. Runs in slices with progress.
  Future<void> rebalance() async {
    final sources = [
      for (final r in await _d.rawQuery('SELECT source_id, COUNT(*) AS n FROM articles GROUP BY source_id'))
        (r['source_id'] as String, (r['n'] as num).toInt()),
    ];
    final total = sources.fold<int>(0, (n, x) => n + x.$2);
    if (total == 0) return;
    upgrade.value = 0;
    var done = 0;
    // Rewriting every sort position is much faster without the index on
    // it; it's rebuilt once at the end.
    await _d.execute('DROP INDEX IF EXISTS idx_articles_added');
    await _d.execute('DROP INDEX IF EXISTS idx_articles_dup');
    await _d.execute('DROP INDEX IF EXISTS idx_articles_site_added');
    for (final (id, n) in sources) {
      await _rankSite(id, n);
      done += n;
      upgrade.value = done / total * 0.9;
    }
    await _d.execute('CREATE INDEX IF NOT EXISTS idx_articles_added ON articles(added)');
    await _d.execute('CREATE INDEX IF NOT EXISTS idx_articles_dup ON articles(dup, added)');
    await _d.execute("CREATE INDEX IF NOT EXISTS idx_articles_site_added ON articles((source_id || ''), added)");
    _siteIndex = true;
    upgrade.value = null;
  }

  /// Whether each site's comics can be walked newest first on their own
  /// (needed to mix the sites evenly).
  bool _siteIndex = false;

  /// Builds the per-site order index for libraries from before 2.19.4
  /// (a minute or so on a phone with a big library), with progress shown.
  Future<void> ensureSiteIndex() async {
    final have = await _d.rawQuery(
        "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'idx_articles_site_added'");
    if (have.isEmpty) {
      upgrade.value = 0.5;
      try {
        await _d.execute("CREATE INDEX IF NOT EXISTS idx_articles_site_added ON articles((source_id || ''), added)");
      } finally {
        upgrade.value = null;
      }
    }
    _siteIndex = true;
    _even.clear();
  }

  // Per search: each site's matching comic ids, newest first, as far as
  // they've been read, and whether the site has no more.
  final Map<String, Map<String, (List<int>, bool)>> _even = {};

  /// Every site takes turns: the newest match from each site, then the
  /// next from each, and so on; a site that runs out drops out of the turn.
  Future<List<int>> _evenIds(String key, SqlWhere where, List<String> sites, int need,
      {Future<List<int>> Function(String site, int limit, int offset)? fetch}) async {
    final lists = _even.putIfAbsent(key, () {
      if (_even.length > 6) _even.remove(_even.keys.first);
      return {for (final s in sites) s: (<int>[], false)};
    });
    final siteSql = _siteIndex ? "(a.source_id || '') = ?" : '+a.source_id = ?';
    final read = fetch ??
        (String site, int limit, int offset) async => [
              for (final r in await _d.rawQuery(
                'SELECT a.id FROM articles a WHERE $siteSql AND (${where.sql}) '
                'ORDER BY a.added DESC, a.id DESC LIMIT ? OFFSET ?',
                [site, ...where.args, limit, offset],
              ))
                r['id'] as int
            ];
    // A site with this many fewer matches than the others shows them all at
    // the start; read each site in steps, as far as the page needs.
    Future<void> more(String site, int upTo) async {
      final (ids, done) = lists[site]!;
      if (done || ids.length >= upTo) return;
      final want = math.max(upTo - ids.length, 40);
      final got = await read(site, want, ids.length);
      ids.addAll(got);
      lists[site] = (ids, got.length < want);
    }

    final out = <int>[];
    var round = 0;
    while (out.length < need) {
      var any = false;
      for (final site in sites) {
        await more(site, round + 1 + (need - out.length) ~/ sites.length);
        final (ids, _) = lists[site]!;
        if (round < ids.length) {
          out.add(ids[round]);
          any = true;
          if (out.length >= need) break;
        }
      }
      if (!any) break;
      round++;
    }
    return out;
  }

  Future<void> _rankSite(String id, int n) {
    _even.clear();
    return _d.transaction((txn) async {
        // A numbered list of the site's comics, newest first (rowids are
        // given in insertion order), then one UPDATE from it.
        await txn.execute('DROP TABLE IF EXISTS temp.rank');
        await txn.execute('CREATE TEMP TABLE rank(pos INTEGER PRIMARY KEY, aid INTEGER NOT NULL)');
        await txn.execute(
            'INSERT INTO rank(aid) SELECT id FROM articles WHERE source_id = ? ORDER BY added DESC, id DESC', [id]);
        await txn.execute('CREATE UNIQUE INDEX temp.idx_rank_aid ON rank(aid)');
        await txn.execute(
          'UPDATE articles SET added = ? - ((SELECT pos FROM rank WHERE aid = articles.id) - 1) * 1000000000 / ? '
          'WHERE source_id = ?',
          [balancedTop, n, id],
        );
        await txn.execute('DROP TABLE temp.rank');
      });
  }

  /// Spreads one site's comics through "Latest" the way [rebalance] does,
  /// leaving the other sites alone. Used while a site's first index is
  /// still growing, so its comics show among the others' instead of all
  /// waiting below them.
  Future<void> rebalanceSite(String id) async {
    final rows = await _d.rawQuery('SELECT COUNT(*) AS n FROM articles WHERE source_id = ?', [id]);
    final n = (rows.first['n'] as num).toInt();
    if (n > 0) await _rankSite(id, n);
  }

  /// Per site: how many comics it has and how many sit below the evenly
  /// spread range (a first index that hasn't been spread in yet).
  Future<Map<String, (int total, int below)>> balanceReport() async {
    final out = <String, (int, int)>{};
    for (final r in await _d.rawQuery('SELECT source_id, COUNT(*) AS n FROM articles GROUP BY source_id')) {
      out[r['source_id'] as String] = ((r['n'] as num).toInt(), 0);
    }
    for (final r in await _d.rawQuery(
        'SELECT source_id, COUNT(*) AS n FROM articles WHERE added < ? GROUP BY source_id',
        [balancedTop - 1000000000])) {
      final id = r['source_id'] as String;
      out[id] = ((out[id]?.$1 ?? 0), (r['n'] as num).toInt());
    }
    return out;
  }

  /// Where a site's first index starts: below every comic, and below the
  /// evenly spread range, so [balanceReport] can tell it's waiting.
  Future<int> belowAll() async {
    final m = await minOrder();
    return math.min(m, balancedTop - 1000000000) - 1000;
  }

  Future<int> maxOrder() async {
    final rows = await _d.rawQuery('SELECT MAX(added) AS m FROM articles');
    return (rows.first['m'] as num?)?.toInt() ?? 0;
  }

  /// Merges a pack (see packs.dart) into the index of [sourceId]. Its comics
  /// go above everything already indexed, in the site's order; its tags
  /// replace what an earlier on-phone index saved. Returns how many were new.
  Future<int> importPack(String sourceId, String path) async {
    final maxBefore = ((await _d.rawQuery('SELECT MAX(id) AS m FROM articles')).first['m'] as num?)?.toInt() ?? 0;
    if (fts) await _dropFtsTriggers();
    try {
      return await _importPack(sourceId, path);
    } finally {
      if (fts) {
        // Only the new comics go into the title index (a full rebuild of a
        // big library takes minutes on a phone).
        await _d.execute('INSERT INTO articles_fts(rowid, title) SELECT id, title FROM articles WHERE id > ?', [maxBefore]);
        for (final t in _ftsTriggers) {
          await _d.execute(t);
        }
      }
    }
  }

  Future<int> _importPack(String sourceId, String path) async {
    // A big page cache while merging: the indexes being added to are large.
    await _d.rawQuery('PRAGMA cache_size = -131072');
    await _d.rawQuery('PRAGMA temp_store = MEMORY');
    try {
      return await _importPackInner(sourceId, path);
    } finally {
      await _d.rawQuery('PRAGMA cache_size = -8192');
    }
  }

  Future<int> _importPackInner(String sourceId, String path) async {
    final before = (await counts(sourceId)).total;
    // Below everything for now; [rebalance] (run after) spreads it in.
    final bottom = await minOrder();
    await _d.execute('ATTACH DATABASE ? AS pack', [path]);
    try {
      final base = bottom - 1000;
      await _d.transaction((txn) async {
        await txn.execute('INSERT OR IGNORE INTO tag_names(ns, name) SELECT DISTINCT ns, name FROM pack.tags');
        await txn.execute(
          "DELETE FROM article_tags WHERE aid IN (SELECT id FROM articles WHERE key IN "
          "(SELECT ? || '::' || url FROM pack.articles))",
          [sourceId],
        );
        await txn.execute(
          'INSERT OR REPLACE INTO articles(key, source_id, url, title, title_lc, cover, detail, added, dup) '
          "SELECT ? || '::' || url, ?, url, title, title_lc, cover, detail, ? - ord, dup FROM pack.articles",
          [sourceId, sourceId, base],
        );
        await txn.execute('DROP TABLE IF EXISTS temp.pack_ids');
        await txn.execute(
          "CREATE TEMP TABLE pack_ids AS SELECT p.url AS url, a.id AS id FROM pack.articles p "
          "JOIN articles a ON a.key = ? || '::' || p.url",
          [sourceId],
        );
        await txn.execute('CREATE INDEX temp.idx_pack_ids ON pack_ids(url)');
        // The pack's tags' ids, looked up once (in memory), not per row.
        await txn.execute('DROP TABLE IF EXISTS temp.pack_tids');
        await txn.execute('CREATE TEMP TABLE pack_tids(ns TEXT, name TEXT, id INTEGER, PRIMARY KEY(ns, name)) WITHOUT ROWID');
        await txn.execute('INSERT INTO temp.pack_tids SELECT t.ns, t.name, tn.id FROM '
            '(SELECT DISTINCT ns, name FROM pack.tags) t JOIN tag_names tn ON tn.ns = t.ns AND tn.name = t.name');
        await txn.execute(
          'INSERT OR IGNORE INTO article_tags(aid, tid) '
          // Comic by comic, reading each one's tags straight off the pack's
          // (url, …) key, so nothing is looked up row by row.
          'SELECT m.id, p.id FROM pack_ids m CROSS JOIN pack.tags t ON t.url = m.url '
          'CROSS JOIN temp.pack_tids p ON p.ns = t.ns AND p.name = t.name',
        );
        await txn.execute(
          "UPDATE articles SET lang = COALESCE((SELECT t.name FROM pack.tags t WHERE t.url = articles.url "
          "AND t.ns = 'language' AND t.name NOT IN ('translated', 'rewrite') LIMIT 1), '') "
          'WHERE id IN (SELECT id FROM pack_ids)',
        );
        await txn.execute('DROP TABLE temp.pack_ids');
      });
    } finally {
      await _d.execute('DETACH DATABASE pack');
    }
    _tids.clear();
    await _d.execute('UPDATE tag_names SET cnt = (SELECT COUNT(*) FROM article_tags WHERE tid = tag_names.id) '
        'WHERE id IN (SELECT id FROM temp.pack_tids)');
    await _d.execute('DROP TABLE IF EXISTS temp.pack_tids');
    return (await counts(sourceId)).total - before;
  }

  Future<void> deleteSource(String sourceId) => _d.transaction((txn) async {
        await txn.rawDelete(
            'DELETE FROM article_tags WHERE aid IN (SELECT id FROM articles WHERE source_id = ?)', [sourceId]);
        await txn.rawDelete('DELETE FROM articles WHERE source_id = ?', [sourceId]);
      });

  Future<void> clearAll() {
    _even.clear();
    return _d.transaction((txn) async {
        await txn.rawDelete('DELETE FROM article_tags');
        await txn.rawDelete('DELETE FROM articles');
        await txn.rawDelete('DELETE FROM tag_names');
        _tids.clear();
      });
  }

  Future<List<Tag>> tagsFor(String key) async {
    final rows = await _d.rawQuery(
        'SELECT tn.ns, tn.name FROM articles a JOIN article_tags at ON at.aid = a.id '
        'JOIN tag_names tn ON tn.id = at.tid WHERE a.key = ? ORDER BY tn.ns, tn.name',
        [key]);
    return [for (final r in rows) Tag(r['ns'] as String, r['name'] as String)];
  }

  Future<Map<int, List<Tag>>> _tagsForIds(List<int> ids) async {
    final out = <int, List<Tag>>{};
    for (var i = 0; i < ids.length; i += 400) {
      final chunk = ids.sublist(i, i + 400 > ids.length ? ids.length : i + 400);
      final rows = await _d.rawQuery(
          'SELECT at.aid, tn.ns, tn.name FROM article_tags at JOIN tag_names tn ON tn.id = at.tid '
          'WHERE at.aid IN (${chunk.join(',')})');
      for (final r in rows) {
        (out[r['aid'] as int] ??= <Tag>[]).add(Tag(r['ns'] as String, r['name'] as String));
      }
    }
    return out;
  }

  /// The search's WHERE clause plus the duplicate filter and the cutoff.
  final Map<String, int> _tagCounts = {};
  DateTime _tagCountsAt = DateTime(2000);

  /// How many comics have each tag the search uses (to pick the faster
  /// way to look it up).
  Future<void> _countTags(List<QueryTerm> terms, List<Tag> excluded) async {
    if (DateTime.now().difference(_tagCountsAt).inMinutes > 5) {
      _tagCounts.clear();
      _tagCountsAt = DateTime.now();
    }
    final wanted = <(String, String)>[
      for (final t in terms)
        if (t.ns != null && t.ns != 'source' && t.ns != 'language') (t.ns!, t.value),
      for (final t in excluded) (t.ns, t.name),
    ];
    for (final (ns, name) in wanted) {
      final k = '$ns:$name';
      if (_tagCounts.containsKey(k)) continue;
      final nss = tagNamespacesFor(ns);
      final r = await _d.rawQuery(
          'SELECT COALESCE(SUM(cnt), 0) AS c FROM tag_names WHERE ns IN (${List.filled(nss.length, '?').join(',')}) '
          'AND name = ?',
          [...nss, name]);
      _tagCounts[k] = (r.first['c'] as num).toInt();
    }
  }

  /// [forCount]: counting has to visit every match, so it starts from the
  /// comics that have the wanted tags; showing a page walks comics newest
  /// first and stops early, so common tags are checked comic by comic.
  Future<SqlWhere> _where(String query, Map<String, String> sources, List<Tag> excluded, bool dedupe,
      int? upTo, {bool forCount = false, int? after}) async {
    final terms = parseQuery(query);
    await _countTags(terms, excluded);
    final w = buildWhere(terms,
        sources: sources,
        excluded: excluded,
        perRow: (ns, name, exclude) =>
            forCount ? exclude : (_tagCounts['$ns:$name'] ?? 0) > 5000,
        ftsWord: fts ? ftsWord : null);
    var sql = w.sql;
    final args = [...w.args];
    if (upTo != null) {
      sql = '($sql) AND a.id <= ?';
      args.add(upTo);
    }
    if (after != null) {
      sql = '($sql) AND a.id > ?';
      args.add(after);
    }
    if (dedupe && sources.isNotEmpty) {
      // Hide a comic when a newer copy of it (same duplicate key) is on one
      // of the sites being searched.
      sql = "($sql) AND NOT (a.dup <> '' AND EXISTS (SELECT 1 FROM articles b WHERE b.dup = a.dup "
          'AND (b.added > a.added OR (b.added = a.added AND b.id > a.id)) '
          'AND b.source_id IN (${List.filled(sources.length, '?').join(',')})'
          '${upTo != null ? ' AND b.id <= ?' : ''}))';
      args.addAll(sources.keys);
      if (upTo != null) args.add(upTo);
    }
    return SqlWhere(sql, args);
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
    if (isLooseQuery(query)) {
      final ids = (await _looseIds(query, sources, dedupe)).skip(offset).take(limit).toList();
      return _articlesByIds(ids);
    }
    final where = await _where(query, sources, excluded, dedupe, upTo);
    final List<Map<String, Object?>> rows;
    if (sort == 'random') {
      // Random picks without sorting the whole table: start at a random id.
      final max = await lastRow();
      final start = max == 0 ? 0 : (DateTime.now().microsecondsSinceEpoch % max);
      rows = [
        ...await _d.rawQuery(
            'SELECT a.* FROM articles a WHERE (${where.sql}) AND a.id >= ? LIMIT ?', [...where.args, start, limit]),
      ];
      if (rows.length < limit) {
        rows.addAll(await _d.rawQuery('SELECT a.* FROM articles a WHERE (${where.sql}) AND a.id < ? LIMIT ?',
            [...where.args, start, limit - rows.length]));
      }
      rows.shuffle();
    } else if ((sort == 'latest' || sort == 'best') && sources.length > 1) {
      // Every site takes turns. Best match: within each site, titles that
      // match the words best come first (BM25), then its other matches,
      // newest first; with no words to rank by, newest first.
      final sites = sources.keys.toList()..sort();
      final words = sort == 'best' ? _rankWords(query) : const <String>[];
      final key = [sort, query, sites.join(','), excluded.map((t) => '${t.ns}:${t.name}').join(','), dedupe, upTo]
          .join('|');
      Future<List<int>> Function(String, int, int)? fetch;
      if (words.isNotEmpty) {
        final match = ftsMatch(words);
        final siteSql = _siteIndex ? "(a.source_id || '') = ?" : '+a.source_id = ?';
        final titledCount = <String, int>{};
        fetch = (site, lim, off) async {
          final out = <int>[];
          final titled = titledCount[site];
          if (titled == null || off < titled) {
            final rows = await _d.rawQuery(
              'SELECT a.id FROM (SELECT rowid AS rid, bm25(articles_fts) AS r FROM articles_fts WHERE articles_fts MATCH ?) f '
              'JOIN articles a ON a.id = f.rid WHERE $siteSql AND (${where.sql}) '
              'ORDER BY f.r, a.rating DESC, a.added DESC, a.id DESC LIMIT ? OFFSET ?',
              [match, site, ...where.args, lim, off],
            );
            out.addAll(rows.map((r) => r['id'] as int));
            if (out.length < lim) titledCount[site] = off + out.length;
          }
          if (out.length < lim) {
            final t = titledCount[site]!;
            final rows = await _d.rawQuery(
              'SELECT a.id FROM articles a WHERE $siteSql AND (${where.sql}) '
              'AND a.id NOT IN (SELECT rowid FROM articles_fts WHERE articles_fts MATCH ?) '
              'ORDER BY a.added DESC, a.id DESC LIMIT ? OFFSET ?',
              [site, ...where.args, match, lim - out.length, math.max(0, off + out.length - t)],
            );
            out.addAll(rows.map((r) => r['id'] as int));
          }
          return out;
        };
      }
      final ids = (await _evenIds(key, where, sites, offset + limit, fetch: fetch)).skip(offset).toList();
      final byId = <int, Map<String, Object?>>{};
      for (var i = 0; i < ids.length; i += 500) {
        final chunk = ids.sublist(i, math.min(i + 500, ids.length));
        for (final r in await _d.rawQuery(
            'SELECT a.* FROM articles a WHERE a.id IN (${List.filled(chunk.length, '?').join(',')})', chunk)) {
          byId[r['id'] as int] = r;
        }
      }
      rows = [for (final id in ids) if (byId[id] case final r?) r];
    } else if (sort == 'best' || sort == 'rated') {
      // Best match: titles that match the words best (BM25 from the
      // full-text index), then rating; tag-only matches after those.
      final words = [
        for (final t in parseQuery(query))
          if (t.ns == null && !t.exclude && fts && ftsWord(t.value)) t.value
      ];
      if (sort == 'best' && words.isNotEmpty) {
        // Title matches first, best first (driven from the full-text index),
        // then comics that only have the words as tags, best rated first.
        final match = ftsMatch(words);
        final titled = await _d.rawQuery(
          'SELECT a.* FROM (SELECT rowid AS rid, bm25(articles_fts) AS r FROM articles_fts WHERE articles_fts MATCH ?) f '
          'JOIN articles a ON a.id = f.rid WHERE (${where.sql}) '
          'ORDER BY f.r, a.rating DESC, a.added DESC, a.id DESC LIMIT ? OFFSET ?',
          [match, ...where.args, limit, offset],
        );
        if (titled.length == limit) {
          rows = titled;
        } else {
          var skip = 0;
          if (titled.isEmpty && offset > 0) {
            final n = await _d.rawQuery(
              'SELECT COUNT(*) AS n FROM (SELECT rowid AS rid FROM articles_fts WHERE articles_fts MATCH ?) f '
              'JOIN articles a ON a.id = f.rid WHERE (${where.sql})',
              [match, ...where.args],
            );
            skip = offset - (n.first['n'] as num).toInt();
          }
          final rest = await _d.rawQuery(
            'SELECT a.* FROM articles a WHERE (${where.sql}) '
            'AND a.id NOT IN (SELECT rowid FROM articles_fts WHERE articles_fts MATCH ?) '
            'ORDER BY a.rating DESC, a.added DESC, a.id DESC LIMIT ? OFFSET ?',
            [...where.args, match, limit - titled.length, math.max(0, skip)],
          );
          rows = [...titled, ...rest];
        }
      } else {
        rows = await _d.rawQuery(
          'SELECT a.* FROM articles a WHERE (${where.sql}) '
          'ORDER BY a.rating DESC, a.added DESC, a.id DESC LIMIT ? OFFSET ?',
          [...where.args, limit, offset],
        );
      }
    } else {
      // The id breaks ties, so paging never shows a comic twice or skips one.
      final order = sort == 'title' ? 'a.title_lc ASC, a.id ASC' : 'a.added DESC, a.id DESC';
      // "+" stops SQLite from picking the site index here: walking the
      // sort-order index and stopping after one page is far faster than
      // sorting every comic of the site.
      final sql = where.sql.replaceFirst('a.source_id IN', '+a.source_id IN');
      rows = await _d.rawQuery(
        'SELECT a.* FROM articles a WHERE $sql ORDER BY $order LIMIT ? OFFSET ?',
        [...where.args, limit, offset],
      );
    }
    final ids = [for (final r in rows) r['id'] as int];
    final tags = await _tagsForIds(ids);
    return [for (final r in rows) _row(r).withTags(tags[r['id'] as int] ?? const [])];
  }

  static String coreTitleKey(String t) => t.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u3040-\u30ff\u4e00-\u9fff]+'), '');

  /// Comics whose title (as in [dupTitle]) is [title], in any language,
  /// by any artist: through the duplicate-key index.
  Future<List<Article>> sameTitle(String title, {required Map<String, String> sources, int limit = 200}) async {
    if (sources.isEmpty) return const [];
    final rows = await _d.rawQuery(
      'SELECT a.* FROM articles a WHERE a.dup >= ? AND a.dup < ? '
      'AND +a.source_id IN (${List.filled(sources.length, '?').join(',')}) LIMIT ?',
      ['$title|', '$title}', ...sources.keys, limit],
    );
    final tags = await _tagsForIds([for (final r in rows) r['id'] as int]);
    return [for (final r in rows) _row(r).withTags(tags[r['id'] as int] ?? const [])];
  }

  /// The newest comics carrying any of [tags] (follows), newest first.
  Future<List<Article>> withAnyTag(List<Tag> tags, {required Map<String, String> sources, int limit = 30}) async {
    if (tags.isEmpty || sources.isEmpty) return const [];
    final cond = List.filled(tags.length, '(ns = ? AND name = ?)').join(' OR ');
    final tids = [
      for (final r in await _d.rawQuery('SELECT id FROM tag_names WHERE $cond', [for (final t in tags) ...[t.ns, t.name]]))
        r['id'] as int
    ];
    if (tids.isEmpty) return const [];
    final rows = await _d.rawQuery(
      'SELECT a.* FROM articles a WHERE a.id IN (SELECT aid FROM article_tags WHERE tid IN (${tids.join(',')})) '
      'AND +a.source_id IN (${List.filled(sources.length, '?').join(',')}) '
      'ORDER BY a.added DESC, a.id DESC LIMIT ?',
      [...sources.keys, limit * 3],
    );
    final seen = <String>{};
    final keep = [for (final r in rows) if (seen.add(r['dup'] as String? ?? '${r['id']}')) r].take(limit).toList();
    final t = await _tagsForIds([for (final r in keep) r['id'] as int]);
    return [for (final r in keep) _row(r).withTags(t[r['id'] as int] ?? const [])];
  }

  /// Comics most like [a]: same artist or group weigh most, then series and
  /// characters, then shared tags that aren't too common.
  Future<List<Article>> similar(Article a, List<Tag> tags, {required Map<String, String> sources, int limit = 24}) async {
    if (tags.isEmpty || sources.isEmpty) return const [];
    const weights = {'artist': 6, 'group': 5, 'series': 3, 'character': 3, 'female': 1, 'male': 1, 'mixed': 1, 'tag': 1, 'other': 1};
    final use = [for (final t in tags) if (weights.containsKey(t.ns)) t];
    if (use.isEmpty) return const [];
    final cond = List.filled(use.length, '(ns = ? AND name = ?)').join(' OR ');
    final cases = <String>[];
    for (final r in await _d.rawQuery('SELECT id, ns, cnt FROM tag_names WHERE $cond', [for (final t in use) ...[t.ns, t.name]])) {
      final ns = r['ns'] as String;
      final cnt = (r['cnt'] as num?)?.toInt() ?? 0;
      final w = weights[ns]!;
      // Very common tags say little and would make this slow.
      if (w == 1 && cnt > 40000) continue;
      if (cnt > 200000) continue;
      cases.add('WHEN ${r['id']} THEN $w');
    }
    if (cases.isEmpty) return const [];
    final tids = [for (final c in cases) c.split(' ')[1]];
    final self = await _d.rawQuery('SELECT id, dup FROM articles WHERE key = ?', [a.key]);
    final selfId = self.isEmpty ? -1 : self.first['id'] as int;
    final selfDup = self.isEmpty ? '' : self.first['dup'] as String? ?? '';
    final rows = await _d.rawQuery(
      'SELECT a.*, s.score FROM (SELECT aid, SUM(CASE tid ${cases.join(' ')} END) AS score FROM article_tags '
      'WHERE tid IN (${tids.join(',')}) GROUP BY aid ORDER BY score DESC LIMIT 400) s '
      'JOIN articles a ON a.id = s.aid '
      'WHERE a.id != ? AND +a.source_id IN (${List.filled(sources.length, '?').join(',')}) '
      'ORDER BY s.score DESC, a.added DESC',
      [selfId, ...sources.keys],
    );
    final seen = <String>{selfDup, coreTitleKey(a.title)};
    final keep = <Map<String, Object?>>[];
    for (final r in rows) {
      final dup = r['dup'] as String? ?? '';
      if (dup.isNotEmpty && !seen.add(dup)) continue;
      if (!seen.add(coreTitleKey(r['title'] as String? ?? ''))) continue;
      keep.add(r);
      if (keep.length >= limit) break;
    }
    final t = await _tagsForIds([for (final r in keep) r['id'] as int]);
    return [for (final r in keep) _row(r).withTags(t[r['id'] as int] ?? const [])];
  }

  /// The most used tags whose name has [word] as one of its words
  /// ("slime" → "slime girl").
  Future<List<TagCount>> tagsContaining(String word, {int limit = 2}) async {
    final rows = await _d.rawQuery(
        "SELECT ns, name, cnt FROM tag_names WHERE (name LIKE ? OR name IN (?, ?)) "
        "AND ns IN ('female','male','tag','mixed','other') AND cnt >= 20 ORDER BY cnt DESC LIMIT ?",
        ['% $word', '$word girl', '$word boy', limit]);
    return [for (final r in rows) TagCount(Tag(r['ns'] as String, r['name'] as String), (r['cnt'] as num).toInt())];
  }

  /// Tags whose names appear in [phrase] (any namespace), with their counts:
  /// for turning a description into a search.
  Future<List<TagCount>> tagsNamed(List<String> names) async {
    if (names.isEmpty) return const [];
    final out = <TagCount>[];
    for (var i = 0; i < names.length; i += 300) {
      final chunk = names.sublist(i, math.min(i + 300, names.length));
      for (final r in await _d.rawQuery(
          'SELECT ns, name, cnt FROM tag_names WHERE cnt > 0 AND name IN (${List.filled(chunk.length, '?').join(',')})',
          chunk)) {
        out.add(TagCount(Tag(r['ns'] as String, r['name'] as String), (r['cnt'] as num).toInt()));
      }
    }
    return out;
  }

  /// A query of only "~tag" terms: comics matching any of them, best
  /// matches (most terms) first. Made by Describe search.
  static bool isLooseQuery(String q) {
    final terms = q.trim().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    return terms.isNotEmpty && terms.every((t) => t.startsWith('~') && t.length > 1);
  }

  final Map<String, List<int>> _loose = {};

  Future<List<int>> _looseIds(String query, Map<String, String> sources, bool dedupe) async {
    final key = '$query|${sources.keys.join(',')}|$dedupe';
    final have = _loose[key];
    if (have != null) return have;
    final terms = query.trim().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final cases = <String>[];
    final tids = <int>[];
    final titleParts = <String>[];
    final titleArgs = <Object?>[];
    for (var g = 0; g < terms.length; g++) {
      final t = terms[g].substring(1);
      final colon = t.indexOf(':');
      if (colon < 0) {
        // A plain word: comics with it in the title count too.
        if (fts && ftsWord(t)) {
          titleParts.add('SELECT rowid AS aid, $g AS g FROM articles_fts WHERE articles_fts MATCH ?');
          titleArgs.add(ftsMatch([t]));
        }
        continue;
      }
      final ns = t.substring(0, colon);
      final name = t.substring(colon + 1).replaceAll('_', ' ');
      final nss = tagNamespacesFor(ns);
      for (final r in await _d.rawQuery(
          'SELECT id FROM tag_names WHERE name = ? AND ns IN (${List.filled(nss.length, '?').join(',')})', [name, ...nss])) {
        tids.add(r['id'] as int);
        cases.add('WHEN ${r['id']} THEN $g');
      }
    }
    if ((tids.isEmpty && titleParts.isEmpty) || sources.isEmpty) return _loose[key] = const [];
    final hits = [
      if (tids.isNotEmpty)
        'SELECT aid, CASE tid ${cases.join(' ')} END AS g FROM article_tags WHERE tid IN (${tids.join(',')})',
      ...titleParts,
    ].join(' UNION ALL ');
    final rows = await _d.rawQuery(
      'SELECT a.id, a.dup FROM (SELECT aid, COUNT(DISTINCT g) AS score FROM ($hits) '
      'GROUP BY aid ORDER BY score DESC LIMIT 3000) s '
      'JOIN articles a ON a.id = s.aid WHERE +a.source_id IN (${List.filled(sources.length, '?').join(',')}) '
      // Huge galleries carry every tag; matching many of them means less there.
      'ORDER BY s.score - MIN(3.0, (SELECT COUNT(*) FROM article_tags x WHERE x.aid = a.id) / 40.0) DESC, '
      'a.rating DESC, a.added DESC',
      [...titleArgs, ...sources.keys],
    );
    final seen = <String>{};
    final ids = [
      for (final r in rows)
        if (!dedupe || (r['dup'] as String? ?? '').isEmpty || seen.add(r['dup'] as String)) r['id'] as int
    ];
    if (_loose.length > 4) _loose.remove(_loose.keys.first);
    return _loose[key] = ids;
  }

  Future<List<Article>> _articlesByIds(List<int> ids) async {
    if (ids.isEmpty) return const [];
    final byId = <int, Map<String, Object?>>{};
    for (final r in await _d.rawQuery('SELECT * FROM articles WHERE id IN (${ids.join(',')})')) {
      byId[r['id'] as int] = r;
    }
    final t = await _tagsForIds(ids);
    return [for (final id in ids) if (byId[id] case final r?) _row(r).withTags(t[id] ?? const [])];
  }

  /// How many comics match, up to [countCap] (then countCap + 1).
  Future<int> searchCount(
    String query, {
    required Map<String, String> sources,
    List<Tag> excluded = const [],
    bool dedupe = false,
    int? upTo,
    int? after,
    bool exact = false,
  }) async {
    if (isLooseQuery(query)) {
      if (after != null) return 0;
      return (await _looseIds(query, sources, dedupe)).length;
    }
    final where = await _where(query, sources, excluded, dedupe, upTo, forCount: true, after: after);
    final sql = where.sql.replaceFirst('a.source_id IN', '+a.source_id IN');
    final rows = await _d.rawQuery(
        exact
            ? 'SELECT COUNT(*) AS c FROM articles a WHERE $sql'
            : 'SELECT COUNT(*) AS c FROM (SELECT 1 FROM articles a WHERE $sql LIMIT ${countCap + 1})',
        where.args);
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  /// Tags for autocomplete, most used first. Empty [text] = most popular.
  Future<List<TagCount>> suggest(String text, {String? ns, int limit = 40}) async {
    final t = text.replaceAll('_', ' ').toLowerCase();
    final args = <Object?>[];
    var where = 'cnt > 0';
    if (t.isNotEmpty) {
      where += " AND name LIKE ? ESCAPE '\\'";
      args.add('%${_esc(t)}%');
    }
    if (ns != null && ns.isNotEmpty) {
      where += ' AND ns = ?';
      args.add(ns);
    }
    final prefixRank = t.isEmpty ? '0' : "CASE WHEN name LIKE ? ESCAPE '\\' THEN 1 ELSE 0 END";
    final rankArgs = t.isEmpty ? const <Object?>[] : ['${_esc(t)}%'];
    final rows = await _d.rawQuery(
      'SELECT ns, name, cnt, $prefixRank AS pr FROM tag_names WHERE $where '
      'ORDER BY pr DESC, cnt DESC LIMIT ?',
      [...rankArgs, ...args, limit],
    );
    return [
      for (final r in rows)
        TagCount(Tag(r['ns'] as String, r['name'] as String), (r['cnt'] as num).toInt()),
    ];
  }

  Future<Map<String, int>> totals() async {
    final a = await _d.rawQuery('SELECT COUNT(*) AS c FROM articles');
    final t = await _d.rawQuery('SELECT COUNT(*) AS c FROM tag_names WHERE cnt > 0');
    return {
      'articles': (a.first['c'] as num?)?.toInt() ?? 0,
      'tags': (t.first['c'] as num?)?.toInt() ?? 0,
    };
  }
}

/// Comics share this key when they're the same comic in the same language:
/// the title without bracketed extras ("[Artist] Title (Parody) [English]"
/// → "title") plus the language. Empty when the title is too short to tell.
String dupKey(String title, List<Tag> tags) {
  final core = dupTitle(title);
  if (core.replaceAll(' ', '').length < 4) return '';
  var lang = '';
  for (final t in tags) {
    if (t.ns == 'language' && t.name != 'translated' && t.name != 'rewrite') {
      lang = t.name;
      break;
    }
  }
  // The artist and the parody, when known, keep different comics with the
  // same plain title apart ("Request Itadaita Mono desu (X-Men)" and
  // "(Dragon Quest XI)" are different comics by the same artist).
  final artists = [for (final t in tags) if (t.ns == 'artist') t.name]..sort();
  final series = [for (final t in tags) if (t.ns == 'series' && t.name != 'original') t.name]..sort();
  return '$core|$lang|${artists.isEmpty ? '' : artists.first}|${series.isEmpty ? '' : series.first}';
}

/// The part of a title that names the comic, for spotting duplicates:
/// without [artist], [language], [translator], (event), (parody) or
/// (Ongoing) notes, but keeping everything else, including the part after
/// a " | " ("Per Request - Nami" and "- Nico Robin" stay different).
String dupTitle(String title) {
  var t = title;
  for (final re in [
    RegExp(r'\[[^\]]*\]'),
    RegExp(r'\{[^}]*\}'),
    RegExp(r'【[^】]*】'),
    RegExp(r'\([^)]*\)'),
    RegExp(r'（[^）]*）'),
  ]) {
    t = t.replaceAll(re, ' ');
  }
  return t
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
