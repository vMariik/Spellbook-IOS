import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'browser.dart';
import 'db.dart';
import 'downloads.dart';
import 'packs.dart';
import 'engine/detect.dart';
import 'indexer.dart';
import 'screens/bookmark_screen.dart';
import 'screens/home_screen.dart';
import 'screens/lock_gate.dart';
import 'screens/record_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/sources_screen.dart';
import 'store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  browser.install();
  await store.load();
  try {
    await downloads.init();
  } catch (_) {}
  if (Platform.isAndroid) {
    // Two database threads, so exact result counts run beside searches.
    // ignore: deprecated_member_use
    await Sqflite.devSetOptions(SqfliteOptions()..androidThreadCount = 2);
  }
  await db.open();
  // Sites added with older versions move to their dedicated engines.
  var upgraded = false;
  for (final s in store.sources) {
    if (upgradeEngine(s)) {
      upgraded = true;
      await db.deleteSource(s.id);
    }
  }
  if (upgraded) store.saveSources(notify: false);
  await indexer.init();
  runApp(const SpellbookApp());
  // A library from an older version moves to the new format first (in the
  // background, with progress on the Home and Search pages).
  if (db.upgrade.value != null) {
    try {
      await db.upgradeOldLibrary();
    } catch (_) {
      db.upgrade.value = null;
    }
    await indexer.init();
  }
  try {
    await db.refreshDupKeys();
  } catch (_) {
    db.upgrade.value = null;
  }
  try {
    await db.ensureSiteIndex();
  } catch (_) {}
  if (await db.ensureFts(ready: store.ftsReady)) store.ftsReady = true;
  unawaited(updateRatings());
  await indexer.rebalanceIfNeeded();
  if (store.orderVersion < 2) {
    try {
      await db.tagTextless();
      store.setOrderVersion(2);
    } catch (_) {}
  }
  indexer.resumeAll();
}

const Color violetAccent = Color(0xFF8E6CEF);

ThemeData buildTheme(Brightness b, {bool black = false, Color seed = violetAccent}) {
  final scheme = ColorScheme.fromSeed(seedColor: seed, brightness: b);
  final dark = b == Brightness.dark;
  final bg = dark ? (black ? Colors.black : const Color(0xFF141218)) : null;
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: bg,
    appBarTheme: AppBarTheme(backgroundColor: bg, scrolledUnderElevation: 0),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: dark ? (black ? Colors.black : const Color(0xFF1D1B20)) : null,
      height: 64,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: dark ? (black ? const Color(0xFF0E0E0E) : const Color(0xFF1D1B20)) : null,
    ),
  );
}

class SpellbookApp extends StatelessWidget {
  const SpellbookApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => MaterialApp(
        title: 'Spellbook',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light, seed: Color(store.accent)),
        darkTheme: buildTheme(Brightness.dark, black: store.blackMode, seed: Color(store.accent)),
        themeMode: switch (store.themeMode) {
          'light' => ThemeMode.light,
          'system' => ThemeMode.system,
          _ => ThemeMode.dark,
        },
        home: const HomeShell(),
        builder: (context, child) => LockGate(child: child!),
      ),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  static const _pages = <Widget>[
    HomeScreen(),
    SearchScreen(),
    BookmarkScreen(),
    RecordScreen(),
    SourcesScreen(),
    SettingsScreen(),
  ];

  @override
  void initState() {
    super.initState();
    searchRequest.addListener(_onSearchRequest);
    if (store.sources.isEmpty) _index = 4; // first run: add a site
  }

  @override
  void dispose() {
    searchRequest.removeListener(_onSearchRequest);
    super.dispose();
  }

  void _onSearchRequest() {
    if (searchRequest.value != null && _index != 1) setState(() => _index = 1);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _index, children: _pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home),
              label: 'Home'),
          NavigationDestination(icon: Icon(Icons.search), label: 'Search'),
          NavigationDestination(
              icon: Icon(Icons.bookmark_border),
              selectedIcon: Icon(Icons.bookmark),
              label: 'Bookmark'),
          NavigationDestination(icon: Icon(Icons.history), label: 'Record'),
          NavigationDestination(
              icon: Icon(Icons.public_outlined),
              selectedIcon: Icon(Icons.public),
              label: 'Sources'),
          NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: 'Settings'),
        ],
      ),
    );
  }
}
