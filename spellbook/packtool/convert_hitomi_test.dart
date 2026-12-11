// Turns Violet's published Hitomi database (rawdata/data.db) into
// /home/claude/packs/hitomi.db in pack format. Comics only (doujinshi and
// manga); CG sets and image sets are left out.
// Run: flutter test packtool/convert_hitomi_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/engine/hitomi.dart' show hitomiCoverRef;
import 'package:folio_reader/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'pack_writer.dart';

List<String> _list(Object? v) => (v as String? ?? '')
    .split('|')
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty && s.toLowerCase() != 'n/a')
    .toList();

String _unescape(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'");

void main() {
  test('convert hitomi', () async {
    final out = File('/home/claude/packs/hitomi.db');
    if (out.existsSync()) out.deleteSync();
    final w = PackWriter(out.path);
    await w.open();
    final src = await databaseFactoryFfi.openDatabase('/home/claude/hitomi/rawdata/data.db',
        options: OpenDatabaseOptions(readOnly: true));
    var last = 1 << 31;
    var n = 0;
    while (true) {
      final rows = await src.rawQuery(
          "SELECT * FROM HitomiColumnModel WHERE Id < ? AND Type IN ('doujinshi', 'manga') "
          'ORDER BY Id DESC LIMIT 5000',
          [last]);
      if (rows.isEmpty) break;
      final items = <Article>[];
      for (final r in rows) {
        final id = r['Id'] as int;
        final tags = <Tag>[
          Tag('type', r['Type'] as String),
          for (final a in _list(r['Artists'])) Tag('artist', a),
          for (final g in _list(r['Groups'])) Tag('group', g),
          for (final s in _list(r['Series'])) Tag('series', s),
          for (final c in _list(r['Characters'])) Tag('character', c),
          for (final t in _list(r['Tags']))
            t.startsWith('female:')
                ? Tag('female', t.substring(7))
                : t.startsWith('male:')
                    ? Tag('male', t.substring(5))
                    : Tag('tag', t),
          if ((r['Language'] as String? ?? '').isNotEmpty && r['Language'] != 'n/a')
            Tag('language', r['Language'] as String),
        ];
        items.add(Article(
          sourceId: 'hi',
          url: 'https://hitomi.la/galleries/$id.html',
          title: _unescape(r['Title'] as String? ?? '#$id'),
          cover: hitomiCoverRef(id),
          tags: tags,
        ));
        last = id;
      }
      await w.add(items);
      n += items.length;
      if (n % 100000 < 5000) log('hitomi: converted $n');
    }
    await w.setMeta('engine', 'hitomi');
    await w.setMeta('complete', DateTime.now().toUtc().toIso8601String());
    log('hitomi: DONE, ${await w.count()} comics');
    await w.close();
    await src.close();
  }, timeout: Timeout.none);
}
