import 'package:flutter/material.dart';

import '../downloads.dart';
import '../models.dart';
import '../store.dart';
import '../widgets.dart';

/// Bookmarks in groups, like Violet's bookmark page.
class BookmarkScreen extends StatefulWidget {
  const BookmarkScreen({super.key});

  @override
  State<BookmarkScreen> createState() => _BookmarkScreenState();
}

class _BookmarkScreenState extends State<BookmarkScreen> {
  String? _group; // null = all

  Future<String?> _askName(String title, [String initial = '']) {
    final ctl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('OK')),
        ],
      ),
    );
  }

  Future<void> _newGroup() async {
    final name = await _askName('New Group');
    if (name != null && name.trim().isNotEmpty) store.addGroup(name.trim());
  }

  Future<void> _groupMenu(BookmarkGroup g) async {
    if (g.id == defaultGroupId) {
      showSnack(context, 'The default group cannot be modified.');
      return;
    }
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete group'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') {
      final name = await _askName('Modify Group', g.name);
      if (name != null && name.trim().isNotEmpty) store.renameGroup(g.id, name.trim());
    } else if (action == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Delete ${g.name}?'),
          content: const Text('Deleted groups cannot be recovered. All bookmarks in the group are also deleted.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
          ],
        ),
      );
      if (ok == true) {
        if (_group == g.id) _group = null;
        store.deleteGroup(g.id);
      }
    }
  }

  static const _savedGroup = '__downloaded__';

  Future<void> _savedMenu(Article a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove download?'),
        content: Text('Delete the saved pages of ${a.title} from your phone?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) await downloads.remove(a.key);
  }

  Future<void> _itemMenu(Article a) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text(a.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
            for (final g in store.groups)
              ListTile(
                leading: const Icon(Icons.drive_file_move_outline),
                title: Text('Move to ${g.name}'),
                onTap: () => Navigator.pop(ctx, g.id),
              ),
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
    } else {
      store.moveBookmark(a.key, choice);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([store, downloads]),
      builder: (context, _) {
        final all = store.bookmarks.values.toList()
          ..sort((x, y) => y.addedAt.compareTo(x.addedAt));
        final saved = downloads.saved.values.toList()..sort((x, y) => y.savedAt.compareTo(x.savedAt));
        final showSaved = _group == _savedGroup;
        final items = showSaved
            ? [for (final c in saved) c.article]
            : [
                for (final b in all)
                  if (_group == null || b.groupId == _group) b.article,
              ];
        return Scaffold(
          appBar: AppBar(
            title: const Text('Bookmark'),
            actions: [
              IconButton(
                tooltip: 'New Group',
                icon: const Icon(Icons.create_new_folder_outlined),
                onPressed: _newGroup,
              ),
            ],
          ),
          body: Column(
            children: [
              SizedBox(
                height: 46,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ChoiceChip(
                        label: Text('All (${all.length})'),
                        selected: _group == null,
                        onSelected: (_) => setState(() => _group = null),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ChoiceChip(
                        avatar: const Icon(Icons.download_done, size: 18),
                        label: Text('Downloaded (${saved.length})'),
                        selected: showSaved,
                        onSelected: (_) => setState(() => _group = _savedGroup),
                      ),
                    ),
                    for (final g in store.groups)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: GestureDetector(
                          onLongPress: () => _groupMenu(g),
                          child: ChoiceChip(
                            label: Text('${g.name} (${all.where((b) => b.groupId == g.id).length})'),
                            selected: _group == g.id,
                            onSelected: (_) => setState(() => _group = g.id),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: items.isEmpty
                    ? EmptyMessage(
                        icon: showSaved ? Icons.download_outlined : Icons.bookmark_border,
                        text: showSaved
                            ? 'Nothing downloaded yet.\nTap the download button on a comic to read it offline.'
                            : 'Bookmark is empty!\nTap the bookmark button on a comic to add it.',
                      )
                    : articleView(
                        items: items,
                        mode: store.displayMode,
                        onLongPress: showSaved ? _savedMenu : _itemMenu,
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
