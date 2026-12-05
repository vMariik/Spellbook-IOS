# Spellbook

An Android comic reader modelled on Violet: add a site by its address, and the app indexes every comic on it, with tags, into a local database you can search.

## How it works

- **Sources → Add site:** type the site's address. The app works out the site by itself. It has built-in support for MangaDex and for the two most common manga site themes (Madara and MangaThemesia), and reads the page structure of other sites.
- **Indexing:** the app first walks the site's whole comic list, then opens each comic's page to read its tags, artists, groups, series, characters, type and language. You can search right away; results grow as it goes. Indexing runs while the app is open and continues next time. Sites are checked for new comics every 6 hours you use the app.
- **Search** works on the local index, Violet-style:
  - `romance` matches a title or a tag
  - `tag:school_life` has that tag (`_` for spaces)
  - `artist:name`, `group:`, `series:`, `character:`, `language:`, `type:`
  - `-tag:horror` leaves a tag out
  - `source:mangadex` searches one site only
  - Autocomplete shows matching tags with how many comics have each.
- **Article sheet:** cover, artists, tags by namespace (tap any tag to search it), chapters, Read / Continue, Bookmark (hold for groups).
- **Viewer:** full screen, no page bar. Scroll view or book view (tap the sides to turn pages, right-to-left option). Tap the middle to show a small top bar.
- **Bookmark** with groups, **Read Record**, and **Settings**: theme, black mode, 4 result layouts, excluded tags, viewer type.

## Sites behind Cloudflare (luscious.net and others)

When a site answers the app with Cloudflare's "Just a moment…" check (HTTP 403), Spellbook switches that site to a hidden built-in browser and makes its requests from inside the site's own page, like a normal browser. If the check needs a tap, you get a **Verify** button: the site opens, you pass the check, and the app continues. Every comic also has **View on site**, which opens its page on the website inside the app.

Built-in support: MangaDex, E-Hentai, Luscious, Madara and MangaThemesia sites; other sites are read automatically.

## Building

See the GitHub steps from before. The workflow in `.github/workflows/build-apk.yml` builds the APK. The repository includes `android/app/src/main/AndroidManifest.xml` (app name Spellbook, internet permission); `flutter create . --platforms android --org com.folioreader --project-name folio_reader` fills in the rest, then `flutter build apk`.

## Limits

- Sites behind Cloudflare's "checking your browser" page, or that need a login, can't be indexed.
- Sites that build their pages with JavaScript (no comics in the HTML) can't be read automatically. They need a small adapter like `lib/engine/mangadex.dart`.
- Big sites take a while: tags need one request per comic. You can raise "simultaneous requests" in Settings, but sites may then block you.
- No offline downloads yet.

## Code layout

```
lib/
  main.dart               app, theme, tabs
  models.dart             SourceConfig, Article, Tag, Chapter …
  db.dart                 SQLite index of comics and tags, search, autocomplete
  query.dart              Violet-style query parser → SQL
  indexer.dart            background crawler
  store.dart              sources, bookmarks, record, settings
  net.dart                HTTP helpers
  engine/
    detect.dart           works out a site from its address
    heuristics.dart       generic page reading (lists, tags, chapters, images)
    engine.dart           generic, Madara and MangaThemesia engines
    mangadex.dart         MangaDex API
  screens/                search, search bar, article sheet, viewer, bookmark, record, sources, settings
test/widget_test.dart     heuristics and query tests
```
