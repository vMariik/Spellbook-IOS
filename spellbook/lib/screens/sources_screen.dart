import 'dart:async';

import 'package:flutter/material.dart';

import '../db.dart';
import '../engine/detect.dart';
import '../indexer.dart';
import '../models.dart';
import '../net.dart';
import '../packs.dart';
import '../store.dart';
import '../widgets.dart';
import 'site_browser.dart';

String _n(int v) {
  final s = v.toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

/// The sites the app indexes. Adding one only needs its address.
class SourcesScreen extends StatelessWidget {
  const SourcesScreen({super.key});

  Future<void> _add(BuildContext context) async {
    final ctl = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add URL'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          autocorrect: false,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'Site address',
            hintText: 'example.com',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Add')),
        ],
      ),
    );
    ctl.dispose();
    if (url == null || url.trim().isEmpty || !context.mounted) return;
    await _detectAndAdd(context, url);
  }

  Future<void> _detectAndAdd(BuildContext context, String url, {bool afterVerify = false}) async {

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
            SizedBox(width: 20),
            Expanded(child: Text('Checking the site…')),
          ],
        ),
      ),
    );
    try {
      final r = await detectSite(url);
      if (!context.mounted) return;
      Navigator.of(context).pop(); // progress dialog
      if (store.sources.any((s) => normalizeHost(s.url) == normalizeHost(r.source.url))) {
        showSnack(context, '${r.source.name} is already added.');
        return;
      }
      store.addSource(r.source);
      final tagCount = r.sample?.tags.length ?? r.firstPage.first.tags.length;
      final chapterCount = r.sample?.chapters.length;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Added ${r.source.name}'),
          content: Text(
            'Found ${r.firstPage.length} comics on the first page'
            '${chapterCount != null ? ', and ${r.firstPage.first.title} has $chapterCount chapter${chapterCount == 1 ? '' : 's'} and $tagCount tags' : ''}.\n\n'
            'The app is now indexing every comic on the site and reading their tags. '
            'You can search right away; results grow as it goes. Indexing runs while the app is open.',
          ),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );
      indexer.run(r.source);
    } catch (e) {
      if (!context.mounted) return;
      Navigator.of(context).pop();
      if (e is CloudflareException && !afterVerify) {
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Browser check needed'),
            content: const Text(
                'This site checks that visitors use a real browser. Open it once, pass the check '
                '(sometimes you tap a box), and the app will continue by itself.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Verify')),
            ],
          ),
        );
        if (go == true && context.mounted && await verifySite(context, e.origin) && context.mounted) {
          await _detectAndAdd(context, url, afterVerify: true);
        }
        return;
      }
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text("Couldn't add this site"),
          content: Text(friendlyError(e)),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );
    }
  }

  Future<void> _menu(BuildContext context, SourceConfig s) async {
    final st = indexer.statusOf(s.id);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(s.name), subtitle: Text(s.url)),
            ListTile(
              leading: const Icon(Icons.download_for_offline_outlined),
              title: const Text('Download ready-made index'),
              subtitle: const Text('Get the whole catalog at once instead of indexing page by page'),
              onTap: () => Navigator.pop(ctx, 'pack'),
            ),
            ListTile(
              leading: const Icon(Icons.sync),
              title: const Text('Update now'),
              subtitle: const Text('Look for new comics and finish reading tags'),
              onTap: () => Navigator.pop(ctx, 'update'),
            ),
            if (st.running)
              ListTile(
                leading: const Icon(Icons.pause),
                title: const Text('Pause indexing'),
                onTap: () => Navigator.pop(ctx, 'pause'),
              )
            else if (st.phase == 'paused')
              ListTile(
                leading: const Icon(Icons.play_arrow),
                title: const Text('Resume indexing'),
                onTap: () => Navigator.pop(ctx, 'resume'),
              ),
            ListTile(
              leading: const Icon(Icons.verified_user_outlined),
              title: const Text('Verify in browser'),
              subtitle: const Text('Pass the site\'s browser check, then continue indexing'),
              onTap: () => Navigator.pop(ctx, 'verify'),
            ),
            ListTile(
              leading: const Icon(Icons.public),
              title: const Text('Open site'),
              onTap: () => Navigator.pop(ctx, 'open'),
            ),
            ListTile(
              leading: const Icon(Icons.restart_alt),
              title: const Text('Re-index from scratch'),
              onTap: () => Navigator.pop(ctx, 'reindex'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete site'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case 'pack':
        await _downloadPack(context, s);
      case 'update':
        indexer.update(s);
      case 'pause':
        indexer.pause(s);
      case 'resume':
        indexer.resume(s);
      case 'reindex':
        indexer.reindex(s);
      case 'verify':
        if (await verifySite(context, st.verifyOrigin ?? _originOf(s.url))) indexer.update(s);
      case 'open':
        await openOnSite(context, s.url);
      case 'rename':
        await _rename(context, s);
      case 'delete':
        await _delete(context, s);
    }
  }

  Future<void> _downloadPack(BuildContext context, SourceConfig s) async {
    List<PackInfo> packs;
    try {
      packs = await packsFor(s);
    } catch (e) {
      if (!context.mounted) return;
      _message(context, 'Ready-made index', friendlyError(e));
      return;
    }
    if (!context.mounted) return;
    if (packs.isEmpty) {
      _message(context, 'Ready-made index',
          "There isn't a ready-made index for ${s.name} yet. It keeps indexing on the phone as usual.");
      return;
    }
    final installed = {...((s.profile['packInstalled'] as List?) ?? const []).map((e) => '$e')};
    final picked = <String>{
      for (final pk in packs)
        if (packs.length == 1 || pk.recommended) pk.id,
    };
    final chosen = await showModalBottomSheet<List<PackInfo>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final size = packs.where((pk) => picked.contains(pk.id)).fold<int>(0, (n, pk) => n + pk.bytes);
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                  child: Text('Ready-made index for ${s.name}',
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    'Made ${_ago(packs.first.created)}. Spellbook adds anything newer by itself afterwards. '
                    'Use Wi-Fi for big downloads.',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final pk in packs)
                        CheckboxListTile(
                          value: picked.contains(pk.id),
                          onChanged: (v) => setSheet(() => v == true ? picked.add(pk.id) : picked.remove(pk.id)),
                          title: Text(pk.label.isEmpty ? s.name : pk.label),
                          subtitle: Text('${_n(pk.comics)} comics · ${pk.size}'
                              '${installed.contains(pk.id) ? ' · already downloaded' : ''}'),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: picked.isEmpty
                          ? null
                          : () => Navigator.pop(ctx, [for (final pk in packs) if (picked.contains(pk.id)) pk]),
                      icon: const Icon(Icons.download),
                      label: Text('Download ${size == 0 ? '' : '(${PackInfo({'id': '', 'host': '', 'bytes': size}).size})'}'),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (chosen == null || chosen.isEmpty || !context.mounted) return;
    final stage = ValueNotifier<(String, double)>(('Starting', 0));
    var dialogOpen = true;
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Ready-made index'),
          content: ValueListenableBuilder<(String, double)>(
            valueListenable: stage,
            builder: (_, v, __) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(v.$1),
                const SizedBox(height: 12),
                LinearProgressIndicator(value: v.$1.startsWith('Downloading') ? v.$2 : null),
                const SizedBox(height: 8),
                const Text('Keep Spellbook open until this finishes.', style: TextStyle(fontSize: 12)),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() => dialogOpen = false));
    String result;
    try {
      final added = await installPacks(s, chosen, (t, f) => stage.value = (t, f));
      notePack(s, {...packs.where((pk) => installed.contains(pk.id)), ...chosen}.toList());
      result = 'Added ${_n(added)} comics to ${s.name}. It\'s now checking the site for anything newer.';
    } catch (e) {
      result = 'The download didn\'t finish: ${friendlyError(e)}\nNothing was lost; you can try again.';
    }
    if (context.mounted && dialogOpen) Navigator.of(context, rootNavigator: true).pop();
    if (context.mounted) _message(context, 'Ready-made index', result);
  }

  static String _n(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inDays >= 2) return '${d.inDays} days ago';
    if (d.inHours >= 2) return '${d.inHours} hours ago';
    return 'today';
  }

  void _message(BuildContext context, String title, String text) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  Future<void> _rename(BuildContext context, SourceConfig s) async {
    final ctl = TextEditingController(text: s.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename'),
        content: TextField(controller: ctl, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('OK')),
        ],
      ),
    );
    ctl.dispose();
    if (name != null && name.trim().isNotEmpty) {
      s.name = name.trim();
      store.saveSources();
    }
  }

  Future<void> _delete(BuildContext context, SourceConfig s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${s.name}?'),
        content: const Text(
            'Its indexed comics and tags are removed from the app. Bookmarks stay but can\'t be opened until you add the site again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    store.removeSource(s.id);
    await indexer.forget(s.id);
  }

  String _statusLine(SourceConfig s) {
    final st = indexer.statusOf(s.id);
    final total = _n(st.total);
    switch (st.phase) {
      case 'listing':
        return 'Finding comics… $total so far';
      case 'tags':
        return 'Reading tags… ${_n(st.detailed)} / $total';
      case 'paused':
        return 'Paused · $total comics';
      case 'error':
        return '$total comics · ${st.error ?? 'Error'}';
      default:
        if (s.engine == 'mangadex' || st.detailed >= st.total) return 'Up to date · $total comics';
        return '$total comics · tags for ${_n(st.detailed)}';
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([store, indexer]),
      builder: (context, _) {
        final sources = store.sources;
        final theme = Theme.of(context);
        return Scaffold(
          appBar: AppBar(title: const Text('Sources')),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () => _add(context),
            icon: const Icon(Icons.add_link),
            label: const Text('Add site'),
          ),
          body: sources.isEmpty
              ? EmptyMessage(
                  icon: Icons.public,
                  text: 'Add a comic site by its address.\n'
                      'The app finds every comic on it and reads their tags, so you can search them all.',
                  action: FilledButton.icon(
                    onPressed: () => _add(context),
                    icon: const Icon(Icons.add_link),
                    label: const Text('Add site'),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 96),
                  itemCount: sources.length + 1,
                  itemBuilder: (_, row) {
                    if (row == 0) {
                      final busy = store.enabledSources.where((x) => indexer.isRunning(x.id)).length;
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        child: FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                          onPressed: busy == store.enabledSources.length
                              ? null
                              : () {
                                  final n = indexer.updateAll();
                                  showSnack(context,
                                      n == 0 ? 'Every site is already updating.' : 'Checking $n ${n == 1 ? 'site' : 'sites'} for new comics…');
                                },
                          icon: const Icon(Icons.sync),
                          label: Text(busy == 0
                              ? 'Update all sites'
                              : 'Update all sites  ·  $busy running'),
                        ),
                      );
                    }
                    final i = row - 1;
                    final s = sources[i];
                    final st = indexer.statusOf(s.id);
                    final progress = st.phase == 'tags' && st.total > 0
                        ? st.detailed / st.total
                        : (st.phase == 'listing' ? null : -1.0);
                    return Column(
                      children: [
                        ListTile(
                          leading: CircleAvatar(
                            child: Text(s.name.isEmpty ? '?' : s.name[0].toUpperCase()),
                          ),
                          title: Text(s.name),
                          subtitle: Text(
                            '${s.host} · ${s.engineLabel}\n${_statusLine(s)}',
                            style: TextStyle(
                              color: st.phase == 'error' ? theme.colorScheme.error : null,
                            ),
                          ),
                          isThreeLine: true,
                          onTap: () => _menu(context, s),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Remove site',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _delete(context, s),
                              ),
                              Switch(
                                value: s.enabled,
                                onChanged: (v) {
                                  s.enabled = v;
                                  store.saveSources();
                                  if (v) indexer.run(s);
                                },
                              ),
                            ],
                          ),
                        ),
                        if (!hasPack(s))
                          FutureBuilder<List<PackInfo>>(
                            future: availablePacks().catchError((_) => <PackInfo>[]),
                            builder: (context, snap) {
                              final host = normalizeHost(s.url);
                              final match = (snap.data ?? const <PackInfo>[])
                                  .where((pk) => host == pk.host || host.endsWith('.${pk.host}'))
                                  .toList();
                              if (match.isEmpty) return const SizedBox.shrink();
                              final comics = match.fold<int>(0, (n, pk) => n + pk.comics);
                              return Padding(
                                padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: FilledButton.tonalIcon(
                                    onPressed: () => _downloadPack(context, s),
                                    icon: const Icon(Icons.download_for_offline_outlined, size: 18),
                                    label: Text('Get ready-made index (${_n(comics)} comics)'),
                                  ),
                                ),
                              );
                            },
                          ),
                        if (progress != -1.0)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: LinearProgressIndicator(value: progress),
                          ),
                      ],
                    );
                  },
                ),
        );
      },
    );
  }
}

String _originOf(String url) {
  final u = Uri.parse(url);
  return '${u.scheme}://${u.authority}';
}

String normalizeHost(String url) {
  final h = Uri.tryParse(url)?.host ?? url;
  return h.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
}

/// Total index size, for the settings page.
Future<String> indexSummary() async {
  final t = await db.totals();
  return '${_n(t['articles'] ?? 0)} comics · ${_n(t['tags'] ?? 0)} different tags';
}
