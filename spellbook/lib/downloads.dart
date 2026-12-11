import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'engine/engine.dart';
import 'models.dart';
import 'net_image.dart';
import 'store.dart';

/// One comic saved for offline reading.
class SavedComic {
  SavedComic({required this.article, required this.chapters, required this.savedAt, this.done = false});
  final Article article;

  /// Chapter id → title and the image address of every page, in order.
  final List<SavedChapter> chapters;
  final DateTime savedAt;
  bool done;

  int get pageCount => chapters.fold(0, (n, c) => n + c.pages.length);

  Map<String, dynamic> toJson() => {
        'article': article.toJson(),
        'chapters': [for (final c in chapters) c.toJson()],
        'savedAt': savedAt.toIso8601String(),
        'done': done,
      };

  factory SavedComic.fromJson(Map<String, dynamic> j) => SavedComic(
        article: Article.fromJson(j['article'] as Map<String, dynamic>),
        chapters: [for (final c in (j['chapters'] as List? ?? const [])) SavedChapter.fromJson(c as Map<String, dynamic>)],
        savedAt: DateTime.tryParse(j['savedAt'] as String? ?? '') ?? DateTime.now(),
        done: j['done'] as bool? ?? false,
      );
}

class SavedChapter {
  SavedChapter(this.id, this.title, this.pages);
  final String id;
  final String title;
  final List<String> pages;
  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'pages': pages};
  factory SavedChapter.fromJson(Map<String, dynamic> j) => SavedChapter(
      j['id'] as String, j['title'] as String? ?? '', [for (final p in (j['pages'] as List? ?? const [])) '$p']);
}

/// Saves whole comics (every page image) to the phone, so they open with no
/// connection. Pages are kept outside the image cache, which can be pruned.
class Downloads extends ChangeNotifier {
  Directory? _dir;
  final Map<String, SavedComic> saved = {};

  /// Comic key → pages saved so far / total, while it's downloading.
  final Map<String, (int, int)> progress = {};
  final List<String> _queue = [];
  final Map<String, Article> _queued = {};
  bool _running = false;

  @visibleForTesting
  Directory? dirOverride;

  Future<void> init() async {
    final base = dirOverride ?? Directory('${(await getApplicationSupportDirectory()).path}/downloads');
    if (!base.existsSync()) base.createSync(recursive: true);
    _dir = base;
    final index = File('${base.path}/index.json');
    if (index.existsSync()) {
      try {
        final j = jsonDecode(await index.readAsString()) as List;
        for (final e in j) {
          final c = SavedComic.fromJson(e as Map<String, dynamic>);
          saved[c.article.key] = c;
        }
      } catch (_) {}
    }
    ImageFetcher.pinned = fileFor;
    // Finish anything that was interrupted.
    for (final c in saved.values.where((c) => !c.done).toList()) {
      enqueue(c.article);
    }
    notifyListeners();
  }

  File? fileFor(String url) {
    final d = _dir;
    if (d == null) return null;
    return File('${d.path}/${ImageFetcher.fileName(url)}');
  }

  Future<void> _save() async {
    final d = _dir;
    if (d == null) return;
    await File('${d.path}/index.json').writeAsString(jsonEncode([for (final c in saved.values) c.toJson()]));
  }

  bool isSaved(String key) => saved[key]?.done == true;
  bool isBusy(String key) => _queued.containsKey(key);

  /// The saved page list of a chapter, if it's fully on the phone.
  List<PageRef>? pagesFor(String key, String chapterId) {
    final c = saved[key];
    if (c == null || !c.done) return null;
    for (final ch in c.chapters) {
      if (ch.id == chapterId) return [for (final u in ch.pages) PageRef(u)];
    }
    return null;
  }

  List<Chapter>? chaptersFor(String key) {
    final c = saved[key];
    if (c == null || !c.done) return null;
    return [for (final ch in c.chapters) Chapter(id: ch.id, title: ch.title)];
  }

  void enqueue(Article a) {
    if (_queued.containsKey(a.key)) return;
    _queued[a.key] = a;
    _queue.add(a.key);
    progress[a.key] = progress[a.key] ?? (0, 0);
    notifyListeners();
    unawaited(_pump());
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (_queue.isNotEmpty) {
        final key = _queue.first;
        final a = _queued[key]!;
        try {
          await _download(a);
        } catch (e) {
          debugPrint('download failed: $e');
        }
        _queue.remove(key);
        _queued.remove(key);
        progress.remove(key);
        notifyListeners();
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _download(Article a) async {
    final source = store.sourceById(a.sourceId);
    if (source == null) return;
    final engine = createEngine(source);
    var comic = saved[a.key];
    if (comic == null || comic.chapters.isEmpty) {
      final d = await engine.detail(a);
      final chapters = <SavedChapter>[];
      for (final ch in d.chapters) {
        final refs = await engine.pages(ch);
        final urls = <String>[];
        for (final r in refs) {
          urls.add(r.isHtml ? await engine.resolvePage(r) : r.url);
        }
        chapters.add(SavedChapter(ch.id, ch.title, urls));
      }
      comic = SavedComic(article: a, chapters: chapters, savedAt: DateTime.now());
      saved[a.key] = comic;
      await _save();
    }
    final all = [for (final c in comic.chapters) ...c.pages];
    var got = 0;
    progress[a.key] = (0, all.length);
    notifyListeners();
    final headers = engine.imageHeaders;
    // A few pages at a time; each tried up to three times.
    var next = 0;
    var failed = 0;
    Future<void> worker() async {
      while (next < all.length) {
        final url = all[next++];
        final f = fileFor(url)!;
        if (!f.existsSync() || f.lengthSync() == 0) {
          var ok = false;
          for (var attempt = 0; attempt < 3 && !ok; attempt++) {
            try {
              final bytes = await imageFetcher.fetchFresh(url, headers);
              await f.writeAsBytes(bytes, flush: true);
              ok = true;
            } catch (_) {
              await Future<void>.delayed(Duration(seconds: 1 + attempt * 2));
            }
          }
          if (!ok) failed++;
        }
        got++;
        progress[a.key] = (got, all.length);
        notifyListeners();
      }
    }

    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
    comic.done = failed == 0;
    await _save();
  }

  Future<void> remove(String key) async {
    final c = saved.remove(key);
    _queue.remove(key);
    _queued.remove(key);
    progress.remove(key);
    if (c != null) {
      // Keep files another saved comic still uses.
      final keep = {for (final o in saved.values) for (final ch in o.chapters) ...ch.pages};
      for (final ch in c.chapters) {
        for (final u in ch.pages) {
          if (keep.contains(u)) continue;
          final f = fileFor(u);
          if (f != null && f.existsSync()) f.deleteSync();
        }
      }
    }
    await _save();
    notifyListeners();
  }

  /// Space the saved pages take, in bytes.
  Future<int> sizeOnDisk() async {
    final d = _dir;
    if (d == null) return 0;
    var n = 0;
    await for (final e in d.list()) {
      if (e is File) n += await e.length();
    }
    return n;
  }
}

final Downloads downloads = Downloads();
