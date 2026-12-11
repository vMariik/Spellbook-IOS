import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../db.dart';
import '../downloads.dart';
import '../engine/engine.dart';
import '../indexer.dart';
import '../models.dart';
import '../net.dart';
import '../store.dart';
import '../tags.dart';
import '../versions.dart';
import '../widgets.dart';
import 'reader_screen.dart';
import 'site_browser.dart';

/// Violet-style article info sheet: cover, title, artists, tags by
/// namespace, chapters, Read and Bookmark.
Future<void> showArticleSheet(BuildContext context, Article a) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      minChildSize: 0.4,
      maxChildSize: 1,
      builder: (context, controller) => _ArticleSheet(article: a, controller: controller),
    ),
  );
}

class _ArticleSheet extends StatefulWidget {
  const _ArticleSheet({required this.article, required this.controller});
  final Article article;
  final ScrollController controller;

  @override
  State<_ArticleSheet> createState() => _ArticleSheetState();
}

class _ArticleSheetState extends State<_ArticleSheet> {
  List<Tag> _tags = [];
  List<Chapter>? _chapters;
  int? _pageCount;
  Map<String, List<Article>>? _versions;
  List<Article> _volumes = const [];
  bool _searchingSites = false;
  String? _error;
  String? _verifyOrigin;
  bool _newestFirst = true;
  List<Article>? _similar;

  Article get a => widget.article;

