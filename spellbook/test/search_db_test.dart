// The real search code against a real SQLite database.
import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/db.dart';
import 'package:folio_reader/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const sources = {'eh': 'E-Hentai', 'fox': 'HentaiFox'};
  Article a(String id, String title, List<Tag> tags, {String src = 'eh'}) =>
      Article(sourceId: src, url: 'https://x/$id', title: title, tags: tags);

  setUpAll(() async {
    await db.open();
    await db.clearAll();
    var n = 1000;
    await db.addListed([
      a('1', 'Glasses Girl', const [Tag('female', 'big breasts'), Tag('female', 'glasses'), Tag('language', 'english')]),
      a('2', 'Big Only', const [Tag('female', 'big breasts'), Tag('language', 'english')]),
      a('3', 'Glasses Spanish', const [Tag('female', 'big breasts'), Tag('female', 'glasses'), Tag('language', 'spanish')]),
      a('4', 'Fox Glasses', const [Tag('tag', 'big breasts'), Tag('tag', 'glasses'), Tag('language', 'english')], src: 'fox'),
    ], order: () => n--);
  });

  Future<List<String>> titles(String q) async =>
      (await db.search(q, sources: sources)).map((x) => x.title).toList()..sort();

  test('two tags at once', () async {
    expect(await titles('female:big_breasts female:glasses'), ['Fox Glasses', 'Glasses Girl', 'Glasses Spanish']);
  });
  test('three tags at once', () async {
    expect(await titles('female:big_breasts female:glasses language:english'), ['Fox Glasses', 'Glasses Girl']);
  });
  test('tags plus exclusion', () async {
    expect(await titles('female:big_breasts -female:glasses'), ['Big Only']);
  });
  test('plain words match tags in any namespace', () async {
    expect(await titles('glasses big_breasts'), ['Fox Glasses', 'Glasses Girl', 'Glasses Spanish']);
  });
  test('tag: matches the same name under female:/male: too', () async {
    expect(await titles('tag:big_breasts tag:glasses'), ['Fox Glasses', 'Glasses Girl', 'Glasses Spanish']);
  });
  test('male: does not match female:', () async {
    expect(await titles('male:glasses'), ['Fox Glasses']);
  });
  test('count agrees', () async {
    expect(await db.searchCount('female:big_breasts female:glasses', sources: sources), 3);
  });
  test('duplicates across sites collapse to one', () async {
    var n = 5000;
    const t = [Tag('artist', 'kemu'), Tag('language', 'english')];
    await db.addListed([
      a('d1', '[Kemu] Summer Days (Original) [English]', t),
      a('d2', 'Summer Days', t, src: 'fox'),
      a('d3', 'Summer Days', const [Tag('artist', 'kemu'), Tag('language', 'spanish')], src: 'fox'),
      a('d4', 'Summer Days', const [Tag('artist', 'someone else'), Tag('language', 'english')], src: 'fox'),
    ], order: () => n--);
    final all = await db.search('summer', sources: sources);
    final one = await db.search('summer', sources: sources, dedupe: true);
    expect(all.length, 4);
    expect(one.length, 3); // English kemu once, Spanish, other artist
    expect(await db.searchCount('summer', sources: sources, dedupe: true), 3);
    expect(one.first.title, '[Kemu] Summer Days (Original) [English]'); // newest copy
  });
}
