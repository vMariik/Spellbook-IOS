// Adds the app's duplicate keys (and tag clean-up) to a crawled JSON-lines
// file, newest first as given: IN=<file.jsonl> OUT=<file.jsonl>
// Then tools/jsonl_to_pack.py turns OUT into a pack.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/db.dart' show dupKey;
import 'package:folio_reader/models.dart';
import 'package:folio_reader/tags.dart';

void main() {
  test('jsonl → pack rows', () async {
    final inPath = Platform.environment['IN']!;
    final outPath = Platform.environment['OUT']!;
    final have = <String>{};
    final haveFile = Platform.environment['HAVE'];
    if (haveFile != null) have.addAll(File(haveFile).readAsLinesSync());
    final sink = File(outPath).openWrite();
    var ord = 0, dup = 0;
    for (final line in File(inPath).readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      final j = jsonDecode(line) as Map<String, dynamic>;
      final title = j['title'] as String;
      final tags = keepReadingLanguage(
          violetTags([for (final t in (j['tags'] as List)) Tag((t as List)[0] as String, t[1] as String)]), title);
      final key = dupKey(title, tags);
      if (have.contains(key)) dup++;
      sink.writeln(jsonEncode({
        'url': j['url'],
        'title': title,
        'cover': j['cover'] ?? '',
        'ord': ord++,
        'dup': key,
        'tags': [for (final t in tags) [t.ns, t.name]],
      }));
    }
    await sink.close();
    print('DONE rows=$ord alreadyInCatalog=$dup');
  }, timeout: Timeout.none);
}
