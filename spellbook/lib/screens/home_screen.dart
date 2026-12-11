import 'dart:async';

import 'package:flutter/material.dart';

import '../db.dart';
import '../engine/engine.dart';
import '../indexer.dart';
import '../models.dart';
import '../net.dart';
import '../store.dart';
import '../tags.dart';
import '../versions.dart' show coreTitle;
import '../query.dart';
import '../widgets.dart';

/// The front page: the newest uploads on each site that's switched on.
/// Each row comes straight from the site's own "latest" list, falling back
/// to what's already indexed when the site can't be reached.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class HomeRowData {
  HomeRowData(this.source);
  final SourceConfig source;
  List<Article> items = const [];
  bool loading = true;
  bool live = false; // straight from the site (not the local index)
  String? error;
}

class _HomeScreenState extends State<HomeScreen> {
  final Map<String, HomeRowData> _rows = {};
  List<Article> _followed = const [];
  String _sig = '';
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    store.addListener(_onStore);
    db.upgrade.addListener(_onUpgrade);
    _load();
  }

  @override
  void dispose() {
    store.removeListener(_onStore);
    db.upgrade.removeListener(_onUpgrade);
    super.dispose();
  }

  String get _currentSig =>
      '${store.enabledSources.map((s) => s.id).join(',')}|${store.comicsOnly}|${store.excludedTags.join(' ')}|'
      '${store.follows.map((t) => '${t.ns}:${t.name}').join(',')}';

  void _onUpgrade() {
    if (db.upgrade.value == null && mounted) _load();
  }

  void _onStore() {
    if (_currentSig != _sig) {
      _load();
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _load() async {
    _sig = _currentSig;
    final gen = ++_gen;
    final sources = store.enabledSources;
    setState(() {
      _rows
        ..clear()
        ..addEntries(sources.map((s) => MapEntry(s.id, HomeRowData(s))));
    });
    unawaited(_loadFollowed(gen));
    await Future.wait(sources.map((s) => _loadRow(s, gen)));
  }

  Future<void> _loadFollowed(int gen) async {
    List<Article> items = const [];
    try {
      items = await db.withAnyTag(store.follows,
          sources: {for (final s in store.enabledSources) s.id: s.name}, limit: 30);
    } catch (_) {}
    if (gen == _gen && mounted) setState(() => _followed = items);
  }

  bool _keep(Article a) {
    final tags = violetTags(a.tags);
    if (store.comicsOnly && isPictureSet(tags)) return false;
    final excluded = store.excludedTagList;
    return !tags.any((t) => excluded.any((e) => e.name == t.name && (e.ns == t.ns || tagNamespacesFor(e.ns).contains(t.ns))));
  }

  Future<void> _loadRow(SourceConfig s, int gen) async {
    final row = _rows[s.id];
    if (row == null) return;
    List<Article> items = const [];
    String? error;
    // 8muses has no "newest" list; its index order is used instead.
    if (s.engine != 'eightmuses') {
      try {
        final r = await createEngine(s).listPage(null, 1).timeout(const Duration(seconds: 40));
        final seen = <String>{};
        items = r.items.where((a) => _keep(a) && seen.add(coreTitle(a.title))).take(24).toList();
      } on CloudflareException {
        error = 'Needs a browser check (Sources → tap the site → Verify).';
      } catch (e) {
        error = friendlyError(e);
      }
    }
    var live = items.isNotEmpty;
    if (items.isEmpty) {
      try {
        items = await db.search('', dedupe: store.hideDuplicates,
            sources: {s.id: s.name}, excluded: store.excludedTagList, sort: 'latest', limit: 24);
      } catch (_) {}
      live = false;
    }
    if (gen != _gen || !mounted) return;
    setState(() {
      row
        ..items = items
        ..loading = false
        ..live = live
        ..error = items.isEmpty ? (error ?? 'Nothing here yet.') : null;
    });
  }

  void _seeAll(SourceConfig s) {
    searchRequest.value = 'source:${s.name.toLowerCase().replaceAll(RegExp(r'\s+'), '_')}';
  }

  @override
  Widget build(BuildContext context) => HomeBody(
        followed: _followed,
        rows: _rows.values.toList(),
        onRefresh: _load,
        onSeeAll: _seeAll,
      );
}

/// The page itself (separate so it can be previewed with sample data).
class HomeBody extends StatelessWidget {
  const HomeBody(
      {super.key, required this.rows, required this.onRefresh, required this.onSeeAll, this.followed = const []});
  final List<HomeRowData> rows;
  final List<Article> followed;
  final Future<void> Function() onRefresh;
  final void Function(SourceConfig s) onSeeAll;

  String _siteName(String id) {
    for (final r in rows) {
      if (r.source.id == id) return r.source.name;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // The newest comic of each site, skipping one already shown.
    final featured = <Article>[];
    final seen = <String>{};
    for (final r in rows) {
      for (final a in r.items) {
        if (seen.add(coreTitle(a.title))) {
          featured.add(a);
          break;
        }
      }
    }
    final anyLoading = rows.any((r) => r.loading);

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: onRefresh,
        edgeOffset: 60,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverAppBar(
              pinned: true,
              centerTitle: true,
              title: const Text(
                'Spellbook',
                style: TextStyle(fontFamily: 'CinzelDecorative', fontWeight: FontWeight.w700, fontSize: 26, letterSpacing: 0.5),
              ),
              actions: [
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: anyLoading ? null : onRefresh,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SliverToBoxAdapter(child: UpgradeBanner()),
            if (rows.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyMessage(
                  icon: Icons.public,
                  text: 'Add a website in Sources (or switch one on in Settings) to see its newest comics here.',
                ),
              )
            else ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Text('New uploads',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ),
              ),
              SliverToBoxAdapter(
                child: featured.isEmpty
                    ? const _FeaturedPlaceholder()
                    : _Featured(items: featured, siteName: _siteName),
              ),
              if (followed.isNotEmpty) SliverToBoxAdapter(child: _FollowedRow(items: followed)),
              for (final r in rows)
                SliverToBoxAdapter(
                  child: _SiteRow(row: r, onSeeAll: () => onSeeAll(r.source)),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ],
        ),
      ),
    );
  }

}

