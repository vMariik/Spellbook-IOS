/// Image loading for covers and pages: a disk cache, automatic retries,
/// time limits, and a cap on parallel downloads so a screen full of covers
/// doesn't choke the connection.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;

import 'engine/hitomi.dart';
import 'net.dart';

class NetImage extends ImageProvider<NetImage> {
  const NetImage(this.url, {this.headers = const {}});
  final String url;
  final Map<String, String> headers;

  @override
  Future<NetImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(NetImage key, ImageDecoderCallback decode) {
    final chunks = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(
      codec: _load(key, decode, chunks),
      chunkEvents: chunks.stream,
      scale: 1.0,
      debugLabel: url,
    );
  }

  Future<ui.Codec> _load(NetImage key, ImageDecoderCallback decode, StreamController<ImageChunkEvent> chunks) async {
    try {
      final bytes = await imageFetcher.get(key.url, key.headers, (got, total) {
        if (!chunks.isClosed) {
          chunks.add(ImageChunkEvent(cumulativeBytesLoaded: got, expectedTotalBytes: total));
        }
      });
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        return await decode(buffer);
      } catch (_) {
        // A broken file in the cache: drop it so the next try downloads again.
        await imageFetcher.forget(key.url);
        rethrow;
      }
    } catch (e) {
      // Let a later attempt (scrolling back, tapping retry) try again.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    } finally {
      await chunks.close();
    }
  }

  @override
  bool operator ==(Object other) => other is NetImage && other.url == url;

  @override
  int get hashCode => url.hashCode;

  @override
  String toString() => 'NetImage($url)';
}

/// A cover, decoded at a small size so long grids stay light.
ImageProvider coverImage(String url, Map<String, String> headers) =>
    ResizeImage(NetImage(url, headers: headers), width: 360, allowUpscaling: false);

final ImageFetcher imageFetcher = ImageFetcher();

class ImageFetcher {
  static const int maxParallel = 8;
  static const int maxPerHost = 4;
  static const int cacheLimitBytes = 600 * 1024 * 1024;

  final Map<String, Future<Uint8List>> _inFlight = {};
  final Queue<Completer<void>> _waiting = Queue();
  final Map<String, int> _perHost = {};
  int _running = 0;
  Directory? _dir;
  bool _pruned = false;

  Future<Directory> _cacheDir() async {
    final have = _dir;
    if (have != null) return have;
    final d = Directory('${Directory.systemTemp.path}/spellbook_images');
    if (!d.existsSync()) d.createSync(recursive: true);
    _dir = d;
    if (!_pruned) {
      _pruned = true;
      unawaited(_prune(d));
    }
    return d;
  }

  /// Finds a page saved for offline reading (set up by Downloads).
  static File? Function(String url)? pinned;

  static String fileName(String url) => _name(url);

  static String _name(String url) {
    // FNV-1a, 64-bit, as hex: stable file names without a crypto package.
    var h = 0xcbf29ce484222325;
    for (final c in url.codeUnits) {
      h ^= c;
      h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return (h >>> 32).toRadixString(16).padLeft(8, '0') + (h & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
  }

  Future<void> forget(String url) async {
    final f = File('${(await _cacheDir()).path}/${_name(url)}');
    if (f.existsSync()) f.deleteSync();
  }

  /// Removes the least recently used files once the cache is over its limit.
  Future<void> _prune(Directory d) async {
    try {
      final files = d.listSync().whereType<File>().toList();
      var total = 0;
      final stats = <File, FileStat>{};
      for (final f in files) {
        final s = f.statSync();
        stats[f] = s;
        total += s.size;
      }
      if (total <= cacheLimitBytes) return;
      files.sort((a, b) => stats[a]!.accessed.compareTo(stats[b]!.accessed));
      for (final f in files) {
        if (total <= cacheLimitBytes * 0.8) break;
        total -= stats[f]!.size;
        try {
          f.deleteSync();
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> clearCache() async {
    final d = await _cacheDir();
    try {
      d.deleteSync(recursive: true);
    } catch (_) {}
    d.createSync(recursive: true);
  }

  Future<Uint8List> get(String url, Map<String, String> headers, void Function(int got, int? total) progress) {
    // (A block body: returning the removed Future from whenComplete would
    // make the download wait for itself.)
    return _inFlight[url] ??= _get(url, headers, progress).whenComplete(() {
      _inFlight.remove(url);
    });
  }

  Future<Uint8List> _get(String url, Map<String, String> headers, void Function(int, int?) progress) async {
    final saved = pinned?.call(url);
    if (saved != null && saved.existsSync()) {
      final bytes = await saved.readAsBytes();
      if (bytes.isNotEmpty) return bytes;
    }
    final file = File('${(await _cacheDir()).path}/${_name(url)}');
    if (!file.existsSync() && isHitomiCoverRef(url)) {
      // Hitomi covers are looked up the first time they're shown.
      final real = await hitomiResolveCover(url);
      final bytes = await _get(real, {'Referer': 'https://hitomi.la/', ...headers}, progress);
      unawaited(file.writeAsBytes(bytes, flush: false).then((_) {}, onError: (_) {}));
      return bytes;
    }
    if (file.existsSync()) {
      final bytes = await file.readAsBytes();
      if (bytes.isNotEmpty) return bytes;
    }
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) await Future<void>.delayed(Duration(milliseconds: 800 * attempt * attempt));
      try {
        final bytes = await _download(url, headers, progress);
        unawaited(file.writeAsBytes(bytes, flush: false).then((_) {}, onError: (_) {}));
        return bytes;
      } on HttpStatusException catch (e) {
        lastError = e;
        // Missing or forbidden: retrying won't help.
        if (e.status == 404 || e.status == 403 || e.status == 410) break;
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? Exception('Image failed to load');
  }

  Future<void> _slot(String host) async {
    while (_running >= maxParallel || (_perHost[host] ?? 0) >= maxPerHost) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
    _running++;
    _perHost[host] = (_perHost[host] ?? 0) + 1;
  }

  void _release(String host) {
    _running--;
    _perHost[host] = (_perHost[host] ?? 1) - 1;
    // Wake everyone waiting; each re-checks its own host's limit.
    while (_waiting.isNotEmpty) {
      _waiting.removeFirst().complete();
    }
  }

  /// Fetches from the network every time (no cache), for saving pages.
  Future<Uint8List> fetchFresh(String url, Map<String, String> headers) => _download(url, headers, (_, __) {});

  Future<Uint8List> _download(String url, Map<String, String> headers, void Function(int, int?) progress) async {
    final uri = Uri.parse(url);
    await _slot(uri.host);
    try {
      final req = http.Request('GET', uri)
        ..headers.addAll({'User-Agent': browserUserAgent, 'Accept': 'image/*,*/*;q=0.8', ...headers});
      final res = await httpClient.send(req).timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        await res.stream.drain<void>();
        throw HttpStatusException(res.statusCode, url);
      }
      final type = res.headers['content-type'] ?? '';
      final total = res.contentLength;
      final out = BytesBuilder(copy: false);
      var got = 0;
      // A stalled transfer counts as failed after 20 s without data.
      await for (final chunk in res.stream.timeout(const Duration(seconds: 20))) {
        out.add(chunk);
        got += chunk.length;
        progress(got, total);
      }
      final bytes = out.takeBytes();
      if (bytes.isEmpty || type.startsWith('text/html')) {
        throw HttpStatusException(type.startsWith('text/html') ? 403 : 204, url);
      }
      return bytes;
    } finally {
      _release(uri.host);
    }
  }
}
