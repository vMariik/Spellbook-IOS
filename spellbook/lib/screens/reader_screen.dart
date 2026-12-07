import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/engine.dart';
import '../models.dart';
import '../net.dart';
import '../net_image.dart';
import '../store.dart';
import '../translate.dart';
import '../widgets.dart';
import 'site_browser.dart';

/// Full-screen viewer. No page bar: tap the middle of the screen to show a
/// small top bar, tap the sides (book view) to turn pages.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.article,
    required this.chapters,
    required this.index,
    this.initialPage = 0,
    this.languages = const [],
  });

  /// The comic's language tags (for translation).
  final List<String> languages;

  final Article article;
  final List<Chapter> chapters; // oldest first
  final int index;
  final int initialPage;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  late int _index;
  SiteEngine? _engine;
  List<PageRef>? _pages;
  String? _error;
  String? _verifyOrigin;
  int _current = 0;
  bool _showBar = false;

  PageController _pageCtl = PageController();
  final List<PageController> _oldCtls = [];
  final ScrollController _scrollCtl = ScrollController(keepScrollOffset: false);
  final Map<String, Future<String>> _resolved = {};

  Chapter get _chapter => widget.chapters[_index];

  bool get _translating => store.translate && !isEnglish(widget.languages);
  String? get _hint => translationHint(widget.languages);
  bool get _scrollView => store.viewer != 'book';

  @override
  void initState() {
    super.initState();
    _index = widget.index;
    final s = store.sourceById(widget.article.sourceId);
    if (s != null) _engine = createEngine(s);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _scrollCtl.addListener(_onScroll);
    _loadChapter(widget.initialPage);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _pageCtl.dispose();
    for (final c in _oldCtls) {
      c.dispose();
    }
    _scrollCtl.dispose();
    super.dispose();
  }

  Map<String, String> get _headers => _engine?.imageHeaders ?? const {};

  Future<String> _urlOf(PageRef p) {
    if (!p.isHtml) return Future.value(p.url);
    return _resolved.putIfAbsent(p.url, () => _engine!.resolvePage(p));
  }

  void _newPageController(int page) {
    _oldCtls.add(_pageCtl);
    _pageCtl = PageController(initialPage: page);
  }

  Future<void> _loadChapter(int startPage) async {
    final engine = _engine;
    setState(() {
      _pages = null;
      _error = null;
      _verifyOrigin = null;
      _current = 0;
    });
    if (engine == null) {
      setState(() => _error = 'The site for this comic has been removed.');
      return;
    }
    final chapter = _chapter;
    store.markRead(widget.article, chapter);
    store.recordProgress(widget.article, chapter, startPage, notify: false);
    try {
      final pages = await engine.pages(chapter);
      if (!mounted || chapter.id != _chapter.id) return;
      if (pages.isEmpty) throw SiteException('No pages found in this chapter.');
      final start = math.max(0, math.min(startPage, pages.length - 1));
      _newPageController(start);
      setState(() {
        _pages = pages;
        _current = start;
      });
      if (_scrollView && start > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _jumpScrollTo(start));
      }
      _precache(start);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = friendlyError(e);
          _verifyOrigin = e is CloudflareException ? e.origin : null;
        });
      }
    }
  }

  Future<void> _verify() async {
    final origin = _verifyOrigin;
    if (origin == null) return;
    if (await verifySite(context, origin)) _loadChapter(_current);
  }

  /// Rough jump in scroll view (pages have different heights).
  void _jumpScrollTo(int page) {
    final pages = _pages;
    if (pages == null || !_scrollCtl.hasClients || pages.length < 2) return;
    final max = _scrollCtl.position.maxScrollExtent;
    _scrollCtl.jumpTo(max * page / (pages.length - 1));
  }

  void _precache(int i) {
    final pages = _pages;
    if (pages == null) return;
    for (var k = i + 1; k <= i + 3 && k < pages.length; k++) {
      _urlOf(pages[k]).then((url) {
        if (mounted) {
          precacheImage(NetImage(url, headers: _headers), context, onError: (_, __) {});
        }
      }).catchError((Object _) {});
    }
  }

  void _onPageChanged(int i) {
    final pages = _pages;
    if (pages == null || i >= pages.length) return;
    if (store.showPageNumber || store.showSlider) {
      setState(() => _current = i);
    } else {
      _current = i;
    }
    store.recordProgress(widget.article, _chapter, i, notify: false);
    _precache(i);
  }

  void _onScroll() {
    final pages = _pages;
    if (pages == null || !_scrollCtl.hasClients) return;
    final max = _scrollCtl.position.maxScrollExtent;
    if (max <= 0) return;
    final i = ((_scrollCtl.offset / max) * (pages.length - 1)).round();
    final page = math.max(0, math.min(i, pages.length - 1));
    if (page != _current) {
      if (store.showPageNumber) {
        setState(() => _current = page);
      } else {
        _current = page;
      }
      store.recordProgress(widget.article, _chapter, page, notify: false);
      _precache(page);
    }
  }

  void _goChapter(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= widget.chapters.length) {
      showSnack(context, delta > 0 ? 'This is the last chapter.' : 'This is the first chapter.');
      return;
    }
    setState(() => _index = next);
    _loadChapter(0);
  }

  void _turn(bool forward) {
    if (!_pageCtl.hasClients) return;
    final page = (_pageCtl.page ?? _current.toDouble()).round() + (forward ? 1 : -1);
    if (page < 0) return;
    if (!store.pageAnimation) {
      _pageCtl.jumpToPage(page);
      return;
    }
    const d = Duration(milliseconds: 200);
    if (forward) {
      _pageCtl.nextPage(duration: d, curve: Curves.easeOut);
    } else {
      _pageCtl.previousPage(duration: d, curve: Curves.easeOut);
    }
  }

  void _onTapUp(TapUpDetails details) {
    final w = MediaQuery.of(context).size.width;
    final x = details.globalPosition.dx;
    if (store.tapZones && !_scrollView && _pages != null && (x < w * 0.3 || x > w * 0.7)) {
      final left = x < w * 0.3;
      _turn(left == store.rtl); // left goes back, unless reading right to left
      return;
    }
    setState(() => _showBar = !_showBar);
  }

  void _switchViewer(String v) {
    if (store.viewer == v) return;
    store.setViewer(v);
    _newPageController(_current);
    final page = _current;
    setState(() {});
    if (v == 'scroll') {
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpScrollTo(page));
    }
  }

  void _onMenu(String v) {
    if (v == 'scroll' || v == 'book') {
      _switchViewer(v);
    } else if (v == 'rtl') {
      store.setRtl(!store.rtl);
      setState(() {});
    } else if (v == 'translate') {
      store.setBool('translate', !store.translate);
      setState(() {});
      if (store.translate && isEnglish(widget.languages)) {
        showSnack(context, 'This comic is already in English.');
      }
    } else if (v == 'prev') {
      _goChapter(-1);
    } else if (v == 'next') {
      _goChapter(1);
    }
  }

  void _retryPage(PageRef p) {
    _resolved.remove(p.url);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pages = _pages;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: _onTapUp,
              child: _body(pages),
            ),
          ),
          if (store.showPageNumber && pages != null)
            Positioned(
              right: 10,
              bottom: 10,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0x99000000),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('${_current + 1} / ${pages.length}',
                      style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ),
              ),
            ),
          if (_showBar && store.showSlider && !_scrollView && pages != null && pages.length > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                color: const Color(0xD9000000),
                child: SafeArea(
                  top: false,
                  child: Directionality(
                    textDirection: store.rtl ? TextDirection.rtl : TextDirection.ltr,
                    child: Slider(
                      value: _current.clamp(0, pages.length - 1).toDouble(),
                      min: 0,
                      max: (pages.length - 1).toDouble(),
                      divisions: pages.length - 1,
                      onChanged: (v) {
                        final p = v.round();
                        setState(() => _current = p);
                        if (_pageCtl.hasClients) _pageCtl.jumpToPage(p);
                      },
                    ),
                  ),
                ),
              ),
            ),
          if (_showBar)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                color: const Color(0xD9000000),
                child: SafeArea(
                  bottom: false,
                  child: Row(
                    children: [
                      IconButton(
                        color: Colors.white,
                        icon: const Icon(Icons.arrow_back),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_chapter.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 15)),
                            Text(widget.article.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white60, fontSize: 12)),
                          ],
                        ),
                      ),
                      PopupMenuButton<String>(
                        icon: const Icon(Icons.more_vert, color: Colors.white),
                        onSelected: _onMenu,
                        itemBuilder: (_) => [
                          CheckedPopupMenuItem(
                              value: 'scroll', checked: _scrollView, child: const Text('Scroll view')),
                          CheckedPopupMenuItem(
                              value: 'book', checked: !_scrollView, child: const Text('Book view')),
                          CheckedPopupMenuItem(
                            value: 'rtl',
                            checked: store.rtl,
                            enabled: !_scrollView,
                            child: const Text('Read right to left'),
                          ),
                          CheckedPopupMenuItem(
                            value: 'translate',
                            checked: store.translate,
                            child: const Text('Translate to English'),
                          ),
                          const PopupMenuDivider(),
                          const PopupMenuItem(value: 'prev', child: Text('Previous chapter')),
                          const PopupMenuItem(value: 'next', child: Text('Next chapter')),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body(List<PageRef>? pages) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (_verifyOrigin != null)
                    FilledButton(onPressed: _verify, child: const Text('Verify')),
                  FilledButton.tonal(onPressed: () => _loadChapter(0), child: const Text('Retry')),
                  OutlinedButton(
                    onPressed: () => openOnSite(context, _chapter.id.startsWith('http') ? _chapter.id : widget.article.url),
                    child: const Text('View on site'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (pages == null) return const Center(child: CircularProgressIndicator());
    if (_scrollView) {
      return ListView.builder(
        controller: _scrollCtl,
        padding: EdgeInsets.zero,
        // Keep a few pages around the screen built (and measured).
        cacheExtent: 3000,
        itemCount: pages.length + 1,
        itemBuilder: (_, i) => i == pages.length
            ? _endOfChapter()
            : Padding(
                padding: EdgeInsets.only(bottom: store.webtoonPadding ? 10 : 0),
                child: _page(pages[i], scroll: true),
              ),
      );
    }
    return PageView.builder(
      controller: _pageCtl,
      reverse: store.rtl,
      itemCount: pages.length + 1,
      onPageChanged: _onPageChanged,
      itemBuilder: (_, i) => i == pages.length
          ? Center(child: _endOfChapter())
          : InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: Center(
                child: _page(pages[i], scroll: false),
              ),
            ),
    );
  }

  Widget _page(PageRef p, {required bool scroll}) {
    if (_translating) {
      return _TranslatedPage(
        key: ValueKey('tr:${p.url}'),
        future: _urlOf(p),
        headers: _headers,
        scroll: scroll,
        hint: _hint,
        onRetry: () => _retryPage(p),
      );
    }
    return _PageImage(
      future: _urlOf(p),
      headers: _headers,
      scroll: scroll,
      onRetry: () => _retryPage(p),
    );
  }

  Widget _endOfChapter() {
    final hasNext = _index + 1 < widget.chapters.length;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 56, horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.chapters.length == 1 ? 'The end' : 'End of ${_chapter.title}',
              textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
          if (_translating)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('Translated on your phone with Google ML Kit',
                  style: TextStyle(color: Colors.white38, fontSize: 11)),
            ),
          const SizedBox(height: 16),
          if (hasNext)
            FilledButton.icon(
              onPressed: () => _goChapter(1),
              icon: const Icon(Icons.skip_next),
              label: Text('Next: ${widget.chapters[_index + 1].title}',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            )
          else
            OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
        ],
      ),
    );
  }
}

