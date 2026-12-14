import 'dart:async';

import 'package:flutter/material.dart';

import '../db.dart';
import '../engine/engine.dart';
import '../indexer.dart';
import '../models.dart';
import '../net.dart';
import '../query.dart';
import '../store.dart';
import '../tags.dart';
import '../widgets.dart';
import 'search_bar_page.dart';
import 'site_browser.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  static const _pageSize = 60;

  final _scroll = ScrollController();
  String _query = '';

  /// Searches with one word spelled closer to the catalog, when a search
  /// finds nothing.
  List<String> _didYouMean = const [];

  Future<void> _suggestSpelling(String query, int gen) async {
    final out = <String>[];
    final toks = query.trim().split(RegExp(r'\s+'));
    for (var i = 0; i < toks.length && out.length < 3; i++) {
      final tok = toks[i];
      if (tok.startsWith('-') || tok.startsWith('~')) continue;
      final colon = tok.indexOf(':');
      final prefix = colon > 0 ? tok.substring(0, colon + 1) : '';
      final word = tok.substring(prefix.length).replaceAll('_', ' ');
      for (final c in await db.closeWords(word)) {
        final fixed = [...toks]..[i] = '$prefix${c.replaceAll(' ', '_')}';
        out.add(fixed.join(' '));
        if (out.length >= 3) break;
      }
    }
    if (gen == _generation && mounted) setState(() => _didYouMean = out);
  }
  final List<Article> _items = [];
  int _total = 0;
  bool _loading = false;
  bool _end = false;
  int _generation = 0;
  Timer? _refreshTimer;
  int _lastIndexed = -1;
  // Results are frozen at the newest row when the search ran, so comics
  // being indexed don't push the list around; they're counted in _newCount
  // and shown when the person taps the "new comics" pill.
  int? _upTo;
  int _newCount = 0;
  bool _exact = true; // false while a 10,000+ count is being finished

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    searchRequest.addListener(_onRequest);
    indexer.addListener(_onIndexerChange);
    db.upgrade.addListener(_onUpgrade);
    store.addListener(_onStoreChange);
    _run();
  }

  @override
  void dispose() {
    _scroll.dispose();
    searchRequest.removeListener(_onRequest);
    indexer.removeListener(_onIndexerChange);
    db.upgrade.removeListener(_onUpgrade);
    store.removeListener(_onStoreChange);
    _refreshTimer?.cancel();
    super.dispose();
  }

  String _storeSig = '';

  void _onStoreChange() {
    // Re-run when sources are switched on/off or excluded tags change.
    final sig = '${store.enabledSourceNames.keys.join(',')}|${store.excludedTags.join(' ')}|${store.sort}|${store.defaultTag}|${store.hideDuplicates}';
    if (sig != _storeSig) {
      _storeSig = sig;
      _run();
    } else if (mounted) {
      setState(() {}); // display mode, bookmarks
    }
  }

  void _onRequest() {
    final q = searchRequest.value;
    if (q == null) return;
    searchRequest.value = null;
    if (q.startsWith('+ ')) {
      final token = q.substring(2).trim();
      final parts = _query.split(' ').where((p) => p.isNotEmpty).toList();
      if (!parts.contains(token)) parts.add(token);
      _query = parts.join(' ');
    } else {
      _query = q;
    }
    _run();
  }

  /// While sites are being indexed, refresh the first page now and then so
  /// new comics show up.
  void _onIndexerChange() {
    if (mounted) setState(() {});
    var total = 0;
    for (final s in store.enabledSources) {
      total += indexer.statusOf(s.id).total;
    }
    if (total == _lastIndexed) return;
    _lastIndexed = total;
    if (_refreshTimer != null) return;
    _refreshTimer = Timer(const Duration(seconds: 4), () async {
      _refreshTimer = null;
      if (!mounted) return;
      // Nothing showing yet: just run the search.
      if (_items.isEmpty && !_loading) {
        _run();
        return;
      }
      try {
        final fresh = await db.searchCount(store.effectiveQuery(_query),
            dedupe: store.hideDuplicates, sources: _sources, excluded: store.excludedTagList, after: _upTo);
        if (!mounted) return;
        // Still on the first page: just show the new comics in place.
        if (fresh > 0 && _items.length <= _pageSize && !_loading) {
          _run();
          return;
        }
        setState(() => _newCount = fresh);
      } catch (_) {}
    });
  }

  Future<void> _showNew() async {
    if (_scroll.hasClients) {
      await _scroll.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    }
    await _run();
  }

  void _onUpgrade() {
    if (db.upgrade.value == null && mounted) _run();
  }

  void _onScroll() {
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 800) _loadMore();
  }

  // Web search ("Search on web"): the sites' own search, saved to the index.
  final Map<String, String?> _webNext = {};
  final List<String> _webErrors = [];
  final Set<String> _verifyOrigins = {};
  bool _webBusy = false;
  int _webTop = 0;
  int _webSeq = 0;

  bool get _webOn => store.webSearch && _query.trim().isNotEmpty;

  /// Sites picked with the filter button (null = every enabled site).
  Set<String>? _siteFilter;

  Map<String, String> get _sources {
    final all = store.enabledSourceNames;
    final f = _siteFilter;
    if (f == null) return all;
    final picked = {for (final e in all.entries) if (f.contains(e.key)) e.key: e.value};
    // A filter left over from sites that were since switched off would hide
    // everything: fall back to every site that's on.
    return picked.isEmpty ? all : picked;
  }

  Future<void> _pickSites() async {
    final enabled = store.enabledSources;
    final picked = {...(_siteFilter ?? enabled.map((s) => s.id).toSet())};
    final result = await showModalBottomSheet<Set<String>>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(title: Text('Search these sites')),
              for (final src in enabled)
                CheckboxListTile(
                  title: Text(src.name),
                  subtitle: Text(src.host),
                  value: picked.contains(src.id),
                  onChanged: (v) => setSheet(() => v == true ? picked.add(src.id) : picked.remove(src.id)),
                ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: () => setSheet(() => picked
                        ..clear()
                        ..addAll(enabled.map((s) => s.id))),
                      child: const Text('All'),
                    ),
                    const Spacer(),
                    FilledButton(onPressed: () => Navigator.pop(ctx, picked), child: const Text('Apply')),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (result == null) return;
    setState(() => _siteFilter = result.length == enabled.length ? null : result);
    _run();
  }

  bool get _webHasMore => _webNext.values.any((v) => v != null);

  Future<void> _run() async {
    _storeSig =
        '${store.enabledSourceNames.keys.join(',')}|${store.excludedTags.join(' ')}|${store.sort}|${store.defaultTag}|${store.hideDuplicates}';
    final gen = ++_generation;
    _upTo = await db.lastRow();
    if (gen != _generation) return;
    setState(() {
      _newCount = 0;
      _items.clear();
      _end = false;
      _loading = false;
      _webNext.clear();
      _webErrors.clear();
      _verifyOrigins.clear();
      _webBusy = false;
    });
    await _count(gen);
    await _loadMore();
    if (_webOn) {
      final added = await _webFetch(gen, first: true);
      if (added && gen == _generation) {
        _upTo = await db.lastRow();
        await _reload(gen, _pageSize);
      }
    }
  }

  Future<void> _count(int gen) async {
    try {
      final total = await db.searchCount(store.effectiveQuery(_query),
          dedupe: store.hideDuplicates,
          upTo: _upTo,
          sources: _sources, excluded: store.excludedTagList);
      if (gen == _generation && mounted) {
        setState(() {
          _total = total;
          _exact = total <= countCap;
        });
      }
      if (total > countCap) {
        // A quick count stops at 10,000; the exact one is counted on a
        // second connection so it never holds up the results.
        await Future<void>.delayed(const Duration(milliseconds: 300));
        if (gen != _generation || !mounted) return;
        final exact = await db.exactCount(store.effectiveQuery(_query),
            dedupe: store.hideDuplicates, upTo: _upTo, sources: _sources, excluded: store.excludedTagList);
        if (gen == _generation && mounted) {
          setState(() {
            _total = exact;
            _exact = true;
          });
        }
      }
    } catch (_) {}
  }

  /// Re-reads the first [count] results (after web results were added).
  Future<void> _reload(int gen, int count) async {
    await _count(gen);
    final page = await db.search(
      dedupe: store.hideDuplicates,
      upTo: _upTo,
      store.effectiveQuery(_query),
      sources: _sources,
      excluded: store.excludedTagList,
      sort: store.sort,
      limit: count < _pageSize ? _pageSize : count,
      offset: 0,
    );
    if (gen != _generation || !mounted) return;
    setState(() {
      _items
        ..clear()
        ..addAll(page);
      _end = page.length < count && !_webHasMore;
    });
  }

  List<SourceConfig> _webTargets(bool first) {
    final allowed = buildWhere(parseQuery(store.effectiveQuery(_query)), sources: _sources).args;
    return [
      for (final s in store.enabledSources)
        if (allowed.contains(s.id) && createEngine(s).canWebSearch &&
            (first || _webNext[s.id] != null))
          s,
    ];
  }

  /// Fetches one page of web results from each site. True if any came back.
  Future<bool> _webFetch(int gen, {required bool first}) async {
    final targets = _webTargets(first);
    if (targets.isEmpty) return false;
    if (first) {
      _webTop = await db.maxOrder() + 1000000;
      _webSeq = 0;
    }
    if (mounted) setState(() => _webBusy = true);
    var added = false;
    await Future.wait(targets.map((s) async {
      final engine = createEngine(s);
      try {
        final r = await engine.webSearch(store.effectiveQuery(_query), first ? null : _webNext[s.id]);
        if (gen != _generation) return;
        final items = store.comicsOnly
            ? r.items.where((a) => !isPictureSet(violetTags(a.tags))).toList()
            : r.items;
        if (items.isNotEmpty) {
          await db.addListed(items,
              order: () => _webTop - (_webSeq++), detailDone: !engine.needsDetail);
          added = true;
        }
        _webNext[s.id] = r.items.isEmpty ? null : r.nextUrl;
      } catch (e) {
        _webNext[s.id] = null;
        _webErrors.add('${s.name}: ${friendlyError(e)}');
        if (e is CloudflareException) _verifyOrigins.add(e.origin);
      }
    }));
    if (gen == _generation && mounted) setState(() => _webBusy = false);
    return added;
  }

  Future<void> _loadMore() async {
    if (_loading || _end) return;
    final gen = _generation;
    setState(() => _loading = true);
    try {
      final page = await db.search(
      dedupe: store.hideDuplicates,
        upTo: _upTo,
        store.effectiveQuery(_query),
        sources: _sources,
        excluded: store.excludedTagList,
        sort: store.sort,
        limit: _pageSize,
        offset: store.sort == 'random' ? 0 : _items.length,
      );
      if (gen != _generation || !mounted) return;
      final known = _items.map((a) => a.key).toSet();
      setState(() {
        _items.addAll(page.where((a) => !known.contains(a.key)));
        _end = page.length < _pageSize || store.sort == 'random';
      });
      if (_items.isEmpty && _end && _query.trim().isNotEmpty) {
        unawaited(_suggestSpelling(_query, gen));
      } else if (_didYouMean.isNotEmpty) {
        setState(() => _didYouMean = const []);
      }
      // Out of local results: ask the sites for their next page.
      if (_end && _webOn && _webHasMore && !_webBusy && store.sort != 'random') {
        final added = await _webFetch(gen, first: false);
        if (added && gen == _generation) {
          _upTo = await db.lastRow();
          await _reload(gen, _items.length + _pageSize);
        }
      }
    } finally {
      if (gen == _generation && mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openSearchBar() async {
    final q = await Navigator.of(context).push<String>(PageRouteBuilder<String>(
      pageBuilder: (_, __, ___) => SearchBarPage(initial: _query),
      transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
    ));
    if (q == null) return;
    _query = q.trim();
    _run();
  }

  /// The word that picks a site in a search ("source:hitomi").
  static String sourceToken(SourceConfig s) {
    final w = s.name.toLowerCase().split(RegExp(r'\s+')).first.replaceAll(RegExp(r'[^a-z0-9\-]'), '');
    return w.isEmpty ? s.id : w;
  }

  /// One button per site: tap to search only it (or add it to the sites
  /// picked); tap again to take it out.
  Widget _sourceChips(ThemeData theme, List<SourceConfig> enabled) {
    final parts = _query.split(' ').where((p) => p.isNotEmpty).toList();
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          for (final s in enabled)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: FilterChip(
                visualDensity: VisualDensity.compact,
                label: Text(s.name),
                selected: parts.contains('source:${sourceToken(s)}'),
                onSelected: (on) {
                  final t = 'source:${sourceToken(s)}';
                  final next = [...parts]..remove(t);
                  if (on) next.add(t);
                  _query = next.join(' ');
                  _run();
                },
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = store.enabledSources;
    final indexing = enabled.where((s) => indexer.statusOf(s.id).running).toList();

    Widget body;
    if (store.sources.isEmpty) {
      body = const EmptyMessage(
        icon: Icons.public_off,
        text: 'No sites yet.\nOpen the Sources tab and add a site by its address.',
      );
    } else if (_items.isEmpty && !_loading && _webBusy) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_items.isEmpty && !_loading) {
      body = Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          EmptyMessage(
            icon: Icons.sentiment_dissatisfied_outlined,
            text: indexing.isNotEmpty
                ? 'Nothing yet. Sites are still being indexed, results appear as it goes.'
                : 'No search results found :(',
          ),
          if (_didYouMean.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Did you mean', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                for (final q in _didYouMean)
                  ActionChip(
                    label: Text(q),
                    onPressed: () {
                      _query = q;
                      _run();
                    },
                  ),
              ],
            ),
          ],
        ],
      );
    } else {
      body = Stack(
        children: [
          RefreshIndicator(
            onRefresh: _run,
            child: articleView(
              items: _items,
              mode: store.displayMode,
              controller: _scroll,
              footer: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : const SizedBox(height: 24),
            ),
          ),
          Positioned(
            top: 8,
            left: 0,
            right: 0,
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                transitionBuilder: (c, a) => FadeTransition(
                  opacity: a,
                  child: SlideTransition(
                    position: Tween(begin: const Offset(0, -0.5), end: Offset.zero).animate(a),
                    child: c,
                  ),
                ),
                child: _newCount == 0
                    ? const SizedBox.shrink()
                    : FilledButton.icon(
                        key: const ValueKey('new'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          shape: const StadiumBorder(),
                          elevation: 3,
                        ),
                        onPressed: _showNew,
                        icon: const Icon(Icons.arrow_upward, size: 18),
                        label: Text('${_newCount > countCap ? '${_fmt(countCap)}+' : _fmt(_newCount)} new ${_newCount == 1 ? 'comic' : 'comics'}'),
                      ),
              ),
            ),
          ),
        ],
      );
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const UpgradeBanner(),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Hero(
                      tag: 'searchbar',
                      child: Material(
                        color: theme.colorScheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(28),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(28),
                          onTap: _openSearchBar,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            child: Row(
                              children: [
                                const Icon(Icons.search),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    _query.isEmpty ? 'Search' : _query,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: _query.isEmpty ? theme.colorScheme.outline : null,
                                    ),
                                  ),
                                ),
                                if (_query.isNotEmpty)
                                  GestureDetector(
                                    onTap: () {
                                      _query = '';
                                      _run();
                                    },
                                    child: const Icon(Icons.close, size: 20),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Filter websites',
                    onPressed: store.enabledSources.length < 2 ? null : _pickSites,
                    icon: Badge(
                      isLabelVisible: _siteFilter != null,
                      label: Text('${_siteFilter?.length ?? 0}'),
                      child: const Icon(Icons.filter_list),
                    ),
                  ),
                  IconButton(
                    tooltip: 'How to display search results',
                    icon: Icon(const [
                      Icons.grid_view,
                      Icons.view_module_outlined,
                      Icons.view_list,
                      Icons.view_agenda_outlined,
                      Icons.article_outlined,
                    ][(store.displayMode >= 0 && store.displayMode <= 4) ? store.displayMode : 0]),
                    onPressed: () => store.setDisplayMode((store.displayMode + 1) % 5),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Sort',
                    icon: const Icon(Icons.sort),
                    onSelected: store.setSort,
                    itemBuilder: (_) => [
                      CheckedPopupMenuItem(
                          value: 'best', checked: store.sort == 'best', child: const Text('Relevance')),
                      CheckedPopupMenuItem(
                          value: 'latest', checked: store.sort == 'latest', child: const Text('Latest')),
                      CheckedPopupMenuItem(
                          value: 'rated', checked: store.sort == 'rated', child: const Text('Top rated')),
                      CheckedPopupMenuItem(
                          value: 'title', checked: store.sort == 'title', child: const Text('Title A–Z')),
                      CheckedPopupMenuItem(
                          value: 'random', checked: store.sort == 'random', child: const Text('Random')),
                    ],
                  ),
                ],
              ),
            ),
            if (enabled.length > 1) _sourceChips(theme, enabled),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 6),
              child: Row(
                children: [
                  Text('${_fmt(_total)}${_total > countCap && !_exact ? '+' : ''} results',
                      style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.outline)),
                  const Spacer(),
                  if (_webBusy)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Row(
                        children: [
                          const Icon(Icons.travel_explore, size: 14),
                          const SizedBox(width: 4),
                          Text('Searching sites…',
                              style: theme.textTheme.labelMedium
                                  ?.copyWith(color: theme.colorScheme.outline)),
                        ],
                      ),
                    )
                  else if (_webErrors.isNotEmpty)
                    GestureDetector(
                      onTap: () => showDialog<void>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Web search problems'),
                          content: Text(_webErrors.join('\n\n')),
                          actions: [
                            for (final o in _verifyOrigins)
                              FilledButton(
                                onPressed: () async {
                                  Navigator.pop(ctx);
                                  if (await verifySite(context, o)) _run();
                                },
                                child: Text('Verify ${Uri.parse(o).host}'),
                              ),
                            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
                          ],
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Icon(Icons.warning_amber, size: 16, color: theme.colorScheme.error),
                      ),
                    ),
                  if (indexing.isNotEmpty)
                    Row(
                      children: [
                        const SizedBox(
                            width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
                        const SizedBox(width: 6),
                        Text('Indexing ${indexing.length} site${indexing.length == 1 ? '' : 's'}',
                            style: theme.textTheme.labelMedium
                                ?.copyWith(color: theme.colorScheme.outline)),
                      ],
                    ),
                ],
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}

String _fmt(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
