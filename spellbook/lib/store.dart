import 'dart:convert';

import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'query.dart';
import 'tags.dart';

/// Sources, bookmarks, read record and settings, saved on the phone.
final AppStore store = AppStore();

/// Set this to make the Search tab run a query (e.g. from a tag chip).
/// A value starting with "+ " is added to the current search instead.
final ValueNotifier<String?> searchRequest = ValueNotifier<String?>(null);

String newId(String prefix) => '${prefix}_${DateTime.now().microsecondsSinceEpoch}';

class HistoryEntry {
  HistoryEntry({
    required this.article,
    required this.chapterId,
    required this.chapterTitle,
    required this.page,
    required this.readAt,
  });

  final Article article;
  final String chapterId;
  final String chapterTitle;
  final int page;
  final DateTime readAt;

  Map<String, dynamic> toJson() => {
        'article': article.toJson(),
        'chapterId': chapterId,
        'chapterTitle': chapterTitle,
        'page': page,
        'readAt': readAt.millisecondsSinceEpoch,
      };

  factory HistoryEntry.fromJson(Map<String, dynamic> j) => HistoryEntry(
        article: Article.fromJson(Map<String, dynamic>.from(j['article'] as Map)),
        chapterId: j['chapterId'] as String? ?? '',
        chapterTitle: j['chapterTitle'] as String? ?? '',
        page: (j['page'] as num?)?.toInt() ?? 0,
        readAt: DateTime.fromMillisecondsSinceEpoch((j['readAt'] as num?)?.toInt() ?? 0),
      );
}

class BookmarkGroup {
  BookmarkGroup(this.id, this.name);
  final String id;
  String name;
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
  factory BookmarkGroup.fromJson(Map<String, dynamic> j) =>
      BookmarkGroup(j['id'] as String? ?? 'default', j['name'] as String? ?? 'Group');
}

class Bookmark {
  Bookmark(this.article, this.groupId, this.addedAt);
  final Article article;
  String groupId;
  final DateTime addedAt;
  Map<String, dynamic> toJson() => {
        'article': article.toJson(),
        'groupId': groupId,
        'addedAt': addedAt.millisecondsSinceEpoch,
      };
  factory Bookmark.fromJson(Map<String, dynamic> j) => Bookmark(
        Article.fromJson(Map<String, dynamic>.from(j['article'] as Map)),
        j['groupId'] as String? ?? 'default',
        DateTime.fromMillisecondsSinceEpoch((j['addedAt'] as num?)?.toInt() ?? 0),
      );
}

const String defaultGroupId = 'default';

class AppStore extends ChangeNotifier {
  SharedPreferences? _prefs;

  List<SourceConfig> sources = [];
  List<BookmarkGroup> groups = [BookmarkGroup(defaultGroupId, 'Unclassified')];
  final Map<String, Bookmark> bookmarks = {};
  final List<HistoryEntry> history = [];
  final Map<String, Set<String>> _read = {};

  // Settings
  String themeMode = 'dark'; // system | light | dark
  bool blackMode = false;
  int displayMode = 0; // 0: 3-col grid, 1: 2-col grid, 2: list, 3: detail
  String sort = 'best'; // best (relevance) | latest | rated | title | random
  String viewer = 'scroll'; // scroll | book
  bool rtl = false;
  bool recordPrompt = true;
  bool webSearch = true;

  // Violet-style extras
  int accent = 0xFF8E6CEF; // Color Setting
  String defaultTag = ''; // added to every search, e.g. language:english
  List<String> blurredTags = []; // covers with these tags are blurred
  bool showPageNumber = true; // viewer: page number indicator (fades)
  double magnifierSize = 170; // reader: magnifier bubble diameter
  double magnifierZoom = 2.0; // reader: magnifier strength
  int orderVersion = 0; // 1: "Latest" spreads sites evenly
  double magnifierOval = 1.0; // reader: magnifier width ÷ height (1 = circle)
  bool showSlider = false; // viewer: page slider in the top bar menu area
  bool webtoonPadding = false; // viewer: gap between pages in scroll view
  bool pageAnimation = true; // viewer: animate page turns
  bool tapZones = true; // viewer: tap sides to turn pages (book view)
  bool translate = false; // viewer: translate pages to English
  bool hideDuplicates = true; // one copy of a comic found on several sites
  bool comicsOnly = true; // skip picture sets (image sets, CG sets, cosplay, photo albums)
  int concurrency = 2;
  List<String> excludedTags = [];

