// The image loader finishes (and shares one download between callers).
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/net_image.dart';

void main() {
  test('image download completes', () async {
    HttpOverrides.global = null;
    var hits = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) {
      hits++;
      r.response
        ..headers.contentType = ContentType('image', 'png')
        ..add(List.filled(1000, 7))
        ..close();
    });
    final url = 'http://127.0.0.1:${server.port}/x${DateTime.now().microsecondsSinceEpoch}.png';
    final both = await Future.wait([
      imageFetcher.get(url, const {}, (_, __) {}),
      imageFetcher.get(url, const {}, (_, __) {}),
    ]).timeout(const Duration(seconds: 10));
    expect(both[0].length, 1000);
    expect(hits, 1);
    final again = await imageFetcher.get(url, const {}, (_, __) {}).timeout(const Duration(seconds: 10));
    expect(again.length, 1000);
    expect(hits, 1); // from the disk cache
    await server.close(force: true);
  });
}
