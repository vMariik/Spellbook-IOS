/// Ready-made indexes ("packs"): a whole site's catalog, prepared ahead of
/// time and downloaded in one go instead of being crawled page by page on
/// the phone. Spellbook then only checks the site for comics added since.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'db.dart';
import 'indexer.dart';
import 'models.dart';
import 'net.dart';
import 'store.dart';

const String packsBase = 'https://raw.githubusercontent.com/vMariik/Spellbook-IOS/packs';

class PackInfo {
  PackInfo(Map j)
      : id = j['id'].toString(),
        host = j['host'].toString(),
        label = j['label']?.toString() ?? '',
        parts = [for (final x in (j['parts'] as List? ?? const [])) x.toString()],
        bytes = (j['bytes'] as num?)?.toInt() ?? 0,
        comics = (j['comics'] as num?)?.toInt() ?? 0,
        created = DateTime.tryParse(j['created']?.toString() ?? '') ?? DateTime(2026),
        recommended = j['recommended'] == true;
  final String id, host, label;
  final List<String> parts;
  final int bytes, comics;
  final DateTime created;
  final bool recommended;

  String get size => bytes > 1 << 30
      ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
      : '${(bytes / (1 << 20)).toStringAsFixed(0)} MB';
}

List<PackInfo>? _manifest;

/// The packs on offer (cached for the session).
Future<List<PackInfo>> availablePacks({bool refresh = false}) async {
  if (_manifest != null && !refresh) return _manifest!;
  final res = await http
      .get(Uri.parse('$packsBase/packs.json?t=${DateTime.now().millisecondsSinceEpoch ~/ 60000}'))
      .timeout(const Duration(seconds: 20));
  if (res.statusCode != 200) throw SiteException('No ready-made indexes are available right now.');
  final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
  _manifest = [for (final x in (j['packs'] as List? ?? const [])) PackInfo(x as Map)];
  return _manifest!;
}

String _host(String url) {
  final h = (Uri.tryParse(url)?.host ?? '').toLowerCase();
  return h.startsWith('www.') ? h.substring(4) : h;
}

/// Packs made for this site.
Future<List<PackInfo>> packsFor(SourceConfig s) async {
  final host = _host(s.url);
  return [
    for (final pk in await availablePacks())
      if (host == pk.host || host.endsWith('.${pk.host}')) pk,
  ];
}

/// Downloads [packs] and merges them into the index of [s]. [progress]
/// gets (stage, 0..1).
Future<int> installPacks(SourceConfig s, List<PackInfo> packs,
    void Function(String stage, double fraction) progress) async {
  final dir = await getDatabasesPath();
  final total = packs.fold<int>(0, (n, pk) => n + pk.bytes);
  var done = 0;
  var added = 0;
  DateTime? oldest;
  for (final pk in packs) {
    final gz = File(p.join(dir, '${pk.id}.download.gz'));
    final file = File(p.join(dir, '${pk.id}.pack.db'));
    try {
      // 1. Download every part into one .gz file.
      final sink = gz.openWrite();
      try {
        for (final part in pk.parts) {
          final req = http.Request('GET', Uri.parse('$packsBase/$part'));
          final res = await httpClient.send(req).timeout(const Duration(seconds: 60));
          if (res.statusCode != 200) throw SiteException('Download failed (HTTP ${res.statusCode}).');
          await for (final chunk in res.stream) {
            sink.add(chunk);
            done += chunk.length;
            progress('Downloading ${pk.label.isEmpty ? s.name : pk.label}',
                total == 0 ? 0 : (done / total).clamp(0, 1).toDouble());
          }
        }
      } finally {
        await sink.close();
      }
      // 2. Unpack.
      progress('Unpacking', 1);
      await gz.openRead().transform(gzip.decoder).pipe(file.openWrite());
      await gz.delete();
      // 3. Merge.
      progress('Adding to your library', 1);
      added += await db.importPack(s.id, file.path);
      if (oldest == null || pk.created.isBefore(oldest)) oldest = pk.created;
    } finally {
      if (gz.existsSync()) gz.deleteSync();
      if (file.existsSync()) file.deleteSync();
    }
  }
  await indexer.afterPack(s, oldest ?? DateTime.now());
  // The new comics get their ratings too.
  unawaited(updateRatings(force: true));
  return added;
}

bool _ratingsBusy = false;

/// Downloads gallery ratings (from E-Hentai, matched to every site's copy
/// by duplicate key) when there are newer ones, for "Top rated" and
/// "Best match". Quietly does nothing when offline.
Future<void> updateRatings({bool force = false}) async {
  if (_ratingsBusy) return;
  _ratingsBusy = true;
  final dir = await getDatabasesPath();
  final gz = File(p.join(dir, 'ratings.download.gz'));
  final file = File(p.join(dir, 'ratings.pack.db'));
  try {
    final all = await availablePacks(refresh: true);
    final pk = all.where((x) => x.id == 'ratings').firstOrNull;
    if (pk == null) return;
    final stamp = pk.created.toIso8601String();
    if (!force && store.ratingsAt == stamp && !await db.needsRatings()) return;
    final sink = gz.openWrite();
    try {
      for (final part in pk.parts) {
        final res = await httpClient
            .send(http.Request('GET', Uri.parse('$packsBase/$part')))
            .timeout(const Duration(seconds: 60));
        if (res.statusCode != 200) return;
        await sink.addStream(res.stream);
      }
    } finally {
      await sink.close();
    }
    await gz.openRead().transform(gzip.decoder).pipe(file.openWrite());
    await db.importRatings(file.path);
    store.ratingsAt = stamp;
  } catch (_) {
    // Try again next time.
  } finally {
    _ratingsBusy = false;
    if (gz.existsSync()) gz.deleteSync();
    if (file.existsSync()) file.deleteSync();
  }
}

/// Whether a pack was already installed for this site.
bool hasPack(SourceConfig s) => s.profile['packInstalled'] != null;

/// Marks the pack in the site's settings.
void notePack(SourceConfig s, List<PackInfo> packs) {
  s.profile['packInstalled'] = [for (final pk in packs) pk.id];
  store.saveSources(notify: false);
}