  // Sigil lock. Only salted hashes of the combination and incantation are kept.
  bool lockEnabled = false;
  String _lockSalt = '';
  String _lockSeq = '';
  String _lockWords = '';
  bool get hasLockSequence => _lockSeq.isNotEmpty;
  static const defaultIncantation = 'Luscious';

  String _hash(String kind, String value) =>
      sha256.convert(utf8.encode('$_lockSalt|$kind|$value')).toString();
  static String _normWords(String w) => w.trim().toLowerCase();

  bool checkLockSequence(List<int> seq) => _lockSeq.isNotEmpty && _hash('seq', seq.join(',')) == _lockSeq;
  bool checkIncantation(String words) =>
      _hash('words', _normWords(words)) ==
      (_lockWords.isEmpty ? _hash('words', _normWords(defaultIncantation)) : _lockWords);

  void setLockSequence(List<int> seq) {
    _lockSeq = _hash('seq', seq.join(','));
    _prefs?.setString('lockSeq', _lockSeq);
    notifyListeners();
  }

  void setIncantation(String words) {
    _lockWords = _hash('words', _normWords(words));
    _prefs?.setString('lockWords', _lockWords);
    notifyListeners();
  }

  void setLockEnabled(bool v) {
    lockEnabled = v && hasLockSequence;
    _prefs?.setBool('lockEnabled', lockEnabled);
    notifyListeners();
  }

  // --- Search index state ---------------------------------------------------

  bool get ftsReady => _prefs?.getBool('ftsReady') ?? false;
  set ftsReady(bool v) => _prefs?.setBool('ftsReady', v);
  String get ratingsAt => _prefs?.getString('ratingsAt') ?? '';
  set ratingsAt(String v) => _prefs?.setString('ratingsAt', v);

  // --- Follows ---------------------------------------------------------------

  /// Artists, groups and series whose new comics show on Home.
  final List<Tag> follows = [];
  bool isFollowed(Tag t) => follows.any((f) => f.ns == t.ns && f.name == t.name);
  void toggleFollow(Tag t) {
    if (isFollowed(t)) {
      follows.removeWhere((f) => f.ns == t.ns && f.name == t.name);
    } else {
      follows.add(Tag(t.ns, t.name));
    }
    _prefs?.setStringList('follows', [for (final f in follows) '${f.ns}:${f.name}']);
    notifyListeners();
  }

  // --- Backup ----------------------------------------------------------------

  /// Everything saved on the phone (bookmarks, history, sites, settings,
  /// the sigil lock and follows) as one JSON document.
  Future<String> exportBackup(String appVersion) async {
    final p = _prefs ?? await SharedPreferences.getInstance();
    final data = <String, Object?>{};
    for (final k in p.getKeys()) {
      data[k] = p.get(k);
    }
    return const JsonEncoder.withIndent(' ').convert({
      'spellbookBackup': 1,
      'version': appVersion,
      'savedAt': DateTime.now().toIso8601String(),
      'data': data,
    });
  }

