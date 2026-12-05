// Merging a ready-made index into the real database.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/db.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  test('pack import', () async {
    const path = '/tmp/pack_sample.db';
    if (!File(path).existsSync()) return;
    await db.open();
    await db.clearAll();
    final n = await db.importPack('src_8m', path);
    final again = await db.importPack('src_8m', path);
    final hits = await db.search('tag:milf', sources: {'src_8m': '8muses'}, limit: 5);
    print('imported $n, again $again, milf hits ${hits.length}: ${hits.map((a) => a.title).take(3)}');
    final c = await db.counts('src_8m');
    print('counts total=${c.total} detailed=${c.detailed}');
    expect(n, greaterThan(0));
    expect(again, 0); // replaced, not added twice
  });
}
