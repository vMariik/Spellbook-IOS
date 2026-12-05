import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../browser.dart';
import '../net.dart';

/// Opens [origin] so the person can pass the site's browser check.
/// Returns true once the site loads normally.
Future<bool> verifySite(BuildContext context, String origin) async {
  final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
    builder: (_) => SiteBrowserPage(url: origin.endsWith('/') ? origin : '$origin/', verify: true),
  ));
  return ok ?? false;
}

/// Shows a comic on its own website.
Future<void> openOnSite(BuildContext context, String url) {
  return Navigator.of(context).push<void>(MaterialPageRoute(
    builder: (_) => SiteBrowserPage(url: url),
  ));
}

/// A visible built-in browser page. In [verify] mode it closes by itself
/// as soon as the browser check is passed.
class SiteBrowserPage extends StatefulWidget {
  const SiteBrowserPage({super.key, required this.url, this.verify = false});
  final String url;
  final bool verify;

  @override
  State<SiteBrowserPage> createState() => _SiteBrowserPageState();
}

class _SiteBrowserPageState extends State<SiteBrowserPage> {
  InAppWebViewController? _c;
  String _title = '';
  double _progress = 0;
  bool _finished = false;
  bool _sawChallenge = false;

  Future<void> _onTitle(String title) async {
    if (!mounted) return;
    setState(() => _title = title);
    if (looksLikeChallenge(title)) {
      _sawChallenge = true;
      return;
    }
    if (widget.verify && title.isNotEmpty) {
      // Give the site a moment to store its cookies.
      await Future<void>.delayed(Duration(milliseconds: _sawChallenge ? 1500 : 600));
      await _finish();
    }
  }

  Future<void> _finish() async {
    if (_finished) return;
    _finished = true;
    final uri = Uri.parse(widget.url);
    await browser.refreshCookies(widget.url);
    await browser.close('${uri.scheme}://${uri.authority}');
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final host = Uri.tryParse(widget.url)?.host ?? '';
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.verify ? 'Verify you\'re human' : (_title.isEmpty ? host : _title),
                maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(host, style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Reload',
            icon: const Icon(Icons.refresh),
            onPressed: () => _c?.reload(),
          ),
          if (widget.verify)
            TextButton(onPressed: _finish, child: const Text('Done'))
          else
            IconButton(
              tooltip: 'Back',
              icon: const Icon(Icons.arrow_back_ios_new, size: 18),
              onPressed: () async {
                if (await _c?.canGoBack() ?? false) {
                  await _c?.goBack();
                }
              },
            ),
        ],
      ),
      body: Column(
        children: [
          if (_progress < 1) LinearProgressIndicator(value: _progress),
          if (widget.verify)
            Container(
              width: double.infinity,
              color: Theme.of(context).colorScheme.secondaryContainer,
              padding: const EdgeInsets.all(12),
              child: const Text(
                'The site is checking that you\'re a real browser. If it shows a box, tap it. '
                'This page closes by itself when the check is done.',
              ),
            ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(widget.url)),
              initialSettings: InAppWebViewSettings(
                userAgent: browserUserAgent,
                javaScriptEnabled: true,
                useHybridComposition: true,
              ),
              onWebViewCreated: (c) => _c = c,
              onProgressChanged: (c, p) {
                if (mounted) setState(() => _progress = p / 100);
              },
              onTitleChanged: (c, t) => _onTitle(t ?? ''),
              onLoadStop: (c, url) async {
                final t = await c.getTitle();
                await _onTitle(t ?? '');
              },
            ),
          ),
        ],
      ),
    );
  }
}