  /// Replaces everything with a backup. Returns false if it isn't one.
  Future<bool> importBackup(String text) async {
    final Map<String, dynamic> j;
    try {
      j = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return false;
    }
    final data = j['data'];
    if (j['spellbookBackup'] == null || data is! Map<String, dynamic>) return false;
    final p = _prefs ?? await SharedPreferences.getInstance();
    await p.clear();
    for (final MapEntry(:key, :value) in data.entries) {
      switch (value) {
        case final bool v:
          await p.setBool(key, v);
        case final int v:
          await p.setInt(key, v);
        case final double v:
          await p.setDouble(key, v);
        case final String v:
          await p.setString(key, v);
        case final List<dynamic> v:
          await p.setStringList(key, [for (final e in v) '$e']);
      }
    }
    bookmarks.clear();
    history.clear();
    await load();
    notifyListeners();
    return true;
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    _prefs = p;
    sources = _list(p.getString('sources'), SourceConfig.fromJson) ?? [];
    final g = _list(p.getString('groups'), BookmarkGroup.fromJson);
    if (g != null && g.isNotEmpty) groups = g;
    if (!groups.any((x) => x.id == defaultGroupId)) {
      groups.insert(0, BookmarkGroup(defaultGroupId, 'Unclassified'));
    }
    for (final b in _list(p.getString('bookmarks'), Bookmark.fromJson) ?? const <Bookmark>[]) {
      bookmarks[b.article.key] = b;
    }
    history.addAll(_list(p.getString('history'), HistoryEntry.fromJson) ?? const <HistoryEntry>[]);
    final readRaw = p.getString('read');
    if (readRaw != null) {
      try {
        (jsonDecode(readRaw) as Map).forEach((k, v) {
          _read[k.toString()] = (v as List).map((e) => e.toString()).toSet();
        });
      } catch (_) {}
    }
    themeMode = p.getString('themeMode') ?? 'dark';
    blackMode = p.getBool('blackMode') ?? false;
    displayMode = p.getInt('displayMode') ?? 0;
    sort = p.getString('sort') ?? 'best';
    // Relevance became the default in 2.24: move the old default over once.
    if (p.getBool('sortRelevance') != true) {
      if (sort == 'latest') {
        sort = 'best';
        await p.setString('sort', sort);
      }
      await p.setBool('sortRelevance', true);
    }
    viewer = p.getString('viewer') ?? 'scroll';
    rtl = p.getBool('rtl') ?? false;
    recordPrompt = p.getBool('recordPrompt') ?? true;
    webSearch = p.getBool('webSearch') ?? true;
    accent = p.getInt('accent') ?? 0xFF8E6CEF;
    defaultTag = p.getString('defaultTag') ?? '';
    blurredTags = p.getStringList('blurredTags') ?? [];
    showPageNumber = p.getBool('showPageNumber') ?? true;
    magnifierSize = p.getDouble('magnifierSize') ?? 170;
    magnifierZoom = p.getDouble('magnifierZoom') ?? 2.0;
    magnifierOval = p.getDouble('magnifierOval') ?? 1.0;
    orderVersion = p.getInt('orderVersion') ?? 0;
    showSlider = p.getBool('showSlider') ?? false;
    webtoonPadding = p.getBool('webtoonPadding') ?? false;
    pageAnimation = p.getBool('pageAnimation') ?? true;
    tapZones = p.getBool('tapZones') ?? true;
    comicsOnly = p.getBool('comicsOnly') ?? true;
    hideDuplicates = p.getBool('hideDuplicates') ?? true;
    translate = p.getBool('translate') ?? false;
    concurrency = p.getInt('concurrency') ?? 2;
    excludedTags = p.getStringList('excludedTags') ?? [];
    follows
      ..clear()
      ..addAll([
        for (final f in p.getStringList('follows') ?? const <String>[])
          if (f.indexOf(':') > 0) Tag(f.substring(0, f.indexOf(':')), f.substring(f.indexOf(':') + 1)),
      ]);
    lockEnabled = p.getBool('lockEnabled') ?? false;
    _lockSeq = p.getString('lockSeq') ?? '';
    _lockWords = p.getString('lockWords') ?? '';
    _lockSalt = p.getString('lockSalt') ?? '';
    if (_lockSalt.isEmpty) {
      final r = math.Random.secure();
      _lockSalt = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      await p.setString('lockSalt', _lockSalt);
    }
    if (_lockSeq.isEmpty) lockEnabled = false;
  }