// ---------------------------------------------------------------------------

Color _siteColor(String name) {
  const colors = [
    Color(0xFF8E6CEF), Color(0xFFE5677F), Color(0xFF4FA3E0), Color(0xFF3DBE8B),
    Color(0xFFF2A541), Color(0xFFB66DE0), Color(0xFF5BC0BE), Color(0xFFE07A5F),
  ];
  var h = 0;
  for (final c in name.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return colors[h % colors.length];
}

String? _artist(Article a) {
  for (final t in a.tags) {
    if (t.ns == 'artist' || t.ns == 'group') return t.name;
  }
  return null;
}

class _SiteBadge extends StatelessWidget {
  const _SiteBadge(this.name, {this.size = 30});
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = _siteColor(name);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.3),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c, Color.lerp(c, Colors.black, 0.35)!],
        ),
      ),
      child: Text(
        name.isEmpty ? '?' : name.characters.first.toUpperCase(),
        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: size * 0.5),
      ),
    );
  }
}

class _Featured extends StatefulWidget {
  const _Featured({required this.items, required this.siteName});
  final List<Article> items;
  final String Function(String id) siteName;

  @override
  State<_Featured> createState() => _FeaturedState();
}

class _FeaturedState extends State<_Featured> {
  final _controller = PageController(viewportFraction: 0.86);
  int _page = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!_controller.hasClients || widget.items.length < 2) return;
      final next = (_page + 1) % widget.items.length;
      _controller.animateToPage(next,
          duration: const Duration(milliseconds: 500), curve: Curves.easeOutCubic);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        SizedBox(
          height: 240,
          child: PageView.builder(
            controller: _controller,
            itemCount: widget.items.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (context, i) {
              final a = widget.items[i];
              final site = widget.siteName(a.sourceId);
              final artist = _artist(a);
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Material(
                  borderRadius: BorderRadius.circular(18),
                  clipBehavior: Clip.antiAlias,
                  color: theme.colorScheme.surfaceContainerHigh,
                  child: InkWell(
                    onTap: () => openArticle(context, a),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Thumbnail(article: a, radius: 0),
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: [0.35, 1],
                              colors: [Color(0x00000000), Color(0xE6000000)],
                            ),
                          ),
                        ),
                        Positioned(
                          left: 16,
                          right: 16,
                          bottom: 14,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(children: [
                                _SiteBadge(site, size: 20),
                                const SizedBox(width: 8),
                                Text(site,
                                    style: const TextStyle(
                                        color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600)),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.primary,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text('NEW',
                                      style: TextStyle(
                                          color: theme.colorScheme.onPrimary,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.6)),
                                ),
                              ]),
                              const SizedBox(height: 8),
                              Text(a.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 19,
                                      height: 1.2,
                                      fontWeight: FontWeight.w700)),
                              if (artist != null) ...[
                                const SizedBox(height: 4),
                                Text(artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white70, fontSize: 13)),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.items.length; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: i == _page ? 18 : 6,
                height: 6,
                decoration: BoxDecoration(
                  color: i == _page
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurfaceVariant.withAlpha(80),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _FeaturedPlaceholder extends StatelessWidget {
  const _FeaturedPlaceholder();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 240,
      margin: const EdgeInsets.symmetric(horizontal: 28),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
      ),
      alignment: Alignment.center,
      child: const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.5)),
    );
  }
}

