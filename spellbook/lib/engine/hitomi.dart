import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models.dart';
import '../net.dart';
import 'engine.dart';

/// Hitomi (hitomi.la), the catalog Violet is built on.
///
/// * Gallery data: ltn.gold-usergeneratedcontent.net/galleries/{id}.js
///   (`var galleryinfo = {...}`), with every tag and the page files.
/// * Newest galleries: index-all.nozomi, a list of big-endian 32-bit ids,
///   read 100 at a time with an HTTP Range request.
/// * Page images: addresses built from each file's hash with the rules in
///   the site's gg.js, which changes often, so it's re-read every few minutes.
class HitomiEngine extends SiteEngine {
  HitomiEngine(super.source);

  static const String domain = 'gold-usergeneratedcontent.net';
  static const String ltn = 'https://ltn.$domain';

  @override
  String get base => 'https://hitomi.la/';

  @override
  bool get needsDetail => false;

  @override
  bool get canWebSearch => false;

  @override
  int get maxListPages => 1000000;

  @override
  Map<String, String> get imageHeaders => {'Referer': 'https://hitomi.la/'};

  @override
  Future<ListResult> listPage(String? url, int page) async {
    const per = 100;
    final ids = await hitomiIds('$ltn/index-all.nozomi', (page - 1) * per, per);
    if (ids.isEmpty) return const ListResult([], null);
    final items = <Article>[];
    // A few at a time: each gallery is a small file.
    for (var i = 0; i < ids.length; i += 10) {
      final chunk = ids.sublist(i, i + 10 > ids.length ? ids.length : i + 10);
      final infos = await Future.wait(chunk.map((id) => hitomiGallery(id).then<Map?>((v) => v, onError: (_) => null)));
      for (final g in infos) {
        if (g != null) items.add(hitomiArticle(g, source.id));
      }
    }
    return ListResult(items, ids.length < per ? null : 'page:${page + 1}');
  }

  @override
  Future<Detail> detail(Article a) async {
    final g = await hitomiGallery(hitomiIdOf(a.url));
    final files = (g['files'] as List?) ?? const [];
    return Detail(
      tags: hitomiArticle(g, source.id).tags,
      chapters: [Chapter(id: a.url, title: 'Read')],
      pageCount: files.length,
    );
  }

  @override
  Future<List<PageRef>> pages(Chapter c) async {
    final g = await hitomiGallery(hitomiIdOf(c.id));
    final rules = await HitomiRules.current();
    final out = [
      for (final f in (g['files'] as List?) ?? const []) PageRef(rules.imageUrl(f as Map)),
    ];
    if (out.isEmpty) throw SiteException('No pages found in this gallery.');
    return out;
  }

  @override
  Future<ListResult> webSearch(String query, String? url) async => const ListResult([], null);
}

// ---------------------------------------------------------------------------

int hitomiIdOf(String url) => int.tryParse(RegExp(r'(\d+)(?:\.html|\.js)?(?:[#?].*)?$').firstMatch(url)?.group(1) ?? '') ?? 0;

/// A placeholder cover address; the image loader turns it into the real
/// thumbnail (see [hitomiResolveCover]) the first time it's shown.
String hitomiCoverRef(int id) => '${HitomiEngine.ltn}/galleries/$id.js#cover';

bool isHitomiCoverRef(String url) => url.startsWith('${HitomiEngine.ltn}/galleries/') && url.endsWith('#cover');

/// The real thumbnail address for a placeholder cover.
Future<String> hitomiResolveCover(String ref) async {
  final g = await hitomiGallery(hitomiIdOf(ref.replaceAll('#cover', '')));
  final files = (g['files'] as List?) ?? const [];
  if (files.isEmpty) throw SiteException('No cover');
  final rules = await HitomiRules.current();
  return rules.thumbUrl(files.first as Map);
}

final Map<int, Map<String, dynamic>> _galleries = {};

Future<Map<String, dynamic>> hitomiGallery(int id) async {
  final have = _galleries[id];
  if (have != null) return have;
  final res = await httpClient.get(Uri.parse('${HitomiEngine.ltn}/galleries/$id.js'),
      headers: {'User-Agent': browserUserAgent, 'Referer': 'https://hitomi.la/'}).timeout(requestTimeout);
  if (res.statusCode != 200) throw HttpStatusException(res.statusCode, 'hitomi gallery $id');
  final body = utf8.decode(res.bodyBytes, allowMalformed: true);
  final start = body.indexOf('{');
  if (start < 0) throw SiteException('Hitomi changed its gallery format.');
  final g = jsonDecode(body.substring(start)) as Map<String, dynamic>;
  if (_galleries.length > 300) _galleries.clear();
  _galleries[id] = g;
  return g;
}