class _PageImage extends StatefulWidget {
  const _PageImage({
    required this.future,
    required this.headers,
    required this.scroll,
    required this.onRetry,
  });
  final Future<String> future;
  final VoidCallback onRetry;
  final Map<String, String> headers;
  final bool scroll;

  @override
  State<_PageImage> createState() => _PageImageState();
}

class _PageImageState extends State<_PageImage> {
  int _attempt = 0;

  // Each page's shape (width / height), remembered so that pages above
  // the screen keep their height when scrolled back to: without it the
  // list re-measures them and jumps.
  static final Map<String, double> _aspects = {};
  static double _typical = 0.7;

  ImageStream? _stream;
  ImageStreamListener? _listener;
  String? _url;

  void _measure(String url) {
    if (_url == url) return;
    _unlisten();
    _url = url;
    if (_aspects.containsKey(url)) return;
    final stream = NetImage(url, headers: widget.headers).resolve(createLocalImageConfiguration(context));
    final listener = ImageStreamListener((info, _) {
      final a = info.image.width / info.image.height;
      _aspects[url] = a;
      _typical = a;
      if (_aspects.length > 3000) _aspects.clear();
      if (mounted) setState(() {});
      _unlisten();
    }, onError: (_, __) {});
    stream.addListener(listener);
    _stream = stream;
    _listener = listener;
  }

