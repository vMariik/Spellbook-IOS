import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/db.dart';
import 'package:folio_reader/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('export and restore the library file', () async {
    await db.open();
    await db.clearAll();
    var n = 0;
    await db.addListed([
      for (var i = 0; i < 50; i++) Article(sourceId: 's', url: 'https://s/$i', title: 'Comic $i', tags: const [Tag('tag', 'x')])
    ], order: () => n--);
    final path = await db.libraryFileForExport();
    final copy = '${Directory.systemTemp.path}/lib_copy.db';
    await File(path).copy(copy);
    expect(await AppDb.libraryComics(copy), 50);
    final junk = '${Directory.systemTemp.path}/junk.db';
    await File(junk).writeAsString('not a database');
    expect(await AppDb.libraryComics(junk), isNull);
    await db.clearAll();
    expect((await db.search('', sources: const {'s': 'S'}, limit: 100)).length, 0);
    await db.replaceLibrary(copy);
    expect(File(copy).existsSync(), false);
    final back = await db.search('', sources: const {'s': 'S'}, limit: 100);
    expect(back.length, 50);
    expect(back.first.tags.map((t) => t.name), contains('x'));
    // The copied library had no title index: even when this install thinks
    // its index is ready, it's rebuilt, and word search finds titles.
    expect(await db.ensureFts(ready: true), true);
    final hit = await db.search('comic', sources: const {'s': 'S'}, limit: 100);
    expect(hit.length, 50);
    expect(await db.needsRatings(), true);
  });
}