class _SiteRow extends StatelessWidget {
  const _SiteRow({required this.row, required this.onSeeAll});
  final HomeRowData row;
  final VoidCallback onSeeAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = row.source;
    final st = indexer.statusOf(s.id);
    final subtitle = [
      if (row.loading) 'Loading…' else if (row.live) 'Latest on the site' else 'From your index',
      if (st.total > 0) '${st.total} indexed',
    ].join('  ·  ');

    return Padding(
      padding: const EdgeInsets.only(top: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 10),
            child: Row(
              children: [
                _SiteBadge(s.name),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      Text(subtitle,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: onSeeAll,
                  child: const Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('See all'),
                    Icon(Icons.chevron_right, size: 18),
                  ]),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 232,
            child: row.loading
                ? ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    itemCount: 5,
                    separatorBuilder: (_, __) => const SizedBox(width: 12),
                    itemBuilder: (_, __) => const _CardSkeleton(),
                  )
                : row.items.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Container(
                          alignment: Alignment.center,
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(row.error ?? 'Nothing here yet.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
                        ),
                      )
                    : ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        itemCount: row.items.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 12),
                        itemBuilder: (context, i) => _ComicCard(article: row.items[i]),
                      ),
          ),
        ],
      ),
    );
  }
}

class _FollowedRow extends StatelessWidget {
  const _FollowedRow({required this.items});
  final List<Article> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 10),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(9),
                    color: theme.colorScheme.primaryContainer,
                  ),
                  child: Icon(Icons.notifications_active, size: 18, color: theme.colorScheme.onPrimaryContainer),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('New from followed',
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      Text('${store.follows.length} followed  ·  newest first',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 232,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, i) => _ComicCard(article: items[i]),
            ),
          ),
        ],
      ),
    );
  }
}

class _ComicCard extends StatelessWidget {
  const _ComicCard({required this.article});
  final Article article;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final artist = _artist(article);
    return SizedBox(
      width: 124,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => openArticle(context, article),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 172,
              width: 124,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(color: Colors.black.withAlpha(60), blurRadius: 8, offset: const Offset(0, 3)),
                  ],
                ),
                child: Thumbnail(article: article, radius: 12),
              ),
            ),
            const SizedBox(height: 8),
            Text(article.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall
                    ?.copyWith(fontWeight: FontWeight.w600, height: 1.25, fontSize: 12.5)),
            if (artist != null)
              Text(artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant, fontSize: 11)),
          ],
        ),
      ),
    );
  }
}

class _CardSkeleton extends StatelessWidget {
  const _CardSkeleton();

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme.surfaceContainerHigh;
    return SizedBox(
      width: 124,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(height: 172, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(12))),
          const SizedBox(height: 8),
          Container(height: 10, width: 100, color: c),
          const SizedBox(height: 6),
          Container(height: 10, width: 64, color: c),
        ],
      ),
    );
  }
}