  void _unlisten() {
    final l = _listener;
    if (l != null) _stream?.removeListener(l);
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _unlisten();
    super.dispose();
  }

  double _aspectOf(String? url) => (url == null ? null : _aspects[url]) ?? _typical;

  Widget _placeholder({double? value, String? url}) => widget.scroll
      ? AspectRatio(
          aspectRatio: _aspectOf(url),
          child: Center(child: CircularProgressIndicator(value: value)),
        )
      : Center(child: CircularProgressIndicator(value: value));

  Widget _failed(VoidCallback retry) => SizedBox(
        height: 320,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.broken_image_outlined, color: Colors.white54, size: 40),
              const SizedBox(height: 8),
              const Text('Could not load this page', style: TextStyle(color: Colors.white70)),
              TextButton(onPressed: retry, child: const Text('Retry')),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: widget.future,
      builder: (context, snap) {
        if (snap.hasError) return _failed(widget.onRetry);
        final url = snap.data;
        if (url == null) return _placeholder();
        if (widget.scroll) _measure(url);
        final image = Image(
          image: NetImage(url, headers: widget.headers),
          key: ValueKey('$url#$_attempt'),
          fit: widget.scroll ? BoxFit.fill : BoxFit.contain,
          width: widget.scroll ? double.infinity : null,
          gaplessPlayback: true,
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            final total = progress.expectedTotalBytes;
            return _placeholder(
                value: total == null ? null : progress.cumulativeBytesLoaded / total, url: url);
          },
          errorBuilder: (context, error, stack) => _failed(() {
            NetImage(url, headers: widget.headers).evict();
            setState(() => _attempt++);
          }),
        );
        // In the scrolling reader every page has a fixed shape box, so its
        // height never changes once laid out.
        return widget.scroll ? AspectRatio(aspectRatio: _aspectOf(url), child: image) : image;
      },
    );
  }
}


