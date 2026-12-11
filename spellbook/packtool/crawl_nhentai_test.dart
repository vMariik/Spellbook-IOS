// Crawls all of nhentai (its JSON API) into /home/claude/packs/nhentai.db.
// Resumable. Run: flutter test packtool/crawl_nhentai_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/engine/nhentai.dart';
import 'package:folio_reader/models.dart';
import 'package:http/http.dart' as http;

import 'pack_writer.dart';

const workers = 4;
const api = 'https://nhentai.net/api/v2';
const ua = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Mobile Safari/537.36';

void main() {
  test('crawl nhentai', () async {
    HttpOverrides.global = ProxyOverrides();
    final w = PackWriter('/home/claude/packs/nhentai.db');
    await w.open();
    final client = http.Client();
    final tagFile = File('/home/claude/packs/nhentai.tags.json');
    final tags = <int, Tag>{};
    if (tagFile.existsSync()) {
      (jsonDecode(tagFile.readAsStringSync()) as Map).forEach((k, v) {
        tags[int.parse(k as String)] = Tag((v as List)[0] as String, v[1] as String);
      });
    }
    var next = int.parse(await w.meta('nextPage') ?? '1');
    var lastPage = int.parse(await w.meta('lastPage') ?? '0');
    var errors = 0;
    final stopAt = DateTime.now().add(const Duration(minutes: 110));

    Future<dynamic> get(String url) async {
      for (var attempt = 0; attempt < 6; attempt++) {
        try {
          final r = await client
              .get(Uri.parse(url), headers: {'User-Agent': ua, 'Accept': 'application/json'})
              .timeout(const Duration(seconds: 40));
          if (r.statusCode == 429 || r.statusCode >= 500) {
            await Future<void>.delayed(Duration(seconds: 15 * (attempt + 1)));
            continue;
          }
          if (r.statusCode != 200) throw HttpException('${r.statusCode}');
          return jsonDecode(utf8.decode(r.bodyBytes));
        } catch (_) {
          await Future<void>.delayed(Duration(seconds: 4 * (attempt + 1)));
        }
      }
      errors++;
      return null;
    }

    Future<void> resolve(Iterable<int> ids) async {
      final missing = ids.where((i) => !tags.containsKey(i)).toSet().toList();
      for (var i = 0; i < missing.length; i += 100) {
        final chunk = missing.sublist(i, i + 100 > missing.length ? missing.length : i + 100);
        final list = await get('$api/tags/ids?ids=${chunk.join(',')}');
        if (list is! List) continue;
        for (final t in list) {
          final tag = nhentaiTag(t as Map);
          if (tag != null) tags[(t['id'] as num).toInt()] = tag;
        }
      }
    }

    Future<List?> page(int p) async {
      final d = await get('$api/galleries?page=$p&per_page=100');
      if (d is! Map) return null;
      lastPage = (d['num_pages'] as num?)?.toInt() ?? lastPage;
      return d['result'] as List? ?? const [];
    }

    if (lastPage == 0) await page(1);
    log('nhentai: from page $next of $lastPage, ${await w.count()} comics, ${tags.length} tags known');
    var lastLog = DateTime.now();
    while (next <= lastPage && DateTime.now().isBefore(stopAt)) {
      final batch = [for (var p = next; p < next + workers && p <= lastPage; p++) p];
      final results = await Future.wait(batch.map(page));
      if (results.any((r) => r == null)) {
        log('nhentai: page fetch failed near $next, retrying');
        await Future<void>.delayed(const Duration(seconds: 30));
        continue;
      }
      final all = [for (final r in results) ...r!];
      await resolve([
        for (final g in all)
          for (final id in ((g as Map)['tag_ids'] as List? ?? const [])) (id as num).toInt(),
      ]);
      final items = [
        for (final g in all)
          nhentaiArticle(
            g as Map,
            'nh',
            [
              for (final id in (g['tag_ids'] as List? ?? const []))
                if (tags[(id as num).toInt()] != null) tags[id.toInt()]!,
            ],
            'https://t${(g['id'] as num).toInt() % 4 + 1}.nhentai.net',
          ),
      ];
      await w.add(items);
      next = batch.last + 1;
      await w.setMeta('nextPage', '$next');
      await w.setMeta('lastPage', '$lastPage');
      if (DateTime.now().difference(lastLog).inSeconds > 60) {
        lastLog = DateTime.now();
        tagFile.writeAsStringSync(jsonEncode({for (final e in tags.entries) '${e.key}': [e.value.ns, e.value.name]}));
        log('nhentai: page $next/$lastPage, ${await w.count()} comics, ${tags.length} tags, $errors errors');
      }
    }
    tagFile.writeAsStringSync(jsonEncode({for (final e in tags.entries) '${e.key}': [e.value.ns, e.value.name]}));
    await w.setMeta('engine', 'nhentai');
    if (next > lastPage) {
      await w.setMeta('complete', DateTime.now().toUtc().toIso8601String());
      log('nhentai: DONE, ${await w.count()} comics');
    } else {
      log('nhentai: paused at page $next, ${await w.count()} comics');
    }
    await w.close();
    client.close();
  }, timeout: Timeout.none);
}
