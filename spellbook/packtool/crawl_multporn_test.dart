// Crawls MultPorn into /home/claude/packs/multporn.db: the full list, each
// comic's tags, then every character page for character tags. Resumable.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/engine/multporn.dart';
import 'package:folio_reader/models.dart';
import 'package:folio_reader/tags.dart';
import 'package:html/parser.dart' as hp;
import 'package:http/http.dart' as http;

import 'pack_writer.dart';

const workers = 6;
const root = 'https://multporn.net';
const ua = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Mobile Safari/537.36';

void main() {
  test('crawl multporn', () async {
    HttpOverrides.global = ProxyOverrides();
    final w = PackWriter('/home/claude/packs/multporn.db');
    await w.open();
    final client = http.Client();
    final stopAt = DateTime.now().add(const Duration(minutes: 110));
    var errors = 0;

    Future<String?> get(String url) async {
      for (var attempt = 0; attempt < 5; attempt++) {
        try {
          final r = await client
              .get(Uri.parse(url), headers: {'User-Agent': ua, 'Referer': '$root/'})
              .timeout(const Duration(seconds: 40));
          if (r.statusCode == 404) return null;
          if (r.statusCode == 429 || r.statusCode >= 500) {
            await Future<void>.delayed(Duration(seconds: 10 * (attempt + 1)));
            continue;
          }
          return utf8.decode(r.bodyBytes, allowMalformed: true);
        } catch (_) {
          await Future<void>.delayed(Duration(seconds: 3 * (attempt + 1)));
        }
      }
      errors++;
      return null;
    }

    bool timeUp() => DateTime.now().isAfter(stopAt);

    // 1. The list, newest first.
    var page = int.parse(await w.meta('listPage') ?? '0');
    if (await w.meta('listDone') == null) {
      log('multporn: list from page $page');
      var done = false;
      while (!done && !timeUp()) {
        final batch = [for (var p = page; p < page + workers; p++) p];
        final docs = await Future.wait(batch.map((p) => get('$root/new?rule34=2&page=$p')));
        for (var i = 0; i < batch.length; i++) {
          final body = docs[i];
          if (body == null) continue;
          final doc = hp.parse(body);
          await w.add(multpornItems(doc, '$root/new?rule34=2&page=${batch[i]}', 'mp'), detail: false);
          if (multpornNext(doc, '$root/new?rule34=2&page=${batch[i]}') == null) done = true;
        }
        page = batch.last + 1;
        await w.setMeta('listPage', '$page');
        if (page % 60 == 0) log('multporn: list page $page, ${await w.count()} comics');
      }
      if (done) await w.setMeta('listDone', '1');
    }

    // 2. Each comic's own tags.
    while (!timeUp()) {
      final rows = await w.db.rawQuery('SELECT url, title, cover FROM articles WHERE detail = 0 LIMIT 120');
      if (rows.isEmpty) break;
      for (var i = 0; i < rows.length && !timeUp(); i += workers) {
        final chunk = rows.sublist(i, i + workers > rows.length ? rows.length : i + workers);
        await Future.wait(chunk.map((r) async {
          final url = r['url'] as String;
          final body = await get(url);
          final tags = body == null ? <Tag>[] : multpornTags(hp.parse(body));
          final keep = [
            for (final t in await w.db.rawQuery('SELECT ns, name FROM tags WHERE url = ?', [url]))
              Tag(t['ns'] as String, t['name'] as String),
          ];
          await w.add([
            Article(sourceId: 'mp', url: url, title: r['title'] as String, cover: r['cover'] as String,
                tags: {...keep, ...tags}.toList()),
          ], replaceTags: true);
          // Mark done even with no tags so it isn't fetched again.
          await w.db.rawUpdate('UPDATE articles SET detail = 1 WHERE url = ?', [url]);
        }));
      }
      final left = (await w.db.rawQuery('SELECT COUNT(*) AS c FROM articles WHERE detail = 0')).first['c'];
      log('multporn: tags, $left comics left, $errors errors');
    }

    // 3. Characters: tag every comic listed on each character's page.
    if (!timeUp() && await w.meta('charsDone') == null) {
      var idx = int.parse(await w.meta('charIndex') ?? '0');
      while (!timeUp()) {
        final body = await get(idx == 0 ? '$root/characters' : '$root/characters?page=$idx');
        if (body == null) break;
        final chars = multpornCharacters(hp.parse(body));
        if (chars.isEmpty) {
          await w.setMeta('charsDone', '1');
          break;
        }
        for (var i = 0; i < chars.length; i += workers) {
          final chunk = chars.sublist(i, i + workers > chars.length ? chars.length : i + workers);
          await Future.wait(chunk.map((c) async {
            final (slug, name) = c;
            for (var k = 0; k < 200; k++) {
              final url = k == 0 ? '$root/characters/$slug' : '$root/characters/$slug?page=0%2C$k';
              final b = await get(url);
              if (b == null) break;
              final items = multpornItems(hp.parse(b), url, 'mp');
              for (final a in items) {
                final exists = (await w.db.rawQuery('SELECT 1 FROM articles WHERE url = ?', [a.url])).isNotEmpty;
                if (!exists) await w.add([a], detail: false);
                await w.db.rawInsert('INSERT OR IGNORE INTO tags(url, ns, name) VALUES(?,?,?)',
                    [a.url, 'character', violetTag('character', name.toLowerCase())?.name ?? name.toLowerCase()]);
              }
              if (!(b.contains('page=0%2C${k + 1}"') || b.contains('page=0,${k + 1}"'))) break;
            }
          }));
        }
        idx++;
        await w.setMeta('charIndex', '$idx');
        log('multporn: characters page $idx done');
      }
    }
    await w.setMeta('engine', 'multporn');
    final left = (await w.db.rawQuery('SELECT COUNT(*) AS c FROM articles WHERE detail = 0')).first['c'];
    if (await w.meta('listDone') != null && await w.meta('charsDone') != null && left == 0) {
      await w.setMeta('complete', DateTime.now().toUtc().toIso8601String());
      log('multporn: DONE, ${await w.count()} comics');
    } else {
      log('multporn: paused, ${await w.count()} comics');
    }
    await w.close();
    client.close();
  }, timeout: Timeout.none);
}