/// [count] gallery ids starting at [offset] from a .nozomi list.
Future<List<int>> hitomiIds(String nozomi, int offset, int count) async {
  final req = http.Request('GET', Uri.parse(nozomi))
    ..headers.addAll({
      'User-Agent': browserUserAgent,
      'Referer': 'https://hitomi.la/',
      'Range': 'bytes=${offset * 4}-${(offset + count) * 4 - 1}',
    });
  final res = await httpClient.send(req).timeout(requestTimeout);
  if (res.statusCode == 416) return const [];
  if (res.statusCode != 200 && res.statusCode != 206) throw HttpStatusException(res.statusCode, nozomi);
  final bytes = await res.stream.toBytes();
  final view = ByteData.sublistView(bytes);
  return [for (var i = 0; i + 4 <= bytes.length; i += 4) view.getInt32(i, Endian.big)];
}

String _unescape(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'");

/// A gallery's catalog entry.
Article hitomiArticle(Map g, String sourceId) {
  final id = (g['id'] is num) ? (g['id'] as num).toInt() : int.parse('${g['id']}');
  List<String> names(String key, String field) => [
        for (final x in (g[key] as List?) ?? const [])
          if ((x as Map)[field] != null) x[field].toString(),
      ];
  final tags = <Tag>[
    if (g['type'] != null) Tag('type', g['type'].toString()),
    for (final a in names('artists', 'artist')) Tag('artist', a),
    for (final a in names('groups', 'group')) Tag('group', a),
    for (final a in names('parodys', 'parody')) Tag('series', a),
    for (final a in names('characters', 'character')) Tag('character', a),
    for (final t in (g['tags'] as List?) ?? const [])
      Tag(
        '${(t as Map)['female']}' == '1'
            ? 'female'
            : '${t['male']}' == '1'
                ? 'male'
                : 'tag',
        t['tag'].toString(),
      ),
    // Hitomi lists no language for "textless" editions (speech bubbles
    // left empty); they're tagged so they don't count as any language.
    Tag('language', g['language'] != null && '${g['language']}'.isNotEmpty ? g['language'].toString() : 'textless'),
  ];
  return Article(
    sourceId: sourceId,
    url: 'https://hitomi.la/galleries/$id.html',
    title: _unescape((g['title'] ?? g['japanese_title'] ?? '#$id').toString()),
    cover: hitomiCoverRef(id),
    tags: tags,
  );
}

/// The rules from gg.js for turning a file hash into an image address.
class HitomiRules {
  HitomiRules(this.defaultValue, this.cases, this.caseValue, this.b);
  final int defaultValue;
  final Set<int> cases;
  final int caseValue;
  final String b;

  static HitomiRules? _current;
  static DateTime _read = DateTime(2000);

  static Future<HitomiRules> current() async {
    final have = _current;
    if (have != null && DateTime.now().difference(_read).inMinutes < 10) return have;
    final res = await httpClient.get(Uri.parse('${HitomiEngine.ltn}/gg.js'),
        headers: {'User-Agent': browserUserAgent, 'Referer': 'https://hitomi.la/'}).timeout(requestTimeout);
    if (res.statusCode != 200) {
      if (have != null) return have;
      throw HttpStatusException(res.statusCode, 'hitomi gg.js');
    }
    _current = parse(res.body);
    _read = DateTime.now();
    return _current!;
  }

  static HitomiRules parse(String js) {
    final def = int.tryParse(RegExp(r'var o = (\d)').firstMatch(js)?.group(1) ?? '') ?? 0;
    final caseValue = int.tryParse(RegExp(r'o = (\d); break;').firstMatch(js)?.group(1) ?? '') ?? (def == 0 ? 1 : 0);
    final cases = {for (final m in RegExp(r'case (\d+):').allMatches(js)) int.parse(m.group(1)!)};
    final b = RegExp(r'''b: ['"](\d+/?)['"]''').firstMatch(js)?.group(1) ?? '';
    return HitomiRules(def, cases, caseValue, b.endsWith('/') || b.isEmpty ? b : '$b/');
  }

  int m(int g) => cases.contains(g) ? caseValue : defaultValue;

  /// The number from a hash's last three hex digits (the 3rd-last pair
  /// comes after the last digit).
  static int g(String hash) => int.parse(hash.substring(hash.length - 1) + hash.substring(hash.length - 3, hash.length - 1), radix: 16);

  String imageUrl(Map file) {
    final hash = file['hash'].toString();
    final avif = '${file['haswebp']}' == '0' && '${file['hasavif']}' == '1';
    final ext = avif ? 'avif' : 'webp';
    final sub = '${avif ? 'a' : 'w'}${1 + m(g(hash))}';
    return 'https://$sub.${HitomiEngine.domain}/$b${g(hash)}/$hash.$ext';
  }

  String thumbUrl(Map file) {
    final hash = file['hash'].toString();
    final path = '${hash.substring(hash.length - 1)}/${hash.substring(hash.length - 3, hash.length - 1)}/$hash';
    final sub = '${String.fromCharCode(97 + m(g(hash)))}tn';
    return 'https://$sub.${HitomiEngine.domain}/webpbigtn/$path.webp';
  }
}
