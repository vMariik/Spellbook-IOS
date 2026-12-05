import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

final http.Client httpClient = http.Client();

const Duration requestTimeout = Duration(seconds: 30);

const String browserUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

class SiteException implements Exception {
  SiteException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The site answered with a browser check (Cloudflare's "Just a moment…")
/// that even the hidden built-in browser couldn't pass on its own. The
/// person has to open [origin] once in the visible browser (Verify).
class CloudflareException extends SiteException {
  CloudflareException(this.origin)
      : super('This site needs a quick browser check. Tap "Verify", complete it, and come back.');
  final String origin;
}

class _Challenge implements Exception {}

/// A non-200 answer, keeping the body (APIs explain errors there).
class HttpStatusException extends SiteException {
  HttpStatusException(this.status, this.body) : super('The site returned HTTP $status.');
  final int status;
  final String body;
}

bool isChallengeBody(String body) {
  final b = body.length > 20000 ? body.substring(0, 20000).toLowerCase() : body.toLowerCase();
  return b.contains('just a moment') ||
      b.contains('cf-chl') ||
      b.contains('challenge-platform') ||
      b.contains('cf_chl_opt') ||
      b.contains('attention required') ||
      b.contains('checking your browser');
}

typedef BrowserFetch = Future<Fetched> Function(
  String url, {
  String method,
  String? body,
  Map<String, String>? headers,
});

/// Set by the built-in browser (browser.dart) when the app starts.
BrowserFetch? browserFetchHook;
String? Function(String host)? cookieHeaderHook;

/// Hosts whose requests go through the built-in browser.
final Set<String> browserHosts = {};

String _origin(String url) {
  final u = Uri.parse(url);
  return '${u.scheme}://${u.authority}';
}

/// A downloaded page and the address it ended up at after redirects.
class Fetched {
  const Fetched(this.url, this.body);
  final String url;
  final String body;

  Document get doc => html_parser.parse(body);
}

Map<String, String> _headers(String? referer, String host, Map<String, String>? extra) {
  final h = <String, String>{
    'User-Agent': browserUserAgent,
    'Accept': 'text/html,application/xhtml+xml,application/json,*/*;q=0.8',
    'Accept-Language': 'en-US,en;q=0.9',
    if (referer != null && referer.isNotEmpty) 'Referer': referer,
    ...?extra,
  };
  final jar = cookieHeaderHook?.call(host);
  if (jar != null && jar.isNotEmpty) {
    final own = h['Cookie'];
    h['Cookie'] = own == null || own.isEmpty ? jar : '$own; $jar';
  }
  return h;
}

void _checkStatus(int code, String url) {
  if (code == 200) return;
  if (code == 403 || code == 503) {
    throw SiteException(
        'The site blocked the request (HTTP $code). It probably uses bot protection such as Cloudflare.');
  }
  if (code == 404) throw SiteException('Page not found (404): $url');
  if (code == 429) {
    throw SiteException('The site is limiting requests (HTTP 429). It will be retried later.');
  }
  throw SiteException('The site returned HTTP $code.');
}

/// GET that follows redirects itself so the final address is known.
/// Sites that answer with a browser check are retried, and from then on
/// loaded, through the built-in browser.
Future<Fetched> fetch(String url, {String? referer, Map<String, String>? headers}) async {
  final host = Uri.tryParse(url)?.host ?? '';
  final viaBrowser = browserFetchHook;
  if (viaBrowser != null && browserHosts.contains(host)) {
    return viaBrowser(url, headers: headers).timeout(const Duration(seconds: 90));
  }
  try {
    return await _fetch(url, referer, headers).timeout(requestTimeout);
  } on _Challenge {
    if (viaBrowser == null) throw CloudflareException(_origin(url));
    browserHosts.add(host);
    return viaBrowser(url, headers: headers).timeout(const Duration(seconds: 90));
  }
}

/// POST of a JSON body; returns the response text. Same browser fallback.
Future<String> postJson(String url, Object body, {String? referer}) async {
  final host = Uri.tryParse(url)?.host ?? '';
  final viaBrowser = browserFetchHook;
  final encoded = jsonEncode(body);
  const jsonHeaders = {'Content-Type': 'application/json', 'Accept': 'application/json'};
  Future<String> browserPost() async => (await viaBrowser!(url,
          method: 'POST', body: encoded, headers: jsonHeaders)
      .timeout(const Duration(seconds: 90)))
      .body;
  if (viaBrowser != null && browserHosts.contains(host)) return browserPost();
  final res = await httpClient
      .post(Uri.parse(url),
          headers: _headers(referer, host, jsonHeaders), body: encoded)
      .timeout(requestTimeout);
  final text = utf8.decode(res.bodyBytes, allowMalformed: true);
  if ((res.statusCode == 403 || res.statusCode == 503) &&
      (res.headers['cf-mitigated'] == 'challenge' || isChallengeBody(text))) {
    if (viaBrowser == null) throw CloudflareException(_origin(url));
    browserHosts.add(host);
    return browserPost();
  }
  if (res.statusCode != 200) throw HttpStatusException(res.statusCode, text);
  return text;
}

Future<Fetched> _fetch(String url, String? referer, Map<String, String>? extra) async {
  final parsed = Uri.tryParse(url);
  if (parsed == null || !parsed.hasScheme) {
    throw SiteException('Not a valid web address: $url');
  }
  Uri uri = parsed;
  for (var i = 0; i < 8; i++) {
    final req = http.Request('GET', uri)
      ..followRedirects = false
      ..headers.addAll(_headers(referer, uri.host, extra));
    final streamed = await httpClient.send(req);
    final code = streamed.statusCode;
    if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
      final loc = streamed.headers['location'];
      await streamed.stream.drain<void>();
      if (loc == null) throw SiteException('Broken redirect at $uri');
      uri = uri.resolve(loc);
      continue;
    }
    final res = await http.Response.fromStream(streamed);
    final text = utf8.decode(res.bodyBytes, allowMalformed: true);
    if ((res.statusCode == 403 || res.statusCode == 503) &&
        (res.headers['cf-mitigated'] == 'challenge' || isChallengeBody(text))) {
      throw _Challenge();
    }
    _checkStatus(res.statusCode, uri.toString());
    return Fetched(uri.toString(), text);
  }
  throw SiteException('Too many redirects.');
}

Future<String> postForm(String url, Map<String, String> body, {String? referer}) async {
  final res = await httpClient
      .post(Uri.parse(url),
          headers: _headers(referer, Uri.parse(url).host, const {'X-Requested-With': 'XMLHttpRequest'}),
          body: body)
      .timeout(requestTimeout);
  _checkStatus(res.statusCode, url);
  return utf8.decode(res.bodyBytes, allowMalformed: true);
}

Future<Map<String, dynamic>> fetchJson(String url, {Map<String, String>? headers}) async {
  final body = await fetchJsonAny(url, headers: headers);
  if (body is! Map<String, dynamic>) throw SiteException('Unexpected response.');
  return body;
}

/// A JSON response of any shape (object or list).
Future<dynamic> fetchJsonAny(String url, {Map<String, String>? headers}) async {
  final res = await httpClient
      .get(Uri.parse(url), headers: headers ?? const {'User-Agent': 'Spellbook/2.2'})
      .timeout(requestTimeout);
  _checkStatus(res.statusCode, url);
  return jsonDecode(utf8.decode(res.bodyBytes));
}

/// Turns an exception into a sentence a person can act on.
String friendlyError(Object e) {
  if (e is SiteException) return e.message;
  if (e is TimeoutException) return 'The site took too long to respond.';
  if (e is SocketException) {
    return "Couldn't connect. Check your internet connection or the address.";
  }
  if (e is HandshakeException) return 'Secure connection to the site failed.';
  if (e is http.ClientException) return 'Network error: ${e.message}';
  if (e is FormatException) return 'Unexpected response from the site.';
  return e.toString();
}
