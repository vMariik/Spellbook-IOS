// Turns the E-Hentai metadata dump (staged by tools/eh_extract.py into
// /home/claude/eh/eh_stage.db) into /home/claude/packs/ehentai.db.
// Western, Artist CG and Game CG galleries are all kept; doujinshi and manga
// only when the catalog (Hitomi, nhentai, MultPorn, 8muses packs) doesn't
// already have them, by the app's own duplicate key.
// Run: flutter test packtool/convert_ehentai_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/db.dart' show dupKey;
import 'package:folio_reader/engine/ehentai.dart' show ehTag;
import 'package:folio_reader/models.dart';
import 'package:folio_reader/tags.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';


String _unescape(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#039;', "'")
    .replaceAll('&#39;', "'");

void main() {
  test('convert ehentai', () async {
    sqfliteFfiInit();
    final have = <String>{};
    for (final p in ['hitomi', 'nhentai', 'multporn', '8muses']) {
      final d = await databaseFactoryFfi.openDatabase('/home/claude/packs/$p.db',
          options: OpenDatabaseOptions(readOnly: true));
      for (final r in await d.rawQuery('SELECT dup FROM articles')) {
        have.add(r['dup'] as String);
      }
      await d.close();
    }
    print('catalog keys: ${have.length}');
    // Written as JSON lines (fast); tools/jsonl_to_pack.py makes the pack.
    final sink = File('/home/claude/eh/ehentai.jsonl').openWrite();
    // Every gallery's rating by duplicate key, for all sites' copies.
    final ratings = File('/home/claude/eh/ratings.tsv').openWrite();
    var ord = 0;
    final src = await databaseFactoryFfi.openDatabase('/home/claude/eh/eh_stage.db',
        options: OpenDatabaseOptions(readOnly: true));
    var last = 1 << 40;
    var kept = 0, skipped = 0;
    while (true) {
      final rows = await src.rawQuery('SELECT * FROM g WHERE gid < ? ORDER BY gid DESC LIMIT 5000', [last]);
      if (rows.isEmpty) break;
      final items = <Article>[];
      for (final r in rows) {
        final gid = r['gid'] as int;
        last = gid;
        final cat = (r['category'] as String).toLowerCase();
        final tags = <Tag>[Tag('type', cat)];
        for (final t in (jsonDecode(r['tags'] as String? ?? '[]') as List)) {
          final s = t.toString();
          if (!s.contains(':')) continue; // "already uploaded" and the like
          final tag = ehTag(s);
          if (tag != null) tags.add(tag);
        }
        final title = _unescape(r['title'] as String? ?? '#$gid');
        final key = dupKey(title, keepReadingLanguage(violetTags(tags), title));
        final rating = (r['rating'] as num?)?.toDouble() ?? 0;
        if (rating > 0) ratings.writeln('$key\t$rating');
        if (cat == 'doujinshi' || cat == 'manga') {
          if (have.contains(key)) {
            skipped++;
            continue;
          }
        }
        items.add(Article(
          sourceId: 'eh',
          url: 'https://e-hentai.org/g/$gid/${r['token']}/',
          title: title,
          cover: r['thumb'] as String? ?? '',
          tags: tags,
        ));
      }
      for (final a in items) {
        final tags = keepReadingLanguage(violetTags(a.tags), a.title);
        sink.writeln(jsonEncode({
          'url': a.url,
          'title': a.title,
          'cover': a.cover,
          'ord': ord++,
          'dup': dupKey(a.title, tags),
          'tags': [for (final t in tags) [t.ns, t.name]],
        }));
      }
      kept += items.length;
      if ((kept + skipped) % 100000 < 5000) print('kept $kept, skipped $skipped');
    }
    await sink.close();
    await ratings.close();
    print('DONE: kept $kept, skipped (already in catalog) $skipped');
    await src.close();
  }, timeout: Timeout.none);
}
