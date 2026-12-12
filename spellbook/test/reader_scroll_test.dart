// Scroll view opened partway into a long chapter: scrolling back up works
// and pages above can change height without moving the screen.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/downloads.dart';
import 'package:folio_reader/models.dart';
import 'package:folio_reader/screens/reader_screen.dart';
import 'package:folio_reader/store.dart';

void main() {
  testWidgets('scroll up from a resumed page', (tester) async {
    store.setViewer('scroll');
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    const a = Article(sourceId: 'x', url: 'https://example.com/long', title: 'Long');
    downloads.saved[a.key] = SavedComic(
      article: a,
      chapters: [SavedChapter('c', 'Read', [for (var i = 0; i < 1058; i++) 'https://example.invalid/p$i.jpg'])],
      savedAt: DateTime.now(),
      done: true,
    );
    await tester.pumpWidget(const MaterialApp(
      home: ReaderScreen(article: a, chapters: [Chapter(id: 'c', title: 'Read')], index: 0, initialPage: 6),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(CustomScrollView), findsOneWidget);
    final scrollable = find.byType(Scrollable).first;
    final pos = tester.state<ScrollableState>(scrollable).position;
    expect(pos.pixels, 0);
    // Swipe down (scroll up) a few times: the list moves up into earlier pages.
    for (var i = 0; i < 3; i++) {
      await tester.drag(scrollable, const Offset(0, 300));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(pos.pixels, lessThan(-500));
    // And back down past the anchor.
    for (var i = 0; i < 6; i++) {
      await tester.drag(scrollable, const Offset(0, -400));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(pos.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });
}