  @override
  void initState() {
    super.initState();
    _tags = violetTags(a.tags);
    db.tagsFor(a.key).then((t) {
      if (mounted && t.isNotEmpty) setState(() => _tags = t);
      _findLocal();
    });
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _verifyOrigin = null;
      _chapters = null;
    });
    final s = store.sourceById(a.sourceId);
    if (s == null) {
      setState(() => _error = 'The site for this comic has been removed.');
      return;
    }
    try {
      final d = await createEngine(s).detail(a);
      await saveOpenedDetail(a, d);
      if (!mounted) return;
      setState(() {
        _chapters = d.chapters;
        _pageCount = d.pageCount;
        if (d.tags.isNotEmpty) _tags = keepReadingLanguage(violetTags(d.tags), a.title);
      });
      _findLocal();
    } catch (e) {
      // Saved for offline reading: open from the phone.
      final offline = downloads.chaptersFor(a.key);
      if (offline != null) {
        if (mounted) setState(() => _chapters = offline);
        return;
      }
      if (mounted) {
        setState(() {
          _error = friendlyError(e);
          _verifyOrigin = e is CloudflareException ? e.origin : null;
        });
      }
    }
  }

  Future<void> _downloadTap() async {
    if (downloads.isBusy(a.key)) return;
    if (downloads.isSaved(a.key)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Remove download?'),
          content: const Text('The saved pages are deleted from your phone. You can still read it online.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
          ],
        ),
      );
      if (ok == true) await downloads.remove(a.key);
    } else {
      downloads.enqueue(a);
      if (mounted) showSnack(context, 'Downloading for offline reading…');
    }
  }

  Widget _downloadButton() => ListenableBuilder(
        listenable: downloads,
        builder: (context, _) {
          final busy = downloads.isBusy(a.key);
          final p = downloads.progress[a.key];
          return IconButton.filledTonal(
            tooltip: downloads.isSaved(a.key) ? 'Saved offline (tap to remove)' : 'Download',
            onPressed: _downloadTap,
            icon: busy
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      value: p == null || p.$2 == 0 ? null : p.$1 / p.$2,
                    ),
                  )
                : Icon(downloads.isSaved(a.key) ? Icons.download_done : Icons.download_outlined),
          );
        },
      );

  Future<void> _loadSimilar() async {
    try {
      final sources = {for (final s in store.enabledSources) s.id: s.name};
      final list = await db.similar(a, _tags, sources: sources);
      if (mounted) setState(() => _similar = list);
    } catch (_) {
      if (mounted) setState(() => _similar = const []);
    }
  }

  Widget _followRow(ThemeData theme) {
    final who = [
      for (final ns in const ['artist', 'group', 'series'])
        for (final t in _tags)
          if (t.ns == ns) t,
    ].take(5).toList();
    if (who.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final t in who)
            FilterChip(
              avatar: Icon(store.isFollowed(t) ? Icons.notifications_active : Icons.notifications_none, size: 18),
              label: Text(store.isFollowed(t) ? 'Following ${t.name}' : 'Follow ${t.name}'),
              selected: store.isFollowed(t),
              showCheckmark: false,
              onSelected: (_) => setState(() => store.toggleFollow(t)),
            ),
        ],
      ),
    );
  }

  Widget _similarRow(ThemeData theme) {
    final list = _similar;
    if (list == null || list.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text('More like this', style: theme.textTheme.titleSmall),
        ),
        SizedBox(
          height: 196,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: list.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, i) {
              final x = list[i];
              return SizedBox(
                width: 100,
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => openArticle(context, x),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(height: 142, width: 100, child: Thumbnail(article: x, radius: 8)),
                      const SizedBox(height: 4),
                      Text(x.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Future<void> _findLocal() async {
    if (_similar == null) unawaited(_loadSimilar());
    try {
      final v = await localVersions(a, _tags);
      final vols = await localVolumes(a, _tags);
      if (mounted) {
        setState(() {
          _versions = v;
          _volumes = vols;
        });
      }
    } catch (_) {}
  }

  Future<void> _searchSites() async {
    setState(() => _searchingSites = true);
    try {
      final v = await siteVersions(a, _tags);
      final vols = await localVolumes(a, _tags);
      if (mounted) {
        setState(() {
          _versions = v;
          _volumes = vols;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _searchingSites = false);
    }
  }

  void _openVersions(String lang, List<Article> list) {
    if (list.length == 1) {
      showArticleSheet(context, list.first);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text('${_cap(lang)} versions')),
            for (final v in list)
              ListTile(
                leading: SizedBox(width: 40, height: 56, child: Thumbnail(article: v, radius: 4)),
                title: Text(v.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(store.sourceById(v.sourceId)?.name ?? ''),
                onTap: () {
                  Navigator.pop(ctx);
                  showArticleSheet(context, v);
                },
              ),
          ],
        ),
      ),
    );
  }

  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  Widget _versionsRow(ThemeData theme) {
    final versions = _versions ?? const <String, List<Article>>{};
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 82,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Other languages',
                  style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.outline)),
            ),
          ),
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final e in versions.entries)
                  ActionChip(
                    avatar: Icon(Icons.translate, size: 16, color: namespaceColor('language')),
                    label: Text('${_cap(e.key)}${e.value.length > 1 ? ' · ${e.value.length}' : ''}'),
                    onPressed: () => _openVersions(e.key, e.value),
                  ),
                if (versions.isEmpty && !_searchingSites)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, right: 8),
                    child: Text(_versions == null ? '…' : 'None found yet',
                        style: TextStyle(color: theme.colorScheme.outline)),
                  ),
                _searchingSites
                    ? const Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox(
                            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : TextButton.icon(
                        onPressed: _searchSites,
                        icon: const Icon(Icons.travel_explore, size: 18),
                        label: const Text('Search sites'),
                      ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The series' volumes in order, as small covers; this comic is marked.
  Widget _volumesRow(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 0, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Other volumes',
              style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.outline)),
          const SizedBox(height: 8),
          SizedBox(
            height: 150,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 16),
              itemCount: _volumes.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, i) {
                final v = _volumes[i];
                final current = v.key == a.key;
                final label = current ? 'This one' : (volumeLabel(v.title) ?? v.title);
                return GestureDetector(
                  onTap: current ? null : () => showArticleSheet(context, v),
                  child: SizedBox(
                    width: 84,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              border: current
                                  ? Border.all(color: theme.colorScheme.primary, width: 2)
                                  : null,
                            ),
                            child: Thumbnail(article: v, radius: 5),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                                color: current ? theme.colorScheme.primary : null,
                                fontWeight: current ? FontWeight.w600 : null)),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _verify() async {
    final origin = _verifyOrigin;
    if (origin == null) return;
    if (await verifySite(context, origin)) _load();
  }

  void _viewOnSite() {
    final s = store.sourceById(a.sourceId);
    final url = s == null ? a.url : createEngine(s).siteUrl(a);
    openOnSite(context, url);
  }

  void _searchTag(Tag t) {
    Navigator.of(context).pop();
    searchRequest.value = t.token;
  }

  /// Long press: add the tag to the current search.
  void _addTag(Tag t) {
    Navigator.of(context).pop();
    searchRequest.value = '+ ${t.token}';
  }

  Future<void> _read({int? chapterIndex}) async {
    final chapters = _chapters;
    if (chapters == null || chapters.isEmpty) return;
    var index = chapterIndex ?? 0;
    var page = 0;
    final last = store.lastReadFor(a.key);
    if (chapterIndex == null && last != null) {
      final i = chapters.indexWhere((c) => c.id == last.chapterId);
      if (i >= 0) {
        var resume = true;
        if (store.recordPrompt && last.page > 0) {
          resume = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Record'),
                  content: Text(
                      'You read up to page ${last.page + 1} of ${last.chapterTitle} before. Continue from there?'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Start Over')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Continue')),
                  ],
                ),
              ) ??
              false;
        }
        index = i;
        if (resume) page = last.page;
      }
    }
    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ReaderScreen(
        article: a,
        chapters: chapters,
        index: index,
        initialPage: page,
        languages: [for (final t in _tags) if (t.ns == 'language') t.name],
      ),
    ));
  }

  Future<void> _bookmarkMenu() async {
    final groups = store.groups;
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Add to group')),
            for (final g in groups)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(g.name),
                selected: store.bookmarks[a.key]?.groupId == g.id,
                onTap: () => Navigator.pop(ctx, g.id),
              ),
            if (store.isBookmarked(a.key))
              ListTile(
                leading: const Icon(Icons.bookmark_remove_outlined),
                title: const Text('Remove bookmark'),
                onTap: () => Navigator.pop(ctx, ''),
              ),
          ],
        ),
      ),
    );
    if (choice == null) return;
    if (choice.isEmpty) {
      store.removeBookmark(a.key);
    } else if (store.isBookmarked(a.key)) {
      store.moveBookmark(a.key, choice);
    } else {
      store.addBookmark(a, choice);
    }
    if (mounted) setState(() {});
  }

  void _toggleBookmark() {
    if (store.isBookmarked(a.key)) {
      store.removeBookmark(a.key);
      showSnack(context, '${a.title} has been removed from the bookmark.');
    } else {
      store.addBookmark(a);
      showSnack(context, '${a.title} has been added to bookmarks.');
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = store.sourceById(a.sourceId);
    final artists = [for (final t in _tags) if (t.ns == 'artist') t];
    final last = store.lastReadFor(a.key);
    final chapters = _chapters;
    final isGallery = chapters != null && chapters.length == 1;
    final bookmarked = store.isBookmarked(a.key);

    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 120, height: 172, child: Thumbnail(article: a, radius: 8)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(a.title, style: theme.textTheme.titleLarge),
                  const SizedBox(height: 6),
                  if (artists.isNotEmpty)
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final t in artists)
                          InkWell(
                            onTap: () => _searchTag(t),
                            child: Text(t.name,
                                style: TextStyle(color: namespaceColor('artist'))),
                          ),
                      ],
                    ),
                  const SizedBox(height: 4),
                  Text(source?.name ?? '', style: TextStyle(color: theme.colorScheme.outline)),
                  if (chapters != null && !isGallery)
                    Text('${chapters.length} chapters',
                        style: TextStyle(color: theme.colorScheme.outline)),
                  if (_pageCount != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        children: [
                          Icon(Icons.auto_stories_outlined, size: 16, color: theme.colorScheme.outline),
                          const SizedBox(width: 4),
                          Text('$_pageCount pages',
                              style: TextStyle(color: theme.colorScheme.outline)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: chapters == null || chapters.isEmpty ? null : () => _read(),
                icon: const Icon(Icons.menu_book),
                label: Text(last == null ? 'Read' : 'Continue'),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'Bookmark (hold for groups)',
              onPressed: _toggleBookmark,
              icon: GestureDetector(
                onLongPress: _bookmarkMenu,
                child: Icon(bookmarked ? Icons.bookmark : Icons.bookmark_border),
              ),
            ),
            _downloadButton(),
            IconButton.filledTonal(
              tooltip: 'View on site',
              onPressed: _viewOnSite,
              icon: const Icon(Icons.public),
            ),
            IconButton.filledTonal(
              tooltip: 'Copy link',
              onPressed: () {
                final link = source == null ? a.url : createEngine(source).siteUrl(a);
                Clipboard.setData(ClipboardData(text: link));
                showSnack(context, 'Copied!');
              },
              icon: const Icon(Icons.link),
            ),
          ],
        ),
      ),
      _followRow(theme),
      if (last != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
          child: Text('Last read: ${last.chapterTitle} · page ${last.page + 1}',
              style: theme.textTheme.bodySmall),
        ),
      const SizedBox(height: 12),
    ];

    // Tags by namespace.
    for (final ns in tagNamespaces) {
      final list = [for (final t in _tags) if (t.ns == ns) t];
      if (list.isEmpty) continue;
      children.add(Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 82,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(namespaceLabels[ns] ?? ns,
                    style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.outline)),
              ),
            ),
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final t in list)
                    TagChip(tag: t, onTap: () => _searchTag(t), onLongPress: () => _addTag(t)),
                ],
              ),
            ),
          ],
        ),
      ));
      if (ns == 'language') children.add(_versionsRow(theme));
    }
    if (!_tags.any((t) => t.ns == 'language')) children.add(_versionsRow(theme));

    children.add(const Divider(height: 28));
    if (_volumes.length > 1) children.add(_volumesRow(theme));

    if (_error != null) {
      children.add(Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (_verifyOrigin != null)
                  FilledButton(onPressed: _verify, child: const Text('Verify')),
                FilledButton.tonal(onPressed: _load, child: const Text('Retry')),
                OutlinedButton(onPressed: _viewOnSite, child: const Text('View on site')),
              ],
            ),
          ],
        ),
      ));
    } else if (chapters == null) {
      children.add(const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      ));
    } else if (!isGallery) {
      children.add(Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
        child: Row(
          children: [
            Expanded(child: Text('Chapters', style: theme.textTheme.titleSmall)),
            TextButton.icon(
              onPressed: () => setState(() => _newestFirst = !_newestFirst),
              icon: const Icon(Icons.swap_vert),
              label: Text(_newestFirst ? 'Newest first' : 'Oldest first'),
            ),
          ],
        ),
      ));
      for (var i = 0; i < chapters.length; i++) {
        final idx = _newestFirst ? chapters.length - 1 - i : i;
        final c = chapters[idx];
        final read = store.isRead(a.key, c.id);
        children.add(ListTile(
          dense: true,
          title: Text(c.title,
              style: TextStyle(color: read ? theme.colorScheme.outline : null)),
          trailing: last?.chapterId == c.id
              ? Icon(Icons.bookmark_added, color: theme.colorScheme.primary, size: 20)
              : null,
          onTap: () => _read(chapterIndex: idx),
        ));
      }
    }
    children.add(const SizedBox(height: 16));
    children.add(_similarRow(theme));
    children.add(const SizedBox(height: 24));

    return ListView(controller: widget.controller, children: children);
  }
}
