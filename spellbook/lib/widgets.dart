import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'db.dart';
import 'engine/engine.dart';
import 'models.dart';
import 'screens/article_sheet.dart';
import 'net_image.dart';
import 'store.dart';

Map<String, String> imageHeadersFor(String sourceId) {
  final s = store.sourceById(sourceId);
  return s == null ? const {} : createEngine(s).imageHeaders;
}

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Tag chip colours by namespace (Violet colours female/male tags; here
/// each namespace gets its own).
Color namespaceColor(String ns) => switch (ns) {
      'artist' => const Color(0xFFE08A3C),
      'group' => const Color(0xFF2FA39A),
      'series' => const Color(0xFF5AAE4F),
      'character' => const Color(0xFF8E7CC3),
      'female' => const Color(0xFFE0609A),
      'male' => const Color(0xFF4C8FE0),
      'uploader' => const Color(0xFF6D8A96),
      'type' => const Color(0xFF7E6BD6),
      'language' => const Color(0xFF9C7A5B),
      _ => const Color(0xFF8A8A96),
    };

class TagChip extends StatelessWidget {
  const TagChip({super.key, required this.tag, this.onTap, this.onLongPress, this.small = false, this.count});
  final Tag tag;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool small;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final color = namespaceColor(tag.ns);
    final label = tag.ns == 'tag' ? tag.name : '${tag.ns}:${tag.name}';
    return Material(
      color: color.withAlpha(46),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(small ? 6 : 8),
        side: BorderSide(color: color.withAlpha(140), width: 0.8),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(small ? 6 : 8),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: small ? 6 : 10, vertical: small ? 2 : 6),
          child: Text(
            count == null ? label : '$label  $count',
            style: TextStyle(fontSize: small ? 11 : 13),
          ),
        ),
      ),
    );
  }
}

class Thumbnail extends StatelessWidget {
  const Thumbnail({super.key, required this.article, this.radius = 6});
  final Article article;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: const Icon(Icons.image_outlined),
    );
    Widget image = article.cover.isEmpty
        ? placeholder
        : Image(
            image: coverImage(article.cover, imageHeadersFor(article.sourceId)),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            frameBuilder: (context, child, frame, sync) => sync || frame != null
                ? child
                : Stack(fit: StackFit.expand, children: [placeholder]),
            width: double.infinity,
            height: double.infinity,
            errorBuilder: (_, __, ___) => placeholder,
          );
    // Violet's Blurred Tags.
    final blurred = store.blurredTagSet;
    if (blurred.isNotEmpty && article.tags.any(blurred.contains)) {
      image = ImageFiltered(
        imageFilter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: image,
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: image,
    );
  }
}

void openArticle(BuildContext context, Article a) => showArticleSheet(context, a);

/// Grid / list cells for search results and bookmarks, in Violet's
/// display styles: 3-column grid, 2-column grid, lined list, detail list.
Widget articleView({
  required List<Article> items,
  required int mode,
  ScrollController? controller,
  Widget? header,
  Widget? footer,
  void Function(Article a)? onLongPress,
}) {
  final slivers = <Widget>[
    if (header != null) SliverToBoxAdapter(child: header),
    if (mode <= 1)
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
        sliver: SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: mode == 0 ? 3 : 2,
            childAspectRatio: 0.68,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, i) => _GridCell(article: items[i], onLongPress: onLongPress),
            childCount: items.length,
          ),
        ),
      )
    else
      // Every row has the same height, so scrolling back up never has to
      // re-measure rows (which made the list jump).
      SliverFixedExtentList(
        itemExtent: mode >= 4 ? 202 : (mode >= 3 ? 142 : 98),
        delegate: SliverChildBuilderDelegate(
          (context, i) => _ListCell(
            article: items[i],
            detailed: mode >= 3,
            ultra: mode >= 4,
            onLongPress: onLongPress,
          ),
          childCount: items.length,
        ),
      ),
    if (footer != null) SliverToBoxAdapter(child: footer),
  ];
  return CustomScrollView(controller: controller, cacheExtent: 900, slivers: slivers);
}

class _GridCell extends StatelessWidget {
  const _GridCell({required this.article, this.onLongPress});
  final Article article;
  final void Function(Article a)? onLongPress;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => openArticle(context, article),
      onLongPress: onLongPress == null ? null : () => onLongPress!(article),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Thumbnail(article: article),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(6)),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black.withAlpha(0), Colors.black.withAlpha(210)],
                ),
              ),
              padding: const EdgeInsets.fromLTRB(6, 18, 6, 6),
              child: Text(
                article.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 12, height: 1.2),
              ),
            ),
          ),
          if (store.isBookmarked(article.key))
            const Positioned(
              top: 4,
              right: 4,
              child: Icon(Icons.bookmark, size: 18, color: violetBookmark),
            ),
        ],
      ),
    );
  }
}

const Color violetBookmark = Color(0xFFB49CFF);

class _ListCell extends StatelessWidget {
  const _ListCell({
    required this.article,
    required this.detailed,
    this.ultra = false,
    this.onLongPress,
  });
  final Article article;
  final bool detailed;
  final bool ultra;
  final void Function(Article a)? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final artists = article.namesIn('artist');
    final source = store.sourceById(article.sourceId)?.name ?? '';
    final tags = article.tags
        .where((t) => t.ns != 'artist')
        .take(ultra ? 40 : (detailed ? 10 : 0))
        .toList();
    final h = ultra ? 190.0 : (detailed ? 130.0 : 86.0);
    return InkWell(
      onTap: () => openArticle(context, article),
      onLongPress: onLongPress == null ? null : () => onLongPress!(article),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: SizedBox(
          height: h,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: h * 0.7, height: h, child: Thumbnail(article: article)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(article.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall),
                    const SizedBox(height: 2),
                    if (artists.isNotEmpty)
                      Text(artists.join(', '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: namespaceColor('artist'))),
                    Text(source,
                        maxLines: 1,
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: theme.colorScheme.outline)),
                    if (tags.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Expanded(
                        child: ClipRect(
                          child: Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [for (final t in tags) TagChip(tag: t, small: true)],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (store.isBookmarked(article.key))
                const Icon(Icons.bookmark, size: 18, color: violetBookmark),
            ],
          ),
        ),
      ),
    );
  }
}

class EmptyMessage extends StatelessWidget {
  const EmptyMessage({super.key, required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.outline;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 52, color: color),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center, style: TextStyle(color: color)),
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

/// Shown while a library from an older version moves to the faster format.
class UpgradeBanner extends StatelessWidget {
  const UpgradeBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double?>(
      valueListenable: db.upgrade,
      builder: (context, v, _) {
        if (v == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        return Container(
          margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          decoration: BoxDecoration(
            color: theme.colorScheme.secondaryContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Upgrading your library for speed… ${(v * 100).round()}%',
                  style: TextStyle(color: theme.colorScheme.onSecondaryContainer, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text('One time only. Keep Spellbook open; results fill in as it goes.',
                  style: TextStyle(color: theme.colorScheme.onSecondaryContainer, fontSize: 12)),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: v, borderRadius: BorderRadius.circular(4)),
            ],
          ),
        );
      },
    );
  }
}
