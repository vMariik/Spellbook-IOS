import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/engine.dart';
import '../downloads.dart';
import '../models.dart';
import '../net.dart';
import '../net_image.dart';
import '../store.dart';
import '../translate.dart';
import '../widgets.dart';
import 'site_browser.dart';

/// Full-screen viewer. A thin handle at the bottom opens the reading menu;
/// tap the sides (book view) to turn pages; double-tap and hold for a
/// magnifier bubble.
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

  // Page number: shown while pages change, then fades.
  bool _numVisible = false;
  Timer? _numTimer;

  // Magnifier: double-tap and hold.
  bool _magnifying = false;
  Offset _magPos = Offset.zero;
  DateTime? _lastUp;
  Offset? _lastUpPos;
  Offset? _downPos;
  Timer? _holdTimer;
  Timer? _tapTimer;

  PageController _pageCtl = PageController();
  final List<PageController> _oldCtls = [];
  final ScrollController _scrollCtl = ScrollController(keepScrollOffset: false);

  // Scroll view: the list is anchored at [_anchor] (offset 0 is that page's
  // top). Pages above it grow upward, so when they load and take their real
  // height, nothing on screen moves.
  int _anchor = 0;
  final GlobalKey _centerKey = GlobalKey();
  final Map<int, BuildContext> _slots = {};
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
    _numTimer?.cancel();
    _holdTimer?.cancel();
    _tapTimer?.cancel();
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
    final chapter = _chapter;
    final saved = downloads.pagesFor(widget.article.key, chapter.id);
    if (engine == null && saved == null) {
      setState(() => _error = 'The site for this comic has been removed.');
      return;
    }
    store.markRead(widget.article, chapter);
    store.recordProgress(widget.article, chapter, startPage, notify: false);
    try {
      final pages = saved ?? await engine!.pages(chapter);
      if (!mounted || chapter.id != _chapter.id) return;
      if (pages.isEmpty) throw SiteException('No pages found in this chapter.');
      final start = math.max(0, math.min(startPage, pages.length - 1));
      _newPageController(start);
      setState(() {
        _pages = pages;
        _current = start;
        _anchor = start;
        _slots.clear();
      });
      if (_scrollCtl.hasClients) _scrollCtl.jumpTo(0);
      _flashNumber();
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

  /// Jump in scroll view: re-anchor the list at [page].
  void _jumpScrollTo(int page) {
    final pages = _pages;
    if (pages == null) return;
    setState(() {
      _anchor = math.max(0, math.min(page, pages.length - 1));
      _slots.clear();
    });
    if (_scrollCtl.hasClients) _scrollCtl.jumpTo(0);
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
    setState(() => _current = i);
    _flashNumber();
    store.recordProgress(widget.article, _chapter, i, notify: false);
    _precache(i);
  }

  void _onScroll() {
    final pages = _pages;
    if (pages == null || !_scrollCtl.hasClients) return;
    // The page across the upper part of the screen is the current one.
    final line = MediaQuery.sizeOf(context).height * 0.35;
    int? found;
    for (final MapEntry(key: i, value: ctx) in _slots.entries) {
      if (!ctx.mounted) continue;
      final box = ctx.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= line && top + box.size.height > line) {
        found = i;
        break;
      }
    }
    if (found == null) return;
    final page = math.max(0, math.min(found, pages.length - 1));
    _flashNumber();
    if (page != _current) {
      setState(() => _current = page);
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
      // Wait a moment: a second tap starts the magnifier instead.
      _tapTimer?.cancel();
      _tapTimer = Timer(const Duration(milliseconds: 260), () {
        if (mounted && !_magnifying) _turn(left == store.rtl); // left goes back, unless right to left
      });
    }
  }

  // --- Magnifier -------------------------------------------------------

  void _onPointerDown(PointerDownEvent e) {
    _downPos = e.position;
    final lastUp = _lastUp;
    final lastPos = _lastUpPos;
    if (lastUp != null &&
        lastPos != null &&
        DateTime.now().difference(lastUp) < const Duration(milliseconds: 300) &&
        (e.position - lastPos).distance < 48) {
      _tapTimer?.cancel();
      _holdTimer?.cancel();
      _holdTimer = Timer(const Duration(milliseconds: 160), () {
        if (!mounted || _downPos == null) return;
        HapticFeedback.selectionClick();
        setState(() {
          _magnifying = true;
          _magPos = _downPos!;
        });
      });
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (_magnifying) {
      setState(() => _magPos = e.position);
    } else if (_downPos != null && (e.position - _downPos!).distance > 18) {
      _holdTimer?.cancel();
    }
  }

  void _onPointerUp(PointerEvent e) {
    _holdTimer?.cancel();
    _downPos = null;
    if (_magnifying) {
      setState(() => _magnifying = false);
      _lastUp = null;
      return;
    }
    _lastUp = DateTime.now();
    _lastUpPos = e.position;
  }

  // --- Page number -----------------------------------------------------

  void _flashNumber() {
    if (!store.showPageNumber || !mounted) return;
    if (!_numVisible) setState(() => _numVisible = true);
    _numTimer?.cancel();
    _numTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _numVisible = false);
    });
  }

  Widget _pageLabel(int page, int total) => IgnorePointer(
        child: AnimatedOpacity(
          opacity: _numVisible ? 1 : 0,
          duration: Duration(milliseconds: _numVisible ? 120 : 600),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0x8C000000),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text('$page / $total',
                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500)),
          ),
        ),
      );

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

  void _toggleTranslate() {
    store.setBool('translate', !store.translate);
    setState(() {});
    if (store.translate && isEnglish(widget.languages)) {
      showSnack(context, 'This comic is already in English.');
    }
  }

  void _goToPage(int p) {
    setState(() => _current = p);
    if (_scrollView) {
      _jumpScrollTo(p);
    } else if (_pageCtl.hasClients) {
      _pageCtl.jumpToPage(p);
    }
  }

  Future<void> _openMenu() async {
    HapticFeedback.lightImpact();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x33000000),
      isScrollControlled: true,
      builder: (ctx) => _ReaderMenu(state: this),
    );
  }

  void _retryPage(PageRef p) {
    _resolved.remove(p.url);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pages = _pages;
    final size = store.magnifierSize;
    // Wider than tall as the Shape slider goes up (same area as the circle).
    final oval = store.magnifierOval.clamp(1.0, 2.5);
    final w = size * math.sqrt(oval);
    final h = size / math.sqrt(oval);
    final media = MediaQuery.of(context);
    // The bubble sits above the finger so the finger doesn't hide it, and
    // shows what's under its own centre.
    final lift = h * 0.5 + 44;
    // It follows the finger anywhere, past the screen's edges too. (An
    // earlier version held it inside the screen, which crashed the reader
    // once a wide oval was wider than the screen.)
    // Sideways it can slide off the screen with your finger: the half still
    // on screen magnifies real page there. Above the screen there's no page
    // to show (it would smear the edge), so it stops lifting at the top.
    final center = Offset(_magPos.dx, math.max(h / 2, _magPos.dy - lift));
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: Listener(
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerUp,
              onPointerCancel: _onPointerUp,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: _onTapUp,
                child: _body(pages),
              ),
            ),
          ),
          if (store.showPageNumber && pages != null && _scrollView)
            Positioned(
              left: 12,
              bottom: media.padding.bottom + 12,
              child: _pageLabel(_current + 1, pages.length),
            ),
          if (_magnifying)
            Positioned.fill(
              child: IgnorePointer(
                child: Stack(
                  children: [
                    // A screen-sized lens, aimed so that the bubble's spot is
                    // magnified in place, then cut down to the bubble. (A
                    // bubble-sized lens stops drawing once it's partly off
                    // the screen; this one never is.) No shadow under it: the
                    // lens shows what's behind it, so a shadow would darken it.
                    ClipPath(
                      clipper: _OvalClip(Rect.fromCenter(center: center, width: w, height: h)),
                      child: RawMagnifier(
                        size: media.size,
                        magnificationScale: store.magnifierZoom,
                        focalPointOffset: (center - media.size.center(Offset.zero)) * (1 - 1 / store.magnifierZoom),
                        decoration: const MagnifierDecoration(),
                      ),
                    ),
                    // Rim and glass highlight, drawn on top.
                    Positioned(
                      left: center.dx - w / 2,
                      top: center.dy - h / 2,
                      width: w,
                      height: h,
                      child: const DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: OvalBorder(side: BorderSide(color: Color(0xCCFFFFFF), width: 1.5)),
                        ),
                        child: GlassSheen(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Center(child: _Handle(onOpen: _openMenu)),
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
      final anchor = math.min(_anchor, pages.length - 1);
      Widget slot(int i) => _Slot(
            key: ValueKey(i),
            onMount: (ctx) => _slots[i] = ctx,
            onUnmount: (ctx) {
              if (identical(_slots[i], ctx)) _slots.remove(i);
            },
            child: Padding(
              padding: EdgeInsets.only(bottom: store.webtoonPadding ? 10 : 0),
              child: _page(pages[i], scroll: true),
            ),
          );
      return CustomScrollView(
        controller: _scrollCtl,
        center: _centerKey,
        physics: _magnifying ? const NeverScrollableScrollPhysics() : null,
        // Keep a few pages around the screen built (and measured).
        cacheExtent: 3000,
        slivers: [
          // Pages before the anchor, nearest first, growing upward.
          SliverList(
            delegate: SliverChildBuilderDelegate((_, k) => slot(anchor - 1 - k), childCount: anchor),
          ),
          SliverList(
            key: _centerKey,
            delegate: SliverChildBuilderDelegate(
              (_, k) => anchor + k == pages.length ? _endOfChapter() : slot(anchor + k),
              childCount: pages.length - anchor + 1,
            ),
          ),
        ],
      );
    }
    return PageView.builder(
      controller: _pageCtl,
      physics: _magnifying ? const NeverScrollableScrollPhysics() : null,
      reverse: store.rtl,
      itemCount: pages.length + 1,
      onPageChanged: _onPageChanged,
      itemBuilder: (_, i) => i == pages.length
          ? Center(child: _endOfChapter())
          : InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              panEnabled: !_magnifying,
              scaleEnabled: !_magnifying,
              child: Center(
                child: store.showPageNumber
                    ? Stack(
                        children: [
                          _page(pages[i], scroll: false),
                          Positioned(left: 6, top: 6, child: _pageLabel(i + 1, pages.length)),
                        ],
                      )
                    : _page(pages[i], scroll: false),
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

/// Remembers where a page sits in the scroll view, to tell the current page.
class _Slot extends StatefulWidget {
  const _Slot({super.key, required this.onMount, required this.onUnmount, required this.child});
  final void Function(BuildContext) onMount;
  final void Function(BuildContext) onUnmount;
  final Widget child;
  @override
  State<_Slot> createState() => _SlotState();
}

class _SlotState extends State<_Slot> {
  @override
  void initState() {
    super.initState();
    widget.onMount(context);
  }

  @override
  void dispose() {
    widget.onUnmount(context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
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

/// The thin bar at the bottom (like the iPhone's home indicator). Tap it,
/// or swipe up on it, to open the reading menu.
class _Handle extends StatefulWidget {
  const _Handle({required this.onOpen});
  final VoidCallback onOpen;

  @override
  State<_Handle> createState() => _HandleState();
}

class _HandleState extends State<_Handle> {
  bool _down = false;

  void _open() {
    setState(() => _down = false);
    widget.onOpen();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).padding.bottom;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => _open(),
      onVerticalDragEnd: (d) {
        if ((d.primaryVelocity ?? 0) < -100) _open();
      },
      child: SizedBox(
        width: 200,
        height: 30 + bottom * 0.6,
        child: Align(
          alignment: Alignment(0, bottom > 0 ? 0.2 : 0.3),
          child: AnimatedScale(
            scale: _down ? 1.18 : 1,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 128,
              height: 5,
              decoration: BoxDecoration(
                color: _down ? Colors.white : const Color(0xB3FFFFFF),
                borderRadius: BorderRadius.circular(3),
                boxShadow: [
                  // Visible on white pages too.
                  const BoxShadow(color: Color(0x80000000), blurRadius: 3),
                  if (_down) const BoxShadow(color: Color(0x66FFFFFF), blurRadius: 10, spreadRadius: 1),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A light glass look over the magnifier: a soft highlight at the top and
/// a faint rim.
/// (Public for the preview test.)
class GlassSheen extends StatelessWidget {
  const GlassSheen({super.key});

  @override
  Widget build(BuildContext context) => const CustomPaint(painter: _SheenPainter());
}

class _SheenPainter extends CustomPainter {
  const _SheenPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    // A dark hairline outside the white rim, so the edge shows on white pages.
    canvas.drawOval(
        r.inflate(1.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = const Color(0x59000000));
    // A thin glassy highlight along the top edge only; the middle stays clear.
    final highlight = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x8CFFFFFF), Color(0x00FFFFFF)],
        stops: [0, 0.45],
      ).createShader(r);
    canvas.drawArc(r.deflate(3), math.pi * 1.1, math.pi * 0.8, false, highlight);
  }

  @override
  bool shouldRepaint(_SheenPainter old) => false;
}

/// The reading menu that slides up from the bottom (frosted glass).
class _ReaderMenu extends StatefulWidget {
  const _ReaderMenu({required this.state});
  final _ReaderScreenState state;

  @override
  State<_ReaderMenu> createState() => _ReaderMenuState();
}

class _ReaderMenuState extends State<_ReaderMenu> {
  _ReaderScreenState get r => widget.state;

  void _update(VoidCallback f) {
    f();
    setState(() {});
    if (r.mounted) r.setState(() {});
  }

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 2),
        child: Text(t.toUpperCase(),
            style: const TextStyle(color: Colors.white54, fontSize: 11, letterSpacing: 1.1, fontWeight: FontWeight.w600)),
      );

  @override
  Widget build(BuildContext context) {
    final pages = r._pages;
    final scroll = r._scrollView;
    final theme = Theme.of(context);
    final sliderTheme = SliderTheme.of(context).copyWith(
      activeTrackColor: Colors.white,
      inactiveTrackColor: Colors.white24,
      thumbColor: Colors.white,
      overlayColor: Colors.white12,
      trackHeight: 3,
    );
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Material(
          color: const Color(0xB3141418),
          shape: Border(top: BorderSide(color: Colors.white.withAlpha(40))),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: Theme(
                data: theme.copyWith(
                  textTheme: theme.textTheme.apply(bodyColor: Colors.white, displayColor: Colors.white),
                  listTileTheme: const ListTileThemeData(textColor: Colors.white, iconColor: Colors.white70),
                ),
                child: SliderTheme(
                  data: sliderTheme,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(color: Colors.white38, borderRadius: BorderRadius.circular(2)),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(r.widget.article.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
                                Text(
                                    [
                                      if (r.widget.chapters.length > 1) r._chapter.title,
                                      if (pages != null) 'Page ${r._current + 1} of ${pages.length}',
                                    ].join('  ·  '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white60, fontSize: 12.5)),
                              ],
                            ),
                          ),
                          IconButton.filledTonal(
                            tooltip: 'Close comic',
                            style: IconButton.styleFrom(backgroundColor: Colors.white12, foregroundColor: Colors.white),
                            onPressed: () {
                              Navigator.of(context).pop();
                              Navigator.of(r.context).pop();
                            },
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      if (pages != null && pages.length > 1) ...[
                        _label('Page'),
                        Directionality(
                          textDirection: store.rtl && !scroll ? TextDirection.rtl : TextDirection.ltr,
                          child: Slider(
                            value: r._current.clamp(0, pages.length - 1).toDouble(),
                            min: 0,
                            max: (pages.length - 1).toDouble(),
                            divisions: pages.length - 1,
                            label: '${r._current + 1}',
                            onChanged: (v) => _update(() => r._goToPage(v.round())),
                          ),
                        ),
                      ],
                      _label('View'),
                      SegmentedButton<String>(
                        style: SegmentedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          selectedForegroundColor: Colors.black,
                          selectedBackgroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white24),
                        ),
                        segments: const [
                          ButtonSegment(value: 'scroll', icon: Icon(Icons.view_day_outlined), label: Text('Scroll')),
                          ButtonSegment(value: 'book', icon: Icon(Icons.auto_stories_outlined), label: Text('Book')),
                        ],
                        selected: {scroll ? 'scroll' : 'book'},
                        onSelectionChanged: (v) => _update(() => r._switchViewer(v.first)),
                      ),
                      const SizedBox(height: 4),
                      SwitchListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                        title: const Text('Read right to left'),
                        value: store.rtl,
                        onChanged: scroll ? null : (v) => _update(() => store.setRtl(v)),
                      ),
                      SwitchListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                        title: const Text('Translate to English'),
                        value: store.translate,
                        onChanged: (_) => _update(r._toggleTranslate),
                      ),
                      _label('Magnifier  ·  double-tap and hold'),
                      Row(children: [
                        const SizedBox(width: 92, child: Text('Bubble Size', style: TextStyle(color: Colors.white))),
                        Expanded(
                          child: Slider(
                            value: store.magnifierSize.clamp(100, 300),
                            min: 100,
                            max: 300,
                            onChanged: (v) => _update(() => store.setMagnifier(size: v)),
                          ),
                        ),
                      ]),
                      Row(children: [
                        const SizedBox(width: 92, child: Text('Intensity', style: TextStyle(color: Colors.white))),
                        Expanded(
                          child: Slider(
                            value: store.magnifierZoom.clamp(1.25, 4),
                            min: 1.25,
                            max: 4,
                            label: '${store.magnifierZoom.toStringAsFixed(1)}×',
                            divisions: 11,
                            onChanged: (v) => _update(() => store.setMagnifier(zoom: v)),
                          ),
                        ),
                      ]),
                      Row(children: [
                        const SizedBox(width: 92, child: Text('Shape', style: TextStyle(color: Colors.white))),
                        const Icon(Icons.circle_outlined, size: 16, color: Colors.white54),
                        Expanded(
                          child: Slider(
                            value: store.magnifierOval.clamp(1.0, 2.5),
                            min: 1,
                            max: 2.5,
                            onChanged: (v) => _update(() => store.setMagnifier(oval: v)),
                          ),
                        ),
                        Container(
                          width: 22,
                          height: 12,
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.white54, width: 1.6),
                            borderRadius: const BorderRadius.all(Radius.elliptical(11, 6)),
                          ),
                        ),
                      ]),
                      if (r.widget.chapters.length > 1) ...[
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white, side: const BorderSide(color: Colors.white24)),
                              onPressed: () {
                                Navigator.of(context).pop();
                                r._goChapter(-1);
                              },
                              icon: const Icon(Icons.skip_previous),
                              label: const Text('Previous'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white, side: const BorderSide(color: Colors.white24)),
                              onPressed: () {
                                Navigator.of(context).pop();
                                r._goChapter(1);
                              },
                              icon: const Icon(Icons.skip_next),
                              label: const Text('Next chapter'),
                            ),
                          ),
                        ]),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OvalClip extends CustomClipper<Path> {
  _OvalClip(this.oval);
  final Rect oval;

  @override
  Path getClip(Size size) => Path()..addOval(oval);

  @override
  bool shouldReclip(_OvalClip old) => old.oval != oval;
}
