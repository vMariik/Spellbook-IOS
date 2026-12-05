import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/engine/engine.dart';
import 'package:folio_reader/models.dart';
import 'package:folio_reader/tags.dart';
import 'package:folio_reader/versions.dart';

class _P extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? c) =>
      super.createHttpClient(c)..findProxy = HttpClient.findProxyFromEnvironment;
}

void main() {
  HttpOverrides.global = _P();
  test('versions on e-hentai', () async {
    final e = createEngine(SourceConfig(id: 'eh', name: 'eh', url: 'https://e-hentai.org/', engine: 'ehentai'));
    const title = '[Geso Smith] Ai Tokidoki Bonyuu';
    final r = await e.webSearch('artist:geso_smith ai tokidoki bonyuu', null);
    print('search results: ${r.items.length}');
    for (final x in r.items) {
      print('${sameComic(title, x.title) ? "MATCH" : "     "} ${languageOf(violetTags(x.tags)).padRight(10)} ${x.title}');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
