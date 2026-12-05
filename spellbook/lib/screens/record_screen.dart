import 'package:flutter/material.dart';

import '../store.dart';
import '../widgets.dart';

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  if (d.inDays < 30) return '${d.inDays} d ago';
  return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}

/// Read record: everything opened, newest first.
class RecordScreen extends StatelessWidget {
  const RecordScreen({super.key});

  Future<void> _clear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear record?'),
        content: const Text('This removes your whole read record. Bookmarks stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear')),
        ],
      ),
    );
    if (ok == true) store.clearHistory();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final items = store.history;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Read Record'),
            actions: [
              if (items.isNotEmpty)
                IconButton(
                  tooltip: 'Clear',
                  icon: const Icon(Icons.delete_sweep_outlined),
                  onPressed: () => _clear(context),
                ),
            ],
          ),
          body: items.isEmpty
              ? const EmptyMessage(icon: Icons.history, text: 'Viewed comics are recorded here.')
              : ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (_, i) {
                    final h = items[i];
                    return ListTile(
                      leading: SizedBox(width: 44, height: 62, child: Thumbnail(article: h.article, radius: 4)),
                      title: Text(h.article.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        '${h.chapterTitle} · page ${h.page + 1} · ${_ago(h.readAt)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => store.removeHistory(h.article.key),
                      ),
                      onTap: () => openArticle(context, h.article),
                    );
                  },
                ),
        );
      },
    );
  }
}
