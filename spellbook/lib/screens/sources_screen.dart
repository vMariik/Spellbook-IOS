import 'package:flutter/material.dart';

import '../db.dart';
import '../engine/detect.dart';
import '../indexer.dart';
import '../models.dart';
import '../net.dart';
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
                  itemCount: sources.length,
                  itemBuilder: (_, i) {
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
                          trailing: Switch(
                            value: s.enabled,
                            onChanged: (v) {
                              s.enabled = v;
                              store.saveSources();
                              if (v) indexer.run(s);
                            },
                          ),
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
