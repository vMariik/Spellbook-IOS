// A site whose first index sat below everything is spread in among the
// others, so searches across all sites show it near the top.
import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/db.dart';
import 'package:folio_reader/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('rebalanceSite brings a below-everything site up', () async {
    await db.open();
    await db.clearAll();
    Article a(String src, int i) => Article(
        sourceId: src, url: 'https://$src/$i', title: '$src comic number $i', tags: const [Tag('female', 'big breasts')]);
    var n = 0;
    await db.addListed([for (var i = 0; i < 300; i++) a('nh', i)], order: () => n--);
    await db.rebalance();
    // Hitomi's first index, placed below everything.
    var low = await db.belowAll();
    await db.addListed([for (var i = 0; i < 300; i++) a('hi', i)], order: () => low--);
    const all = {'nh': 'nhentai', 'hi': 'hitomi'};
    Future<int> hitomiOnPage() async =>
        (await db.search('female:big_breasts', sources: all, limit: 60)).where((x) => x.sourceId == 'hi').length;
    // Searches across sites take turns between them, so it shows anyway.
    expect(await hitomiOnPage(), 30);
    final report = await db.balanceReport();
    expect(report['hi'], (300, 300));
    expect(report['nh'], (300, 0));
    await db.rebalanceSite('hi');
    expect(await hitomiOnPage(), 30);
    expect((await db.balanceReport())['hi'], (300, 0));
    // Turns: one from each site, newest first within each.
    final mixed = await db.search('', sources: all, limit: 6);
    expect(mixed.map((x) => x.url), ['https://hi/0', 'https://nh/0', 'https://hi/1', 'https://nh/1', 'https://hi/2', 'https://nh/2']);
    final next = await db.search('', sources: all, limit: 2, offset: 6);
    expect(next.map((x) => x.url), ['https://hi/3', 'https://nh/3']);
    // Each site keeps its own order.
    final hi = await db.search('', sources: const {'hi': 'hitomi'}, limit: 3);
    expect(hi.map((x) => x.url), ['https://hi/0', 'https://hi/1', 'https://hi/2']);
  });
}
