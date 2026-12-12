import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:file_bridge/file_bridge.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';

import '../indexer.dart';
import '../db.dart';
import '../store.dart';
import '../widgets.dart';
import 'lock_gate.dart';
import 'sources_screen.dart';
import '../net_image.dart';
import '../version.dart';

/// Settings, laid out like Violet's: Theme, Search, Viewer, Bookmark,
/// Database / Indexing, System, Info.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

const _accentChoices = <int, String>{
  0xFF8E6CEF: 'Violet',
  0xFFE0609A: 'Pink',
  0xFFE5534B: 'Red',
  0xFFE08A3C: 'Orange',
  0xFFD4B13F: 'Yellow',
  0xFF5AAE4F: 'Green',
  0xFF2FA39A: 'Teal',
  0xFF4C8FE0: 'Blue',
  0xFF9E9E9E: 'Grey',
};

const _displayNames = <int, String>{
  0: '3 Line Grid View',
  1: '2 Line Grid View',
  2: 'Lined View',
  3: 'Detail View',
  4: 'Ultra Detail View',
};

class _SettingsScreenState extends State<SettingsScreen> {
  String _summary = '';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final s = await indexSummary();
    if (mounted) setState(() => _summary = s);
  }

  Future<void> _choose<T>(String title, Map<T, String> options, T current, void Function(T) set) async {
    final v = await showDialog<T>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(title),
        children: [
          for (final e in options.entries)
            ListTile(
              leading: Icon(e.key == current ? Icons.radio_button_checked : Icons.radio_button_off),
              title: Text(e.value),
              onTap: () => Navigator.pop(ctx, e.key),
            ),
        ],
      ),
    );
    if (v != null) set(v);
  }

  Future<String?> _editText(String title, String help, String initial, {int lines = 3}) async {
    final ctl = TextEditingController(text: initial);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(help),
            const SizedBox(height: 12),
            TextField(controller: ctl, maxLines: lines, autocorrect: false),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    ctl.dispose();
    return v;
  }

  List<String> _tokens(String v) =>
      v.split(RegExp(r'\s+')).where((t) => t.contains(':')).toList();

  Future<void> _accent() async {
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Select a color'),
        content: Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final e in _accentChoices.entries)
              InkWell(
                customBorder: const CircleBorder(),
                onTap: () => Navigator.pop(ctx, e.key),
                child: Tooltip(
                  message: e.value,
                  child: CircleAvatar(
                    radius: 22,
                    backgroundColor: Color(e.key),
                    child: e.key == store.accent ? const Icon(Icons.check, color: Colors.white) : null,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (v != null) store.setAccent(v);
  }

  Future<void> _exportBookmarks() async {
    final json = store.exportBookmarks();
    await Clipboard.setData(ClipboardData(text: json));
    if (mounted) showSnack(context, 'Bookmark Exported! Copied ${store.bookmarks.length} bookmarks to the clipboard.');
  }

  Future<void> _importBookmarks() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final v = await _editText('Import Bookmark', 'Paste the bookmark format!', clip?.text ?? '', lines: 6);
    if (v == null || v.trim().isEmpty) return;
    try {
      final n = store.importBookmarks(v);
      if (mounted) showSnack(context, 'Bookmark Imported! ($n)');
    } catch (_) {
      if (mounted) showSnack(context, 'Failed to import bookmark.');
    }
  }

  Future<void> _clearIndex() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Database Rebuilding'),
        content: const Text(
            'Removes every indexed comic and tag and indexes your sites again from the start. Your sites, bookmarks and record stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Rebuild')),
        ],
      ),
    );
    if (ok != true) return;
    for (final s in store.sources) {
      await indexer.reindex(s);
    }
    await _refresh();
    if (mounted) showSnack(context, 'Rebuilding the database…');
  }

  Future<Directory> _backupDir() async => getApplicationDocumentsDirectory();

  Future<void> _backup() async {
    final text = await store.exportBackup(appVersion);
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final name = 'Spellbook-backup-${now.year}-${two(now.month)}-${two(now.day)}-${two(now.hour)}${two(now.minute)}.json';
    try {
      final dir = await _backupDir();
      final file = File('${dir.path}/$name');
      await file.writeAsString(text);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Backed up'),
          content: Text('Saved as $name.\n\nFind it in the Files app under On My iPhone → Spellbook. '
              'Copy it to iCloud Drive or another device to keep it safe.'),
          actions: [
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                try {
                  if (await FileBridge.export(file.path) && mounted) showSnack(context, 'Backup saved');
                } catch (_) {
                  if (mounted) showSnack(context, "Couldn't open Files");
                }
              },
              child: const Text('Save a copy to…'),
            ),
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: text));
                Navigator.pop(ctx);
                showSnack(context, 'Backup copied as text');
              },
              child: const Text('Also copy as text'),
            ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
          ],
        ),
      );
    } catch (e) {
      Clipboard.setData(ClipboardData(text: text));
      if (mounted) showSnack(context, "Couldn't save the file, so the backup was copied as text instead.");
    }
  }

  Future<void> _restore() async {
    final files = <File>[];
    try {
      final dir = await _backupDir();
      files.addAll(dir.listSync().whereType<File>().where((f) => f.path.toLowerCase().endsWith('.json')));
      files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    } catch (_) {}
    if (!mounted) return;
    final pick = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Restore from')),
            ListTile(
              leading: const Icon(Icons.folder_open),
              title: const Text('Choose a file…'),
              subtitle: const Text('Any backup in Files, iCloud Drive or elsewhere'),
              onTap: () => Navigator.pop(ctx, '__pick__'),
            ),
            for (final f in files)
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(f.uri.pathSegments.last),
                onTap: () => Navigator.pop(ctx, f.path),
              ),
            if (files.isEmpty)
              const ListTile(
                title: Text('No backups found in Files → On My iPhone → Spellbook'),
                subtitle: Text('Put a backup file there, or copy its text and use Paste below.'),
              ),
            ListTile(
              leading: const Icon(Icons.content_paste),
              title: const Text('Paste copied backup text'),
              onTap: () => Navigator.pop(ctx, ''),
            ),
          ],
        ),
      ),
    );
    if (pick == null || !mounted) return;
    String? text;
    if (pick == '__pick__') {
      try {
        text = await FileBridge.pickText();
      } catch (_) {
        if (mounted) showSnack(context, "Couldn't read that file.");
        return;
      }
      if (text == null) return; // cancelled
    } else if (pick.isEmpty) {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } else {
      try {
        text = await File(pick).readAsString();
      } catch (_) {}
    }
    if (!mounted) return;
    if (text == null || text.trim().isEmpty) {
      showSnack(context, 'Nothing to restore.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restore this backup?'),
        content: const Text('Your current bookmarks, history, sites, follows, settings and sigil are replaced by the backup. '
            'Your comic library and downloads stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Restore')),
        ],
      ),
    );
    if (ok != true) return;
    final done = await store.importBackup(text);
    if (mounted) showSnack(context, done ? 'Restored, including your sites. Close and reopen Spellbook to finish.' : "That isn't a Spellbook backup.");
  }

  static String _count(int n) {
    final str = n.toString();
    final b = StringBuffer();
    for (var i = 0; i < str.length; i++) {
      if (i > 0 && (str.length - i) % 3 == 0) b.write(',');
      b.write(str[i]);
    }
    return b.toString();
  }

  Future<void> _exportLibrary() async {
    try {
      final path = await db.libraryFileForExport();
      if (await FileBridge.export(path) && mounted) showSnack(context, 'Library saved');
    } catch (_) {
      if (mounted) showSnack(context, "Couldn't save the library.");
    }
  }

  Future<void> _restoreLibrary() async {
    final (bytes, comics) = await db.libraryStats();
    if (!mounted) return;
    final gb = (bytes / (1 << 30)).toStringAsFixed(bytes > (1 << 30) ? 2 : 3);
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restore library'),
        content: SingleChildScrollView(
          child: Text('This app already has a library of ${_count(comics)} comics ($gb GB). It\'s the '
              'spellbook_v5.db in this app\'s own folder in Files. That one is in use and can\'t be picked '
              '(iOS keeps the Open button from working on it).\n\n'
              'To bring in a library from another install or from iCloud Drive, pick its spellbook_v5.db, plus the '
              'spellbook_v5.db-wal next to it if there is one. It replaces this app\'s comics. Bookmarks, history and '
              'settings are in your backup, not here.\n\n'
              'Close the other copy of Spellbook first, and keep about as much free space as the file\'s size.\n\n'
              'If Open does nothing (this happens inside LiveContainer), copy the files with the Files app '
              'instead, with both copies of Spellbook closed: put spellbook_v5.db and spellbook_v5.db-wal in '
              'this app\'s folder in place of its own (delete its spellbook_v5.db-shm), then open Spellbook.'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Choose file…')),
        ],
      ),
    );
    if (go != true) return;
    final dir = await db.incomingDir();
    List<String>? picked;
    var copying = true;
    if (!mounted) return;
    // Copying a few GB takes a little while.
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(children: const [
            SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.6)),
            SizedBox(width: 16),
            Expanded(child: Text('Copying the library…')),
          ]),
        ),
      ),
    ).then((_) => copying = false));
    void closeProgress() {
      if (copying && mounted) Navigator.of(context, rootNavigator: true).pop();
    }

    try {
      picked = await FileBridge.pickFiles(dir);
    } catch (e) {
      closeProgress();
      if (mounted) showSnack(context, "Couldn't copy that file: $e");
      return;
    }
    if (picked == null || picked.isEmpty) {
      closeProgress();
      return;
    }
    // The library is the big file; a "-wal" file picked with it holds its
    // last changes and goes alongside.
    picked.sort((a, b) => File(b).lengthSync().compareTo(File(a).lengthSync()));
    final path = '$dir/restore_library.db';
    for (final ext in ['', '-wal', '-shm', '-journal']) {
      final f = File('$path$ext');
      if (f.existsSync()) f.deleteSync();
    }
    File(picked.first).renameSync(path);
    for (final other in picked.skip(1)) {
      if (other.endsWith('-wal.incoming')) {
        File(other).renameSync('$path-wal');
      } else {
        File(other).deleteSync();
      }
    }
    closeProgress();
    if (!mounted) return;
    final n = await AppDb.libraryComics(path);
    if (!mounted) return;
    if (n == null) {
      for (final ext in ['', '-wal', '-shm']) {
        try {
          File('$path$ext').deleteSync();
        } catch (_) {}
      }
      showSnack(context, "That isn't a Spellbook library. Pick the large spellbook_v5.db file.");
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Replace your library?'),
        content: Text('The chosen library has about $n comics. Your current library is replaced by it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Replace')),
        ],
      ),
    );
    if (ok != true) {
      try {
        File(path).deleteSync();
      } catch (_) {}
      return;
    }
    try {
      await db.replaceLibrary(path);
      store.ftsReady = false;
      store.ratingsAt = '';
    } catch (e) {
      if (mounted) showSnack(context, "Couldn't restore the library: $e");
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Library restored'),
        content: const Text('Close Spellbook completely and open it again. It then rebuilds the search index '
            '(a minute or two) and everything is back.'),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  Future<void> _toggleLock(bool on) async {
    if (on) {
      if (!store.hasLockSequence) {
        final seq = await recordSigil(context);
        if (seq == null) return;
        store.setLockSequence(seq);
      }
      store.setLockEnabled(true);
      if (mounted) showSnack(context, 'Spellbook is sealed');
    } else {
      if (!await verifySigil(context)) return;
      store.setLockEnabled(false);
    }
  }

  Future<void> _changeSigil() async {
    if (!await verifySigil(context) || !mounted) return;
    final seq = await recordSigil(context);
    if (seq == null) return;
    store.setLockSequence(seq);
    if (mounted) showSnack(context, 'New sigil saved');
  }

  Future<void> _changeIncantation() async {
    if (!await verifySigil(context) || !mounted) return;
    final words = await askNewIncantation(context);
    if (words == null) return;
    store.setIncantation(words);
    if (mounted) showSnack(context, 'New incantation saved');
  }

  Widget _header(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 22, 16, 4),
        child: Text(t,
            style: TextStyle(
                color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600)),
      );

  Widget _switch(IconData icon, String title, String? subtitle, bool value, void Function(bool) set) =>
      SwitchListTile(
        secondary: Icon(icon),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle),
        value: value,
        onChanged: set,
      );

  @override
  Widget build(BuildContext context) {
    const themes = {'dark': 'Dark Mode', 'light': 'Light Mode', 'system': 'Use System Theme'};
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: ListView(
          children: [
            _header('Theme'),
            ListTile(
              leading: const Icon(Icons.dark_mode_outlined),
              title: const Text('Theme'),
              subtitle: Text(themes[store.themeMode] ?? 'Dark Mode'),
              onTap: () => _choose<String>('Theme', themes, store.themeMode, store.setThemeMode),
            ),
            _switch(Icons.contrast, 'Black Mode', 'Pure black background in dark mode',
                store.blackMode, store.setBlackMode),
            ListTile(
              leading: Icon(Icons.palette_outlined, color: Color(store.accent)),
              title: const Text('Color Setting'),
              subtitle: Text(_accentChoices[store.accent] ?? 'Custom'),
              onTap: _accent,
            ),

            _header('Search'),
            ListTile(
              leading: const Icon(Icons.local_offer_outlined),
              title: const Text('Default Tag'),
              subtitle: Text(store.defaultTag.isEmpty
                  ? 'None. Added to every search, e.g. language:english'
                  : 'Current Tag: ${store.defaultTag}'),
              onTap: () async {
                final v = await _editText('Default Tag',
                    'This setting is a search term setting. It is added to every search. Example: language:english -tag:gore',
                    store.defaultTag);
                if (v != null) store.setDefaultTag(v);
              },
            ),
            ListTile(
              leading: const Icon(Icons.block),
              title: const Text('Excluded Tags'),
              subtitle: Text(store.excludedTags.isEmpty ? 'None' : store.excludedTags.join(' ')),
              onTap: () async {
                final v = await _editText('Excluded Tags',
                    'Comics with any of these tags never show up. Write them like in search: tag:horror female:guro',
                    store.excludedTags.join(' '));
                if (v != null) store.setExcludedTags(_tokens(v));
              },
            ),
            ListTile(
              leading: const Icon(Icons.blur_on),
              title: const Text('Blurred Tags'),
              subtitle: Text(store.blurredTags.isEmpty ? 'None' : store.blurredTags.join(' ')),
              onTap: () async {
                final v = await _editText('Blurred Tags',
                    'Covers of comics with these tags are blurred in lists. Example: tag:gore',
                    store.blurredTags.join(' '));
                if (v != null) store.setBlurredTags(_tokens(v));
              },
            ),
            ListTile(
              leading: const Icon(Icons.grid_view),
              title: const Text('How To Display Search Results'),
              subtitle: Text(_displayNames[store.displayMode] ?? ''),
              onTap: () => _choose<int>('How To Display Search Results', _displayNames,
                  store.displayMode, store.setDisplayMode),
            ),
            _switch(Icons.menu_book_outlined, 'Comics Only',
                'Skip picture sets (image sets, CG sets, cosplay, photo albums) when indexing and searching',
                store.comicsOnly, (v) => store.setBool('comicsOnly', v)),
            _switch(Icons.filter_none, 'Hide Duplicates',
                'Show a comic once when several sites (or several listings) have the same one',
                store.hideDuplicates, (v) => store.setBool('hideDuplicates', v)),
            _switch(Icons.travel_explore, 'Search on Web',
                'Also search the sites themselves and add what they find to the database',
                store.webSearch, store.setWebSearch),

            _header('Websites'),
            if (store.sources.isEmpty)
              const ListTile(
                leading: Icon(Icons.public_off),
                title: Text('No sites yet'),
                subtitle: Text('Add sites in the Sources tab.'),
              ),
            for (final s in store.sources)
              SwitchListTile(
                secondary: CircleAvatar(
                  radius: 14,
                  child: Text(s.name.isEmpty ? '?' : s.name[0].toUpperCase(),
                      style: const TextStyle(fontSize: 13)),
                ),
                title: Text(s.name),
                subtitle: Text(s.enabled ? '${s.host} · searched and indexed' : '${s.host} · off'),
                value: s.enabled,
                onChanged: (v) {
                  s.enabled = v;
                  store.saveSources();
                  if (v) indexer.run(s);
                },
              ),

            _header('Viewer'),
            ListTile(
              leading: const Icon(Icons.chrome_reader_mode_outlined),
              title: const Text('Viewer Type'),
              subtitle: Text(store.viewer == 'book' ? 'Book View' : 'Scroll View'),
              onTap: () => _choose<String>('Viewer Type',
                  const {'scroll': 'Scroll View', 'book': 'Book View'}, store.viewer, store.setViewer),
            ),
            _switch(Icons.swap_horiz, 'Read Right To Left', 'Book View only', store.rtl, store.setRtl),
            _switch(Icons.animation, 'Use Animation Moving Page', null, store.pageAnimation,
                (v) => store.setBool('pageAnimation', v)),
            _switch(Icons.touch_app_outlined, 'Enable Overlay Buttons',
                'Tap the left or right side of the screen to turn pages (Book View)',
                store.tapZones, (v) => store.setBool('tapZones', v)),
            _switch(Icons.format_list_numbered, 'Show Page Number Indicator', null,
                store.showPageNumber, (v) => store.setBool('showPageNumber', v)),
            _switch(Icons.linear_scale, 'Show Slider', 'In the top bar, Book View',
                store.showSlider, (v) => store.setBool('showSlider', v)),
            _switch(Icons.view_day_outlined, 'Add Padding to Webtoon Viewer', null,
                store.webtoonPadding, (v) => store.setBool('webtoonPadding', v)),
            _switch(Icons.restore, 'Show move to latest read page message', null,
                store.recordPrompt, store.setRecordPrompt),

            _header('Following'),
            if (store.follows.isEmpty)
              const ListTile(
                leading: Icon(Icons.notifications_none),
                title: Text('Not following anyone yet'),
                subtitle: Text('Tap Follow on a comic\'s artist, group or series'),
              )
            else
              for (final t in store.follows)
                ListTile(
                  leading: const Icon(Icons.notifications_active_outlined),
                  title: Text(t.name),
                  subtitle: Text(t.ns),
                  trailing: IconButton(
                    tooltip: 'Unfollow',
                    icon: const Icon(Icons.close),
                    onPressed: () => store.toggleFollow(t),
                  ),
                ),

            _header('Backup'),
            ListTile(
              leading: const Icon(Icons.save_alt),
              title: const Text('Back up now'),
              subtitle: const Text('Bookmarks, history, sites, follows, settings and your sigil, saved to Files'),
              onTap: _backup,
            ),
            ListTile(
              leading: const Icon(Icons.restore),
              title: const Text('Restore'),
              subtitle: const Text('Choose a backup file from Files or iCloud Drive, or paste copied text'),
              onTap: _restore,
            ),

            ListTile(
              leading: const Icon(Icons.inventory_2_outlined),
              title: const Text('Export library…'),
              subtitle: const Text('Save a copy of all your indexed comics (large) to move to another install'),
              onTap: _exportLibrary,
            ),
            ListTile(
              leading: const Icon(Icons.move_to_inbox_outlined),
              title: const Text('Restore library…'),
              subtitle: const Text('Use a library file (spellbook_v5.db) instead of downloading indexes again'),
              onTap: _restoreLibrary,
            ),

            _header('Sigil Lock'),
            _switch(Icons.lock_outline, 'Lock Spellbook', 'Trace your sigil when the app opens, or after a minute away',
                store.lockEnabled, _toggleLock),
            ListTile(
              leading: const Icon(Icons.auto_awesome_outlined),
              title: const Text('Change Sigil'),
              subtitle: Text(store.hasLockSequence ? 'The points you touch to unlock' : 'Not set yet'),
              onTap: _changeSigil,
            ),
            ListTile(
              leading: const Icon(Icons.record_voice_over_outlined),
              title: const Text('Change Incantation'),
              subtitle: const Text('Typed at the centre gem instead of tracing'),
              onTap: _changeIncantation,
            ),

            _header('Bookmark'),
            ListTile(
              leading: const Icon(Icons.upload_outlined),
              title: const Text('Export Bookmark'),
              subtitle: const Text('Copies your bookmarks and groups to the clipboard'),
              onTap: _exportBookmarks,
            ),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('Import Bookmark'),
              subtitle: const Text('Import in JSON'),
              onTap: _importBookmarks,
            ),

            _header('Database'),
            ListTile(
              leading: const Icon(Icons.storage_outlined),
              title: const Text('Database'),
              subtitle: Text(_summary.isEmpty ? '…' : _summary),
              onTap: _refresh,
            ),
            ListTile(
              leading: const Icon(Icons.speed),
              title: const Text('Number of Threads'),
              subtitle: Text('${store.concurrency} simultaneous requests per site while indexing'),
              onTap: () => _choose<int>('Number of Threads', const {1: '1', 2: '2', 3: '3', 4: '4'},
                  store.concurrency, store.setConcurrency),
            ),
            ListTile(
              leading: const Icon(Icons.restart_alt),
              title: const Text('Database Rebuilding'),
              onTap: _clearIndex,
            ),

            _header('System'),
            ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: const Text('Cache'),
              subtitle: const Text('Clear saved covers and pages'),
              onTap: () async {
                await imageFetcher.clearCache();
                if (!context.mounted) return;
                PaintingBinding.instance.imageCache.clear();
                PaintingBinding.instance.imageCache.clearLiveImages();
                showSnack(context, 'Cache cleared.');
              },
            ),

            _header('Info'),
            const ListTile(
              leading: Icon(Icons.auto_stories_outlined),
              title: Text('Spellbook $appVersion'),
              subtitle: Text('Inspired by Violet. Indexing runs while the app is open and continues next time.'),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
