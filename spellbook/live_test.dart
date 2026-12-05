// Live checks against the real sites (run by hand, needs network):
//   flutter test test_live/live_test.dart --name <site>
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/engine/engine.dart';
import 'package:folio_reader/models.dart';

class _ProxyOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final c = super.createHttpClient(context);
    c.findProxy = HttpClient.findProxyFromEnvironment;
    return c;
  }
}

Future<void> check(String engine, String url) async {
  final s = SourceConfig(id: engine, name: engine, url: url, engine: engine, profile: {'listUrl': url});
  final e = createEngine(s);
  final list = await e.listPage(null, 1);
  print('[$engine] list page 1: ${list.items.length} items, next=${list.nextUrl}');
  for (final a in list.items.take(3)) {
    print('  - ${a.title}\n    ${a.url}\n    cover=${a.cover}\n    tags=${a.tags.map((t) => t.token).join(' ')}');
  }
  final a = list.items.firstWhere((x) => x.url.isNotEmpty);
  final d = await e.detail(a);
  print('[$engine] detail: ${d.chapters.length} chapters, ${d.tags.length} tags: ${d.tags.map((t) => t.token).join(' ')}');
  final pages = await e.pages(d.chapters.first);
  print('[$engine] pages of "${d.chapters.first.title}": ${pages.length}');
  final first = await e.resolvePage(pages.first);
  final last = await e.resolvePage(pages.last);
  print('  first image: $first\n  last image: $last');
  for (final img in [first, last]) {
    final req = await HttpClient().getUrl(Uri.parse(img));
    e.imageHeaders.forEach(req.headers.set);
    final res = await req.close();
    final bytes = await res.fold<int>(0, (n, b) => n + b.length);
    print('  image HTTP ${res.statusCode}, ${(bytes / 1024).round()} KB');
  }
}

void main() {
  HttpOverrides.global = _ProxyOverrides();
  test('ehentai', () => check('ehentai', 'https://e-hentai.org/'), timeout: const Timeout(Duration(minutes: 5)));
  test('hentai2read', () => check('hentai2read', 'https://hentai2read.com/'), timeout: const Timeout(Duration(minutes: 5)));
  test('hentaifox', () => check('imhentai', 'https://hentaifox.com/'), timeout: const Timeout(Duration(minutes: 5)));
  test('luscious', () => check('luscious', 'https://members.luscious.net/'), timeout: const Timeout(Duration(minutes: 5)));
}
