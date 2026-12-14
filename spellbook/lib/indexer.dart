import 'dart:async';

import 'package:flutter/foundation.dart';

import 'db.dart';
import 'engine/engine.dart';
import 'models.dart';
import 'net.dart';
import 'store.dart';
import 'tags.dart';

/// Walks each site's full comic list and then every comic's page, saving
/// titles and tags into the local database. Runs while the app is open and
/// picks up where it left off next time.
final Indexer indexer = Indexer();

class IndexStatus {
  String phase = 'idle'; // idle | listing | tags | done | paused | error
  int total = 0;
  int detailed = 0;
  String? error;

  /// Set when the site needs the person to pass a browser check.
  String? verifyOrigin;

  bool get running => phase == 'listing' || phase == 'tags';
}

class Indexer extends ChangeNotifier {
  final Map<String, IndexStatus> _status = {};
  final Set<String> _running = {};
  final Set<String> _stop = {};
  int _order = 0;

  IndexStatus statusOf(String id) => _status.putIfAbsent(id, IndexStatus.new);

  bool get anyRunning => _status.values.any((s) => s.running);

  Future<void> init() async {
    _order = await db.maxOrder();
    for (final s in store.sources) {
      await refreshCounts(s.id);
    }
    notifyListeners();
  }

  final Map<String, DateTime> _counted = {};

  /// Re-reads a site's totals. While indexing ([often]) it's done at most
  /// every 15 seconds: counting a site with a million comics isn't free.
  Future<void> refreshCounts(String id, {bool often = false}) async {
    final last = _counted[id];
    if (often && last != null && DateTime.now().difference(last).inSeconds < 15) return;
    _counted[id] = DateTime.now();
    final c = await db.counts(id);
    final st = statusOf(id);
    st.total = c.total;
    st.detailed = c.detailed;
  }

  void resumeAll() {
    for (final s in store.enabledSources) {
      if (s.profile['paused'] == true) {
        statusOf(s.id).phase = 'paused';
        continue;
      }
      final last = (s.profile['lastUpdate'] as num?)?.toInt() ?? 0;
      final stale = DateTime.now().millisecondsSinceEpoch - last > const Duration(hours: 6).inMilliseconds;
      if (s.profile['listDone'] == true && (stale || s.profile['update'] != null)) {
        unawaited(update(s));
      } else {
        unawaited(run(s));
      }
    }
  }

  void pause(SourceConfig s) {
    s.profile['paused'] = true;
    store.saveSources();
    _stop.add(s.id);
    statusOf(s.id).phase = 'paused';
    notifyListeners();
  }

  void resume(SourceConfig s) {
    s.profile.remove('paused');
    store.saveSources();
    unawaited(run(s));
  }

  /// Checks the site for comics added since the last run, then fills tags.
  bool isRunning(String id) => _running.contains(id);

  bool _rebalancing = false;

  /// Spreads all sites evenly through "Latest" (after a site's first full
  /// index or a ready-made index).
  Future<void> _rebalanceSoon() async {
    if (_rebalancing) return;
    _rebalancing = true;
    try {
      await db.rebalance();
      // Interrupted first indexes carry on below everything (see run).
      for (final s in store.sources) {
        s.profile.remove('nextOrder');
      }
      store.saveSources(notify: false);
      _order = await db.maxOrder();
      if (store.orderVersion < 1) store.setOrderVersion(1);
    } catch (_) {
      db.upgrade.value = null;
    } finally {
      _rebalancing = false;
    }
    notifyListeners();
  }

  /// Once: spreads out libraries where one site's first index filled the
  /// top of "Latest".
  Future<void> rebalanceIfNeeded() async {
    if (store.orderVersion < 1) return _rebalanceSoon();
    // A site whose first index grew below everything (an earlier version,
    // or one that never got to finish) is spread in now.
    try {
      final report = await db.balanceReport();
      final todo = [
        for (final MapEntry(key: id, value: (total, below)) in report.entries)
          if (below > 500 && below > total * 0.1) (id, total),
      ];
      // Shows progress, and Home and Search reload when it's done.
      if (todo.isNotEmpty) db.upgrade.value = 0;
      var done = 0;
      for (final (id, total) in todo) {
        {
          await db.rebalanceSite(id);
          db.upgrade.value = ++done / todo.length;
          for (final s in store.sources.where((s) => s.id == id)) {
            s.profile.remove('nextOrder');
            s.profile['balancedAt'] = total;
          }
        }
      }
      store.saveSources(notify: false);
      _order = await db.maxOrder();
    } catch (_) {}
    db.upgrade.value = null;
    notifyListeners();
  }

