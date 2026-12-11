// Builds a ready-made index ("pack") of one site: an SQLite file Spellbook
// downloads and merges into its own database. Comics are stored exactly as
// the app would store them (Violet tags, one reading language, dup key).
import 'dart:convert';
import 'dart:io';

import 'package:folio_reader/db.dart' show dupKey;
import 'package:folio_reader/models.dart';
import 'package:folio_reader/tags.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class PackWriter {
  PackWriter(this.path);
  final String path;
  late Database db;
  int _ord = 0;

  Future<void> open() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(path,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (d, v) async {
            await d.execute('CREATE TABLE articles(url TEXT PRIMARY KEY, title TEXT NOT NULL, '
                'title_lc TEXT NOT NULL, cover TEXT NOT NULL, detail INTEGER NOT NULL, '
                'ord INTEGER NOT NULL, dup TEXT NOT NULL)');
            await d.execute('CREATE TABLE tags(url TEXT NOT NULL, ns TEXT NOT NULL, name TEXT NOT NULL, '
                'PRIMARY KEY(url, ns, name))');
            await d.execute('CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT)');
          },
        ));
    final r = await db.rawQuery('SELECT MAX(ord) AS m FROM articles');
    _ord = ((r.first['m'] as int?) ?? -1) + 1;
  }

  Future<int> count() async =>
      (await db.rawQuery('SELECT COUNT(*) AS c FROM articles')).first['c'] as int;

  /// Adds comics in the site's order; returns how many were new. With
  /// [replaceTags], tags of comics already present are replaced.
  Future<int> add(List<Article> items, {bool detail = true, bool replaceTags = false}) async {
    var added = 0;
    await db.transaction((txn) async {
      for (final a in items) {
        final tags = keepReadingLanguage(violetTags(a.tags), a.title);
        final n = await txn.rawInsert(
          'INSERT OR IGNORE INTO articles(url, title, title_lc, cover, detail, ord, dup) VALUES(?,?,?,?,?,?,?)',
          [a.url, a.title, a.title.toLowerCase(), a.cover, detail ? 1 : 0, _ord, dupKey(a.title, tags)],
        );
        if (n > 0) {
          added++;
          _ord++;
        } else if (replaceTags && tags.isNotEmpty) {
          await txn.rawDelete('DELETE FROM tags WHERE url = ?', [a.url]);
          await txn.rawUpdate('UPDATE articles SET detail = ?, dup = ? WHERE url = ?',
              [detail ? 1 : 0, dupKey(a.title, tags), a.url]);
        }
        for (final t in tags) {
          await txn.rawInsert('INSERT OR IGNORE INTO tags(url, ns, name) VALUES(?,?,?)', [a.url, t.ns, t.name]);
        }
      }
    });
    return added;
  }

  Future<void> setMeta(String k, String v) =>
      db.rawInsert('INSERT OR REPLACE INTO meta(k, v) VALUES(?,?)', [k, v]);

  Future<String?> meta(String k) async =>
      (await db.rawQuery('SELECT v FROM meta WHERE k = ?', [k])).firstOrNull?['v'] as String?;

  Future<void> close() => db.close();
}

/// Lets the Dart HTTP client use the workspace's proxy.
class ProxyOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final c = super.createHttpClient(context);
    c.findProxy = HttpClient.findProxyFromEnvironment;
    return c;
  }
}

void log(String s) {
  final line = '${DateTime.now().toIso8601String().substring(11, 19)} $s';
  stdout.writeln(line);
  File('/home/claude/packs/log.txt').writeAsStringSync('$line\n', mode: FileMode.append);
}

String jsonState(Object o) => jsonEncode(o);
