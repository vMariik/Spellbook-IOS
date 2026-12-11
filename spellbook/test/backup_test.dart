import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/models.dart';
import 'package:folio_reader/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('backup round trip', () async {
    SharedPreferences.setMockInitialValues({});
    await store.load();
    store.addBookmark(const Article(sourceId: 's', url: 'https://x/1', title: 'One'));
    store.toggleFollow(const Tag('artist', 'doxy'));
    store.setLockSequence([1, 2, 3, 4, 5, 6]);
    store.setLockEnabled(true);
    final text = await store.exportBackup('test');
    // Wipe, then restore.
    SharedPreferences.setMockInitialValues({});
    store.bookmarks.clear();
    await store.load();
    expect(store.bookmarks, isEmpty);
    expect(await store.importBackup('not a backup'), false);
    expect(await store.importBackup(text), true);
    expect(store.bookmarks.keys, ['s::https://x/1']);
    expect(store.isFollowed(const Tag('artist', 'doxy')), true);
    expect(store.lockEnabled, true);
    expect(store.checkLockSequence([1, 2, 3, 4, 5, 6]), true);
  });
}
