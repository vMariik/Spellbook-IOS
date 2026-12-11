// Crawls all of 8muses into /home/claude/packs/8muses.db (resumable).
// Run: flutter test packtool/crawl_8muses_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/engine/eightmuses.dart';
import 'package:http/http.dart' as http;

import 'pack_writer.dart';

const workers = 6;
const ua = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Mobile Safari/537.36';

void main() {
  test('crawl 8muses', () async {
    HttpOverrides.global = ProxyOverrides();
    final w = PackWriter('/home/claude/packs/8muses.db');
    await w.open();
    final stateFile = File('/home/claude/packs/8muses.state.json');
    // Each entry: [permalink, page]. A stack, so the crawl goes depth-first
    // and comics come out grouped by artist like on the site.
    var stack = <List<dynamic>>[];
    var seen = <String>{};
    if (stateFile.existsSync()) {
      final s = jsonDecode(stateFile.readAsStringSync()) as Map;
      stack = [for (final e in s['stack'] as List) List<dynamic>.from(e as List)];
      seen = {...(s['seen'] as List).cast<String>()};
      log('8muses: resuming, ${stack.length} queued, ${seen.length} seen, ${await w.count()} comics');
    } else {
      stack = [
        ['', 1]
      ];
      seen = {''};
    }
    if (stack.isEmpty) {
      log('8muses: already complete');
      return;
    }
    final client = http.Client();
    var fetched = 0, errors = 0, inFlight = 0;
    final pending = <Future<void>>[];
    final stopAt = DateTime.now().add(const Duration(minutes: 110));
    var lastSave = DateTime.now();

    Future<Map<String, dynamic>?> get(String url) async {
      for (var attempt = 0; attempt < 5; attempt++) {
        try {
          final r = await client
              .get(Uri.parse(url), headers: {'User-Agent': ua, 'Referer': '${EightMusesEngine.root}/'})
              .timeout(const Duration(seconds: 40));
          if (r.statusCode == 404) return null;
          if (r.statusCode == 429 || r.statusCode >= 500) {
            await Future<void>.delayed(Duration(seconds: 10 * (attempt + 1)));
            continue;
          }
          return eightMusesData(utf8.decode(r.bodyBytes, allowMalformed: true));
        } catch (_) {
          await Future<void>.delayed(Duration(seconds: 3 * (attempt + 1)));
        }
      }
      errors++;
      return null;
    }

    Future<void> save() async {
      stateFile.writeAsStringSync(jsonEncode({'stack': stack, 'seen': seen.toList()}));
    }

    Future<void> visit(String perm, int page) async {
      final d = await get(EightMusesEngine.albumUrl(perm, page));
      fetched++;
      if (d == null) return;
      final pics = (d['pictures'] as List?) ?? const [];
      if (pics.isNotEmpty && page == 1) {
        await w.add([eightMusesArticle(d, '8m')]);
      }
      final albums = (d['albums'] as List?) ?? const [];
      final children = <List<dynamic>>[];
      for (final a in albums) {
        final p = (a as Map)['permalink']?.toString();
        if (p == null || p.isEmpty || a['isPrivate'] == true || !seen.add(p)) continue;
        children.add([p, 1]);
      }
      final pages = (d['pages'] as num?)?.toInt() ?? 1;
      if (page == 1 && albums.isNotEmpty) {
        for (var i = pages; i >= 2; i--) {
          stack.add([perm, i]);
        }
      }
      // Push children reversed so the first album is visited next.
      stack.addAll(children.reversed);
    }

    while (DateTime.now().isBefore(stopAt)) {
      while (inFlight < workers && stack.isNotEmpty) {
        final e = stack.removeLast();
        inFlight++;
        late Future<void> f;
        f = visit(e[0] as String, (e[1] as num).toInt()).whenComplete(() {
          inFlight--;
          pending.remove(f);
        });
        pending.add(f);
      }
      if (pending.isEmpty && stack.isEmpty) break;
      await Future.any(pending);
      if (DateTime.now().difference(lastSave).inSeconds > 60) {
        lastSave = DateTime.now();
        await save();
        log('8muses: $fetched pages, ${await w.count()} comics, ${stack.length} queued, $errors errors');
      }
    }
    await Future.wait(List.of(pending));
    await save();
    final n = await w.count();
    if (stack.isEmpty) {
      await w.setMeta('complete', DateTime.now().toUtc().toIso8601String());
      log('8muses: DONE, $n comics');
    } else {
      log('8muses: paused for restart, $n comics, ${stack.length} queued');
    }
    await w.setMeta('engine', 'eightmuses');
    await w.close();
    client.close();
  }, timeout: Timeout.none);
}
