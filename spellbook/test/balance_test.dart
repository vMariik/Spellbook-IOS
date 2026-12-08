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
    expect(await hitomiOnPage(), 0);
    final report = await db.balanceReport();
    expect(report['hi'], (300, 300));
    expect(report['nh'], (300, 0));
    await db.rebalanceSite('hi');
    final page = await hitomiOnPage();
    expect(page, inInclusiveRange(25, 35));
    expect((await db.balanceReport())['hi'], (300, 0));
    // Each site keeps its own order.
    final hi = await db.search('', sources: const {'hi': 'hitomi'}, limit: 3);
    expect(hi.map((x) => x.url), ['https://hi/0', 'https://hi/1', 'https://hi/2']);
  });
}