  /// Checks every site that's switched on: finished ones look for new
  /// comics, unfinished ones carry on indexing. Returns how many started.
  int updateAll() {
    var n = 0;
    for (final s in store.enabledSources) {
      if (_running.contains(s.id)) continue;
      n++;
      if (s.profile['listDone'] == true) {
        unawaited(update(s));
      } else {
        s.profile.remove('paused');
        unawaited(run(s));
      }
    }
    return n;
  }

  Future<void> update(SourceConfig s) async {
    s.profile.remove('paused');
    await db.retryFailed(s.id);
    await run(s, update: true);
  }

  Future<void> reindex(SourceConfig s) async {
    _stop.add(s.id);
    while (_running.contains(s.id)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    await db.deleteSource(s.id);
    for (final k in ['listDone', 'nextUrl', 'page', 'paused', 'nextOrder', 'update']) {
      s.profile.remove(k);
    }
    store.saveSources();
    await refreshCounts(s.id);
    notifyListeners();
    unawaited(run(s));
  }

  /// After a pack was merged: the site's list counts as read up to the
  /// pack's date, so the next update only looks for newer comics.
  Future<void> afterPack(SourceConfig s, DateTime made) async {
    _stop.add(s.id);
    while (_running.contains(s.id)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    // Spread just this site through Latest (the others are already spread).
    if (store.orderVersion < 1) {
      await _rebalanceSoon();
    } else {
      await db.rebalanceSite(s.id);
      _order = await db.maxOrder();
    }
    s.profile
      ..['listDone'] = true
      ..['lastUpdate'] = made.millisecondsSinceEpoch
      ..remove('nextUrl')
      ..remove('page')
      ..remove('nextOrder')
      ..remove('update')
      ..remove('paused');
    store.saveSources();
    await refreshCounts(s.id);
    notifyListeners();
    unawaited(update(s));
  }

  Future<void> forget(String id) async {
    _stop.add(id);
    while (_running.contains(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    await db.deleteSource(id);
    _status.remove(id);
    notifyListeners();
  }

  Future<T> _retry<T>(String id, Future<T> Function() f) async {
    var wait = const Duration(seconds: 3);
    for (var attempt = 0;; attempt++) {
      try {
        return await f();
      } catch (e) {
        if (attempt >= 3 || _stop.contains(id) || e is CloudflareException) rethrow;
        await Future<void>.delayed(wait);
        wait *= 3;
      }
    }
  }

  Future<void> run(SourceConfig s, {bool update = false}) async {
    if (_running.contains(s.id)) return;
    _running.add(s.id);
    _stop.remove(s.id);
    final st = statusOf(s.id);
    st.error = null;
    st.verifyOrigin = null;
    final engine = createEngine(s);
    try {
      // 1. The site's list of comics.
      if (s.profile['listDone'] != true || update) {
        st.phase = 'listing';
        notifyListeners();
        // An update that was interrupted carries on where it stopped, so a
        // long run of new comics is never skipped.
        final Map upd = update ? (s.profile['update'] as Map? ?? const {}) : const {};
        String? url = update ? upd['url'] as String? : s.profile['nextUrl'] as String?;
        var page = ((update ? upd['page'] : s.profile['page']) as num?)?.toInt() ?? 1;
        final since = DateTime.fromMillisecondsSinceEpoch(
            (upd['since'] as num?)?.toInt() ?? (s.profile['lastUpdate'] as num?)?.toInt() ?? 0);
        if (update && upd.isEmpty) {
          s.profile['update'] = {'since': since.millisecondsSinceEpoch, 'started': DateTime.now().millisecondsSinceEpoch};
        }
        var quietPages = 0;
        var emptyPages = 0;
        // New comics get sort values above everything already indexed, in
        // the order the site lists them.
        // A listing that was interrupted carries on just below where it
        // stopped, so the catalog keeps the site's order.
        final resumeAt = (s.profile['nextOrder'] as num?)?.toInt();
        // Updates put new comics on top. A site's first full index goes
        // below everything, so a big new site doesn't fill the first pages
        // of "Latest"; when it's done, every site is spread in evenly.
        var runTop = update
            ? _order + 1000000
            : (resumeAt ?? await db.belowAll());
        var seq = 0;
        while (!_stop.contains(s.id) && page <= engine.maxListPages) {
          final res = await _retry(
              s.id, () => update ? engine.updatePage(url, page, since) : engine.listPage(url, page));
          // A page with nothing usable (videos only, say) isn't the end
          // while the site still links a next page.
          if (res.items.isEmpty) {
            if (res.nextUrl == null || ++emptyPages > 8) break;
            page++;
            url = res.nextUrl;
            if (!update) {
              s.profile['nextUrl'] = url;
              s.profile['page'] = page;
              store.saveSources(notify: false);
            }
            await Future<void>.delayed(const Duration(milliseconds: 700));
            continue;
          }
          emptyPages = 0;
          final keep = store.comicsOnly
              ? res.items.where((a) => !isPictureSet(violetTags(a.tags))).toList()
              : res.items;
          final added = await db.addListed(
            keep,
            order: () => runTop - (seq++),
            detailDone: !engine.needsDetail,
          );
          statusOf(s.id).total += added;
          await refreshCounts(s.id, often: true);
          // A long first index (Hitomi's runs for days) is spread in as it
          // grows, each time it's a third bigger, so its comics turn up in
          // searches across all sites long before it's done.
          if (!update && added > 0) {
            final have = statusOf(s.id).total;
            final at = (s.profile['balancedAt'] as num?)?.toInt() ?? 0;
            if (have >= 2000 && have >= at * 1.33) {
              await db.rebalanceSite(s.id);
              s.profile['balancedAt'] = have;
              runTop = await db.belowAll();
              seq = 0;
            }
          }
          notifyListeners();
          if (update && !engine.updateListsChanges) {
            // Three pages in a row with nothing new: caught up.
            quietPages = added == 0 ? quietPages + 1 : 0;
            if (quietPages >= 3) break;
          }
          page++;
          url = res.nextUrl;
          if (update) {
            s.profile['update'] = {...(s.profile['update'] as Map? ?? const {}), 'url': url, 'page': page};
            store.saveSources(notify: false);
          } else {
            s.profile['nextUrl'] = url;
            s.profile['page'] = page;
            s.profile['nextOrder'] = runTop - seq;
            store.saveSources(notify: false);
          }
          if (url == null) break;
          await Future<void>.delayed(const Duration(milliseconds: 700));
        }
        if (runTop > _order) _order = runTop;
        if (_stop.contains(s.id)) return;
        if (!update) unawaited(_rebalanceSoon());
        final started = (s.profile['update'] as Map?)?['started'] as num?;
        s.profile.remove('update');
        if (started != null) s.profile['lastUpdate'] = started.toInt();
        s.profile['listDone'] = true;
        s.profile.remove('nextOrder');
        s.profile.remove('nextUrl');
        s.profile.remove('page');
        store.saveSources(notify: false);
      }

      // 2. Each comic's page, for its tags.
      if (engine.needsDetail) {
        st.phase = 'tags';
        notifyListeners();
        var failuresInARow = 0;
        while (!_stop.contains(s.id)) {
          final batch = await db.pendingDetails(s.id, 24);
          if (batch.isEmpty) break;
          final c = store.concurrency;
          final n = c < 1 ? 1 : (c > 4 ? 4 : c);
          for (var i = 0; i < batch.length && !_stop.contains(s.id); i += n) {
            final chunk = batch.sublist(i, i + n > batch.length ? batch.length : i + n);
            await Future.wait(chunk.map((a) async {
              try {
                final d = await engine.detail(a);
                await db.saveDetail(a.key, keepReadingLanguage(violetTags(d.tags), a.title));
                failuresInARow = 0;
              } catch (_) {
                await db.markDetailFailed(a.key);
                failuresInARow++;
              }
            }));
            if (failuresInARow >= 8) {
              throw SiteException(
                  'The site stopped answering. Tap Update later to continue.');
            }
            await refreshCounts(s.id, often: true);
            notifyListeners();
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
        }
      }
      await refreshCounts(s.id);
      unawaited(db.recountTouched().catchError((_) {}));
      if (!_stop.contains(s.id)) {
        st.phase = 'done';
        // An update records when it began (what came in during it is caught
        // next time); a first full index records when it finished.
        if (!update) s.profile['lastUpdate'] = DateTime.now().millisecondsSinceEpoch;
        store.saveSources(notify: false);
      }
    } catch (e) {
      st.phase = 'error';
      st.error = friendlyError(e);
      if (e is CloudflareException) {
        st.error = 'Needs a browser check. Tap the site and choose "Verify in browser".';
        st.verifyOrigin = e.origin;
      }
    } finally {
      _running.remove(s.id);
      if (_stop.contains(s.id) && st.phase != 'error') {
        st.phase = s.profile['paused'] == true ? 'paused' : 'idle';
      }
      await refreshCounts(s.id);
      notifyListeners();
    }
  }
}

/// Used when a comic is opened: saves fresh tags from its page.
Future<void> saveOpenedDetail(Article a, Detail d) async {
  if (d.tags.isEmpty) return;
  try {
    await db.saveDetail(a.key, keepReadingLanguage(violetTags(d.tags), a.title));
  } catch (_) {}
}
