// A library from 2.11 and older moves into the new format.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/db.dart';
import 'package:folio_reader/models.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  test('old library upgrade', () async {
    final dir = await getDatabasesPath();
    for (final f in ['folio_index.db', 'spellbook_v5.db']) {
      final file = File(p.join(dir, f));
      if (file.existsSync()) file.deleteSync();
    }
    final old = await openDatabase(p.join(dir, 'folio_index.db'), version: 4, onCreate: (d, v) async {
      await d.execute('CREATE TABLE articles(key TEXT PRIMARY KEY, source_id TEXT NOT NULL, url TEXT NOT NULL, '
          "title TEXT NOT NULL, title_lc TEXT NOT NULL, cover TEXT NOT NULL DEFAULT '', detail INTEGER NOT NULL DEFAULT 0, "
          "added INTEGER NOT NULL, dup TEXT NOT NULL DEFAULT '')");
      await d.execute('CREATE TABLE tags(article_key TEXT NOT NULL, ns TEXT NOT NULL, name TEXT NOT NULL, '
          'PRIMARY KEY(article_key, ns, name))');
    });
    for (var i = 0; i < 12000; i++) {
      await old.insert('articles', {
        'key': 's1::u$i', 'source_id': 's1', 'url': 'u$i', 'title': 'Comic $i', 'title_lc': 'comic $i',
        'detail': 1, 'added': i, 'dup': '',
      });
      await old.insert('tags', {'article_key': 's1::u$i', 'ns': 'female', 'name': i.isEven ? 'glasses' : 'milf'});
      await old.insert('tags', {'article_key': 's1::u$i', 'ns': 'language', 'name': 'english'});
    }
    await old.close();
    await db.open();
    expect(db.upgrade.value, 0);
    await db.upgradeOldLibrary();
    expect(db.upgrade.value, isNull);
    expect(File(p.join(dir, 'folio_index.db')).existsSync(), isFalse);
    expect((await db.counts('s1')).total, 12000);
    expect(await db.searchCount('female:glasses language:english', sources: {'s1': 'Site'}), 6000);
    final first = await db.search('female:milf', sources: {'s1': 'Site'}, limit: 1);
    expect(first.single.title, 'Comic 11999');
    expect(first.single.tags.map((t) => t.token).toSet(), {'female:milf', 'language:english'});
    expect((await db.suggest('glas')).first.count, 6000);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
