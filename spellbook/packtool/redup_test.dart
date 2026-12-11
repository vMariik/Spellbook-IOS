// Re-computes the duplicate key of every comic in the given packs with the
// app's current rules. Run: PACKS="nhentai 8muses" flutter test packtool/redup_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/db.dart' show dupKey;
import 'package:folio_reader/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'pack_writer.dart';

void main() {
  test('redup', () async {
    sqfliteFfiInit();
    for (final name in (Platform.environment['PACKS'] ?? '').split(' ').where((s) => s.isNotEmpty)) {
      final d = await databaseFactoryFfi.openDatabase('/home/claude/packs/$name.db');
      var last = '';
      var n = 0;
      while (true) {
        final rows = await d.rawQuery('SELECT url, title FROM articles WHERE url > ? ORDER BY url LIMIT 5000', [last]);
        if (rows.isEmpty) break;
        last = rows.last['url'] as String;
        final tags = <String, List<Tag>>{};
        for (final t in await d.rawQuery(
            "SELECT url, ns, name FROM tags WHERE url >= ? AND url <= ? AND ns IN ('artist', 'series', 'language')",
            [rows.first['url'], last])) {
          (tags[t['url'] as String] ??= []).add(Tag(t['ns'] as String, t['name'] as String));
        }
        final b = d.batch();
        for (final r in rows) {
          b.rawUpdate('UPDATE articles SET dup = ? WHERE url = ?',
              [dupKey(r['title'] as String, tags[r['url']] ?? const []), r['url']]);
        }
        await b.commit(noResult: true);
        n += rows.length;
      }
      log('$name: duplicate keys refreshed for $n comics');
      await d.close();
    }
  }, timeout: Timeout.none);
}
