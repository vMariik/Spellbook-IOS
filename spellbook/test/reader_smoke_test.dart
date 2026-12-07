// The reader builds with any magnifier setting (a wide oval once crashed it).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/models.dart';
import 'package:folio_reader/screens/reader_screen.dart';
import 'package:folio_reader/store.dart';

void main() {
  for (final (size, oval) in [(100.0, 1.0), (300.0, 2.5), (300.0, 1.0), (100.0, 2.5)]) {
    testWidgets('reader with bubble $size × $oval', (tester) async {
      store.magnifierSize = size;
      store.magnifierOval = oval;
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      await tester.pumpWidget(const MaterialApp(
        home: ReaderScreen(
          article: Article(sourceId: 'x', url: 'https://example.com/1', title: 'T'),
          chapters: [Chapter(id: 'a', title: 'Read')],
          index: 0,
        ),
      ));
      await tester.pump(const Duration(milliseconds: 50));
      // Double-tap and hold near the edge to open the magnifier.
      final g1 = await tester.startGesture(const Offset(10, 300));
      await g1.up();
      await tester.pump(const Duration(milliseconds: 100));
      final g2 = await tester.startGesture(const Offset(12, 302));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(RawMagnifier), findsOneWidget);
      await g2.moveTo(const Offset(-40, 20));
      await tester.pump();
      await g2.up();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(RawMagnifier), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
