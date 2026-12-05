import 'dart:async';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'net.dart';
import 'screens/site_browser.dart' show adBlockers;

/// A hidden built-in browser that passes Cloudflare-style checks the way a
/// real browser does, and makes requests from inside the site's page.
/// Sites that block the app's direct requests (HTTP 403 "Just a moment…")
/// are switched to it automatically. When a check needs a tap, the app
/// shows the site in a visible browser page instead (see site_browser.dart).
final BrowserBridge browser = BrowserBridge();

bool looksLikeChallenge(String title) {
  final t = title.toLowerCase();
  return t.contains('just a moment') ||
      t.contains('attention required') ||
      t.contains('checking your browser') ||
      t.contains('verify you are human') ||
      t.contains('one more step') ||
      t.contains('security check');
}

/// Registrable domain used to share cookies across a site's hosts
/// (members.luscious.net and cdn.luscious.net → luscious.net).
String cookieDomain(String host) {
  final parts = host.toLowerCase().split('.');
  return parts.length <= 2 ? host.toLowerCase() : parts.sublist(parts.length - 2).join('.');
}

class _Tab {
  _Tab(this.origin);
  final String origin;
  HeadlessInAppWebView? view;
  InAppWebViewController? controller;
}

class BrowserBridge {
  final Map<String, _Tab> _tabs = {};
  final Map<String, Future<_Tab>> _opening = {};
  final Map<String, String> _cookies = {};

  /// Connects the network layer to this browser.
  void install() {
    browserFetchHook = fetchViaBrowser;
    cookieHeaderHook = cookieHeaderFor;
  }

  String? cookieHeaderFor(String host) => _cookies[cookieDomain(host)];

  /// Copies the browser's cookies for [url]'s site so plain requests (and
  /// image loading) can use them too.
  Future<void> refreshCookies(String url) async {
    try {
      final uri = Uri.parse(url);
      final list = await CookieManager.instance().getCookies(url: WebUri(url));
      if (list.isEmpty) return;
      _cookies[cookieDomain(uri.host)] =
          list.map((c) => '${c.name}=${c.value}').join('; ');
    } catch (_) {}
  }

  Future<_Tab> _tab(String origin) {
    final open = _tabs[origin];
    if (open != null && open.controller != null) return Future.value(open);
    return _opening.putIfAbsent(origin, () async {
      try {
        return await _open(origin);
      } finally {
        _opening.remove(origin);
      }
    });
  }

  Future<_Tab> _open(String origin) async {
    final tab = _Tab(origin);
    final loaded = Completer<void>();
    tab.view = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri('$origin/')),
      initialSettings: InAppWebViewSettings(
        userAgent: browserUserAgent,
        javaScriptEnabled: true,
        javaScriptCanOpenWindowsAutomatically: false,
        contentBlockers: adBlockers,
      ),
      onWebViewCreated: (c) => tab.controller = c,
      onLoadStop: (c, url) {
        if (!loaded.isCompleted) loaded.complete();
      },
      onReceivedError: (c, request, error) {
        if ((request.isForMainFrame ?? false) && !loaded.isCompleted) loaded.complete();
      },
    );
    await tab.view!.run();
    await loaded.future.timeout(const Duration(seconds: 30), onTimeout: () {});
    tab.controller ??= tab.view!.webViewController;

    // Cloudflare's automatic check usually finishes within a few seconds.
    for (var i = 0; i < 20; i++) {
      final title = await tab.controller?.getTitle() ?? '';
      if (title.isNotEmpty && !looksLikeChallenge(title)) {
        _tabs[origin] = tab;
        await refreshCookies('$origin/');
        return tab;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    await tab.view?.dispose();
    throw CloudflareException(origin);
  }

  /// Makes a request from inside the site's own page.
  Future<Fetched> fetchViaBrowser(
    String url, {
    String method = 'GET',
    String? body,
    Map<String, String>? headers,
  }) async {
    final uri = Uri.parse(url);
    final origin = '${uri.scheme}://${uri.authority}';
    final tab = await _tab(origin);
    final c = tab.controller;
    if (c == null) throw SiteException('The built-in browser could not start.');
    final safeHeaders = <String, String>{
      for (final e in (headers ?? const <String, String>{}).entries)
        if (!const {'cookie', 'referer', 'user-agent'}.contains(e.key.toLowerCase())) e.key: e.value,
    };
    final res = await c.callAsyncJavaScript(
      functionBody: '''
        const r = await fetch(url, {method: method, headers: headers, body: body, credentials: 'include'});
        const text = await r.text();
        return JSON.stringify({status: r.status, url: r.url, text: text});
      ''',
      arguments: {'url': url, 'method': method, 'headers': safeHeaders, 'body': body},
    );
    if (res == null || res.error != null) {
      await close(origin);
      throw SiteException('Built-in browser request failed: ${res?.error ?? 'no answer'}');
    }
    final raw = res.value;
    final data = jsonDecode(raw is String ? raw : jsonEncode(raw)) as Map<String, dynamic>;
    final status = (data['status'] as num?)?.toInt() ?? 0;
    final text = data['text'] as String? ?? '';
    if ((status == 403 || status == 503) && isChallengeBody(text)) {
      await close(origin);
      throw CloudflareException(origin);
    }
    if (status != 200) throw HttpStatusException(status, text);
    return Fetched(data['url'] as String? ?? url, text);
  }

  Future<void> close(String origin) async {
    final t = _tabs.remove(origin);
    try {
      await t?.view?.dispose();
    } catch (_) {}
  }
}
