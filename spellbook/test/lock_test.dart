import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/screens/lock_gate.dart';
import 'package:folio_reader/screens/lock_screen.dart';
import 'package:folio_reader/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await store.load();
  });

  test('combination and incantation are checked by hash', () async {
    expect(store.hasLockSequence, false);
    store.setLockEnabled(true);
    expect(store.lockEnabled, false, reason: 'no combination yet');
    store.setLockSequence([0, 11, 3, 9, 6, 13]);
    store.setLockEnabled(true);
    expect(store.lockEnabled, true);
    expect(store.checkLockSequence([0, 11, 3, 9, 6, 13]), true);
    expect(store.checkLockSequence([0, 11, 3, 9, 6]), false);
    expect(store.checkIncantation('Luscious'), true);
    expect(store.checkIncantation('  luscious '), true);
    store.setIncantation('Abracadabra');
    expect(store.checkIncantation('Luscious'), false);
    expect(store.checkIncantation('abracadabra'), true);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('lockSeq')!.contains('0,11'), false);
    // Survives a restart.
    await store.load();
    expect(store.lockEnabled, true);
    expect(store.checkIncantation('Abracadabra'), true);
  });

  testWidgets('gate shows the sigil when locked and lets the app through after', (tester) async {
    store.setLockSequence([1, 2, 3, 4, 5, 6]);
    store.setLockEnabled(true);
    await tester.pumpWidget(MaterialApp(
      home: const Scaffold(body: Text('library')),
      builder: (context, child) => LockGate(child: child!),
    ));
    await tester.pump();
    expect(find.byType(SigilLock), findsOneWidget);
    store.setLockEnabled(false);
    await tester.pumpWidget(MaterialApp(
      home: const Scaffold(body: Text('library')),
      builder: (context, child) => LockGate(child: child!),
    ));
    await tester.pump();
    expect(find.byType(SigilLock), findsNothing);
    expect(find.text('library'), findsOneWidget);
  });
}