  static List<T>? _list<T>(String? raw, T Function(Map<String, dynamic>) f) {
    if (raw == null) return null;
    try {
      final out = <T>[];
      for (final e in jsonDecode(raw) as List) {
        try {
          out.add(f(Map<String, dynamic>.from(e as Map)));
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  void _save(String key, Object value) => _prefs?.setString(key, jsonEncode(value));

  // --- Sources ---------------------------------------------------------------

  List<SourceConfig> get enabledSources => sources.where((s) => s.enabled).toList();

  Map<String, String> get enabledSourceNames =>
      {for (final s in enabledSources) s.id: s.name};

  SourceConfig? sourceById(String id) {
    for (final s in sources) {
      if (s.id == id) return s;
    }
    return null;
  }

  void saveSources({bool notify = true}) {
    _save('sources', sources.map((s) => s.toJson()).toList());
    if (notify) notifyListeners();
  }

  void addSource(SourceConfig s) {
    sources.add(s);
    saveSources();
  }

  void removeSource(String id) {
    sources.removeWhere((s) => s.id == id);
    saveSources();
  }

  // --- Bookmarks -------------------------------------------------------------

  bool isBookmarked(String key) => bookmarks.containsKey(key);

  void addBookmark(Article a, [String groupId = defaultGroupId]) {
    bookmarks[a.key] = Bookmark(
        Article(sourceId: a.sourceId, url: a.url, title: a.title, cover: a.cover),
        groupId,
        DateTime.now());
    _saveBookmarks();
  }

  void removeBookmark(String key) {
    bookmarks.remove(key);
    _saveBookmarks();
  }

  void moveBookmark(String key, String groupId) {
    bookmarks[key]?.groupId = groupId;
    _saveBookmarks();
  }

  void _saveBookmarks() {
    _save('bookmarks', bookmarks.values.map((b) => b.toJson()).toList());
    notifyListeners();
  }

  void addGroup(String name) {
    groups.add(BookmarkGroup(newId('grp'), name));
    _saveGroups();
  }

  void renameGroup(String id, String name) {
    for (final g in groups) {
      if (g.id == id) g.name = name;
    }
    _saveGroups();
  }

  void deleteGroup(String id) {
    if (id == defaultGroupId) return;
    groups.removeWhere((g) => g.id == id);
    bookmarks.removeWhere((_, b) => b.groupId == id);
    _save('bookmarks', bookmarks.values.map((b) => b.toJson()).toList());
    _saveGroups();
  }

  void _saveGroups() {
    _save('groups', groups.map((g) => g.toJson()).toList());
    notifyListeners();
  }

  // --- Read record -----------------------------------------------------------

  bool isRead(String articleKey, String chapterId) =>
      _read[articleKey]?.contains(chapterId) ?? false;

  void markRead(Article a, Chapter c) {
    if ((_read[a.key] ??= <String>{}).add(c.id)) {
      _save('read', _read.map((k, v) => MapEntry(k, v.toList())));
    }
  }

  HistoryEntry? lastReadFor(String key) {
    for (final h in history) {
      if (h.article.key == key) return h;
    }
    return null;
  }

  void recordProgress(Article a, Chapter c, int page, {bool notify = true}) {
    history.removeWhere((h) => h.article.key == a.key);
    history.insert(
      0,
      HistoryEntry(
        article: Article(sourceId: a.sourceId, url: a.url, title: a.title, cover: a.cover),
        chapterId: c.id,
        chapterTitle: c.title,
        page: page,
        readAt: DateTime.now(),
      ),
    );
    if (history.length > 500) history.removeRange(500, history.length);
    _save('history', history.map((h) => h.toJson()).toList());
    if (notify) notifyListeners();
  }

  void removeHistory(String key) {
    history.removeWhere((h) => h.article.key == key);
    _save('history', history.map((h) => h.toJson()).toList());
    notifyListeners();
  }

  void clearHistory() {
    history.clear();
    _save('history', <Object>[]);
    notifyListeners();
  }

  // --- Settings --------------------------------------------------------------

  List<Tag> get excludedTagList => [
        for (final t in parseQuery(excludedTags.join(' ')))
          if (t.ns != null && t.ns != 'source') Tag(t.ns!, t.value),
        if (comicsOnly)
          for (final type in pictureSetTypes) Tag('type', type),
        if (comicsOnly)
          for (final name in pictureSetTags) Tag('tag', name),
      ];

  void setThemeMode(String v) {
    themeMode = v;
    _prefs?.setString('themeMode', v);
    notifyListeners();
  }

  void setBlackMode(bool v) {
    blackMode = v;
    _prefs?.setBool('blackMode', v);
    notifyListeners();
  }

  void setDisplayMode(int v) {
    displayMode = v;
    _prefs?.setInt('displayMode', v);
    notifyListeners();
  }

  void setSort(String v) {
    sort = v;
    _prefs?.setString('sort', v);
    notifyListeners();
  }

  void setViewer(String v) {
    viewer = v;
    _prefs?.setString('viewer', v);
    notifyListeners();
  }

  void setRtl(bool v) {
    rtl = v;
    _prefs?.setBool('rtl', v);
    notifyListeners();
  }

  void setRecordPrompt(bool v) {
    recordPrompt = v;
    _prefs?.setBool('recordPrompt', v);
    notifyListeners();
  }

  void setOrderVersion(int v) {
    orderVersion = v;
    _prefs?.setInt('orderVersion', v);
  }

  void setMagnifier({double? size, double? zoom, double? oval}) {
    if (oval != null) {
      magnifierOval = oval;
      _prefs?.setDouble('magnifierOval', oval);
    }
    if (size != null) {
      magnifierSize = size;
      _prefs?.setDouble('magnifierSize', size);
    }
    if (zoom != null) {
      magnifierZoom = zoom;
      _prefs?.setDouble('magnifierZoom', zoom);
    }
    notifyListeners();
  }

  void setBool(String key, bool v) {
    switch (key) {
      case 'showPageNumber':
        showPageNumber = v;
      case 'showSlider':
        showSlider = v;
      case 'webtoonPadding':
        webtoonPadding = v;
      case 'pageAnimation':
        pageAnimation = v;
      case 'tapZones':
        tapZones = v;
      case 'comicsOnly':
        comicsOnly = v;
      case 'hideDuplicates':
        hideDuplicates = v;
      case 'translate':
        translate = v;
    }
    _prefs?.setBool(key, v);
    notifyListeners();
  }

  void setAccent(int v) {
    accent = v;
    _prefs?.setInt('accent', v);
    notifyListeners();
  }

  void setDefaultTag(String v) {
    defaultTag = v.trim();
    _prefs?.setString('defaultTag', defaultTag);
    notifyListeners();
  }

  void setBlurredTags(List<String> v) {
    blurredTags = v;
    _prefs?.setStringList('blurredTags', v);
    notifyListeners();
  }

  Set<Tag> get blurredTagSet => {
        for (final t in parseQuery(blurredTags.join(' ')))
          if (t.ns != null && t.ns != 'source') Tag(t.ns!, t.value),
      };

  /// The query actually run: the Default Tag plus what was typed.
  String effectiveQuery(String typed) => '$defaultTag $typed'.trim();

  // --- Bookmark import / export (Violet: Import / Export Bookmark) --------

  String exportBookmarks() => const JsonEncoder.withIndent('  ').convert({
        'groups': groups.map((g) => g.toJson()).toList(),
        'bookmarks': bookmarks.values.map((b) => b.toJson()).toList(),
      });

  /// Adds the bookmarks in [raw]. Returns how many were imported.
  int importBookmarks(String raw) {
    final data = jsonDecode(raw);
    if (data is! Map) throw const FormatException('Not a bookmark export.');
    for (final g in _list(jsonEncode(data['groups'] ?? []), BookmarkGroup.fromJson) ?? const <BookmarkGroup>[]) {
      if (!groups.any((x) => x.id == g.id)) groups.add(g);
    }
    var n = 0;
    for (final b in _list(jsonEncode(data['bookmarks'] ?? []), Bookmark.fromJson) ?? const <Bookmark>[]) {
      if (!groups.any((x) => x.id == b.groupId)) b.groupId = defaultGroupId;
      bookmarks[b.article.key] = b;
      n++;
    }
    _save('groups', groups.map((g) => g.toJson()).toList());
    _saveBookmarks();
    return n;
  }

  void setWebSearch(bool v) {
    webSearch = v;
    _prefs?.setBool('webSearch', v);
    notifyListeners();
  }

  void setConcurrency(int v) {
    concurrency = v;
    _prefs?.setInt('concurrency', v);
    notifyListeners();
  }

  void setExcludedTags(List<String> v) {
    excludedTags = v;
    _prefs?.setStringList('excludedTags', v);
    notifyListeners();
  }
}
