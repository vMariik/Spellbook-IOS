import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/engine/engine.dart';
import 'package:folio_reader/models.dart';
import 'package:folio_reader/versions.dart';

class _P extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? c) =>
      super.createHttpClient(c)..findProxy = HttpClient.findProxyFromEnvironment;
}

void main() {
  HttpOverrides.global = _P();
  test('series grouping on e-hentai', () async {
    final e = createEngine(SourceConfig(id: 'eh', name: 'eh', url: 'https://e-hentai.org/', engine: 'ehentai'));
    final firsts = (await e.webSearch('zenpen english', null)).items.take(4).toList();
    for (final a in firsts) {
      final r = await e.webSearch(seriesKey(a.title), null);
      final vols = [a, ...r.items.where((x) => sameSeries(a.title, x.title))];
      print('--- ${a.title}');
      for (final v in vols) {
        print('  #${volumeNumber(v.title)}  ${v.title}');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