/// A page with its text replaced by an English translation.
class _TranslatedPage extends StatefulWidget {
  const _TranslatedPage({
    super.key,
    required this.future,
    required this.headers,
    required this.scroll,
    required this.hint,
    required this.onRetry,
  });
  final Future<String> future;
  final Map<String, String> headers;
  final bool scroll;
  final String? hint;
  final VoidCallback onRetry;

  @override
  State<_TranslatedPage> createState() => _TranslatedPageState();
}

class _TranslatedPageState extends State<_TranslatedPage> {
  Uint8List? _bytes;
  PageTranslation? _tr;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final url = await widget.future;
      final bytes = await imageFetcher.get(url, widget.headers, (_, __) {});
      if (!mounted) return;
      setState(() => _bytes = bytes);
      try {
        final tr = await pageTranslator.translate(url, bytes, widget.hint);
        if (mounted) setState(() => _tr = tr);
      } catch (e) {
        if (mounted) setState(() => _translateError = e.toString());
      }
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  String? _translateError;

  void _showError() {
    final text = _translateError ?? '';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Couldn't translate this page"),
        content: SingleChildScrollView(child: SelectableText(text)),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              Navigator.pop(ctx);
              showSnack(context, 'Error copied.');
            },
            child: const Text('Copy'),
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
        ],
      ),
    );
  }

  /// A small label in the corner; never covers the page.
  Widget _badge(String text, {VoidCallback? onTap, bool error = false}) => Positioned(
        top: 8,
        right: 8,
        child: GestureDetector(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: error ? const Color(0xE6B3261E) : const Color(0xCC000000),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 11)),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null) {
      if (_error != null) {
        return SizedBox(
          height: 320,
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(_error!, style: const TextStyle(color: Colors.white70)),
              TextButton(onPressed: widget.onRetry, child: const Text('Retry')),
            ]),
          ),
        );
      }
      return SizedBox(
        height: widget.scroll ? 520 : null,
        child: const Center(child: CircularProgressIndicator()),
      );
    }
    final tr = _tr;
    final image = Image.memory(bytes, fit: BoxFit.fill, gaplessPlayback: true);
    if (tr == null) {
      final failed = _translateError != null;
      return Stack(
        children: [
          Image.memory(bytes,
              fit: widget.scroll ? BoxFit.fitWidth : BoxFit.contain,
              width: widget.scroll ? double.infinity : null),
          _badge(failed ? 'Translation failed · tap for details' : 'Translating…',
              onTap: failed ? _showError : null, error: failed),
        ],
      );
    }
    return AspectRatio(
      aspectRatio: tr.width / tr.height,
      child: LayoutBuilder(builder: (context, box) {
        final scale = box.maxWidth / tr.width;
        return Stack(
          children: [
            Positioned.fill(child: image),
            for (final b in tr.blocks) _box(b, scale, box.maxWidth, box.maxHeight),
            if (tr.note != null && tr.blocks.isEmpty && tr.note != 'No text found on this page.')
              _badge(tr.note!),
          ],
        );
      }),
    );
  }

  /// A white box over the original text with the English fitted inside.
  /// Narrow vertical (Japanese) text gets a wider box so English fits.
  Widget _box(TranslatedBlock b, double scale, double maxW, double maxH) {
    var r = Rect.fromLTRB(b.rect.left * scale, b.rect.top * scale, b.rect.right * scale, b.rect.bottom * scale);
    // Tall narrow text (vertical Japanese) gets a wider box so English fits;
    // horizontal text keeps its own bubble width.
    if (r.height > r.width * 1.6) {
      final minWidth = math.min(maxW * 0.45, r.height * 0.75);
      r = Rect.fromCenter(center: r.center, width: minWidth, height: r.height);
    }
    r = r.inflate(5);
    final left = r.left.clamp(0.0, math.max(0.0, maxW - r.width)).toDouble();
    final top = r.top.clamp(0.0, math.max(0.0, maxH - r.height)).toDouble();
    return Positioned(
      left: left,
      top: top,
      width: math.min(r.width, maxW),
      height: math.min(r.height, maxH),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xF5FFFFFF),
          borderRadius: BorderRadius.circular(6),
        ),
        padding: const EdgeInsets.all(2),
        child: _FitText(b.text),
      ),
    );
  }
}

/// Text at the largest size (up to 22) that fits its box.
class _FitText extends StatelessWidget {
  const _FitText(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      var size = 22.0;
      while (size > 6) {
        final tp = TextPainter(
          text: TextSpan(text: text, style: TextStyle(fontSize: size, height: 1.05)),
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.center,
        )..layout(maxWidth: box.maxWidth);
        final fits = tp.height <= box.maxHeight && tp.width <= box.maxWidth;
        tp.dispose();
        if (fits) break;
        size -= 1;
      }
      final label = Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: Colors.black, fontSize: size, height: 1.05, fontWeight: FontWeight.w600),
      );
      // Still too long at the smallest size: shrink the whole block to fit.
      return Center(
        child: size > 6
            ? label
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: SizedBox(width: box.maxWidth * 1.6, child: label),
              ),
      );
    });
  }
}
