// Tests for site auto-detection heuristics and the search query parser.
// (Named widget_test.dart so `flutter create` doesn't add its counter test.)
import 'package:flutter_test/flutter_test.dart';
import 'package:folio_reader/engine/ehentai.dart';
import 'package:folio_reader/engine/hentai2read.dart';
import 'package:folio_reader/engine/heuristics.dart';
import 'package:folio_reader/engine/imhentai.dart';
import 'package:folio_reader/tags.dart';
import 'package:folio_reader/versions.dart';
import 'package:folio_reader/engine/luscious.dart';
import 'dart:ui';

import 'package:folio_reader/models.dart';
import 'package:folio_reader/engine/multporn.dart';
import 'package:folio_reader/engine/nhentai.dart';
import 'package:folio_reader/engine/eightmuses.dart';
import 'package:folio_reader/engine/engine.dart' show madaraTags;
import 'package:html/parser.dart' as hp;
import 'package:folio_reader/ocr_cleanup.dart';
import 'package:folio_reader/query.dart';
import 'package:html/parser.dart' as html_parser;

const _listHtml = '''
<html><body>
<header><nav class="main-menu">
  <a href="/genre/action/">Action</a><a href="/genre/romance/">Romance</a>
  <a href="/manga/">Manga</a><a href="/login">Login</a>
</nav></header>
<div class="list">
  <div class="card">
    <a href="/manga/blue-sky/"><img data-src="/covers/blue.jpg" src="/lazy.gif" alt="Blue Sky"></a>
    <h3><a href="/manga/blue-sky/">Blue Sky</a></h3>
    <a href="/genre/fantasy/">Fantasy</a>
    <a href="/manga/blue-sky/chapter-12/">Chapter 12</a>
  </div>
  <div class="card">
    <a href="/manga/red-moon/"><img src="/covers/red.jpg" alt="Red Moon"></a>
    <h3><a href="/manga/red-moon/">Red Moon</a></h3>
  </div>
  <div class="card">
    <a href="/manga/green-field/"><img src="/covers/green.jpg"></a>
    <h3><a href="/manga/green-field/">Green Field</a></h3>
  </div>
  <div class="card">
    <a href="/manga/gold-star/" title="Gold Star"><img src="/covers/gold.jpg"></a>
  </div>
</div>
<div class="pagination"><a href="/manga/page/2/" class="next page-numbers">Next</a></div>
<footer><a href="/about">About</a></footer>
</body></html>
''';

const _titleHtml = '''
<html><body>
<nav><a href="/genre/action/">Action</a></nav>
<div class="info">
  <h1>Blue Sky</h1>
  <div>Genres: <a href="/genre/fantasy/">Fantasy (120)</a>, <a href="/genre/school-life/">School Life</a></div>
  <div>Author: <a href="/author/aoi-sora/">Aoi Sora</a></div>
</div>
<ul class="chapter-list">
  <li><a href="/manga/blue-sky/chapter-3/">Chapter 3</a></li>
  <li><a href="/manga/blue-sky/chapter-2/">Chapter 2</a></li>
  <li><a href="/manga/blue-sky/chapter-1/">Chapter 1</a></li>
</ul>
</body></html>
''';

const _galleryHtml = '''
<html><body>
<div id="info"><h1>Some Gallery</h1>
  <a class="tag" href="/tag/glasses/"><span class="name">glasses</span><span class="count">12K</span></a>
  <a class="tag" href="/artist/someone/"><span class="name">someone</span></a>
  <a class="tag" href="/language/english/"><span class="name">english</span></a>
</div>
<div class="thumbs">
  <a href="/g/123/1/"><img src="/t/1.jpg"></a>
  <a href="/g/123/2/"><img src="/t/2.jpg"></a>
  <a href="/g/123/3/"><img src="/t/3.jpg"></a>
</div>
</body></html>
''';

const _chapterHtml = '''
<html><body>
<header><img src="/logo.png"></header>
<div class="reading-content">
  <div class="page-break"><img data-src=" https://cdn.example.com/p/1.jpg "></div>
  <div class="page-break"><img data-src="https://cdn.example.com/p/2.jpg"></div>
  <div class="page-break"><img data-src="https://cdn.example.com/p/3.jpg"></div>
</div>
</body></html>
''';


// Trimmed from the real e-hentai.org front page and a gallery page.
const _ehList = '''
<table class="itg gltc"><tbody>
<tr><th></th><th>Published</th><th>Title</th><th class="glhide">Uploader</th></tr>
<tr><td class="gl1c glcat"><div class="cn cta">Western</div></td><td class="gl2c"><div class="glthumb"><div><img alt="[KakoTheCruiser] Kiita" title="[KakoTheCruiser] Kiita" src="https://ehgt.org/w/02/843/03144-q8euyw5a.webp"></div></div></td>
<td class="gl3c glname"><a href="https://e-hentai.org/g/4371076/d7d5b897fe/"><div class="glink">[KakoTheCruiser] Kiita the Aeromorph Cheeta</div><div>
<div class="gt" title="language:english">english</div><div class="gt" title="artist:kakothecruiser">kakothecruiser</div>
<div class="gt" title="female:big breasts">f:big breasts</div><div class="gt" title="female:mecha girl">f:mecha girl</div></div></a></td>
<td class="gl4c glhide"><div><a href="https://e-hentai.org/uploader/Dropbear667">Dropbear667</a></div><div>3 pages</div></td></tr>
<tr><td class="gl1c glcat"><div class="cn ct4">Artist CG</div></td><td class="gl2c"><div class="glthumb"><div><img alt="x" src="data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==" data-src="https://ehgt.org/w/02/843/03039-ujzoyznt.webp"></div></div></td>
<td class="gl3c glname"><a href="https://e-hentai.org/g/4371075/2d54b731be/"><div class="glink">[Karasu-chan] Jessie</div><div>
<div class="gt" title="parody:cyberpunk">cyberpunk</div><div class="gt" title="character:jessie">jessie</div><div class="gt" title="other:nudity only">nudity only</div></div></a></td>
<td class="gl4c glhide"><div><a href="https://e-hentai.org/uploader/ninetydollardoujin">ninetydollardoujin</a></div><div>8 pages</div></td></tr>
</tbody></table>
<a id="dnext" href="https://e-hentai.org/?next=4371050">Next &gt;</a>
''';

const _ehGallery = '''
<div id="gdd"><table><tr><td class="gdt1">Length:</td><td class="gdt2">8 pages</td></tr></table></div>
<div id="taglist"><table><tbody>
<tr><td class="tc">parody:</td><td><div id="td_parody:cyberpunk" class="gtl"><a id="ta_parody:cyberpunk" href="https://e-hentai.org/tag/parody:cyberpunk">cyberpunk</a></div></td></tr>
<tr><td class="tc">other:</td><td><div id="td_other:nudity_only" class="gtl"><a id="ta_other:nudity_only" href="https://e-hentai.org/tag/other:nudity+only">nudity only</a></div></td></tr>
</tbody></table></div>
<div id="gdt" class="gt200"><a href="https://e-hentai.org/s/dfc880b783/4371075-1"><div title="Page 1: 0001.png"></div></a><a href="https://e-hentai.org/s/6915bdf8ef/4371075-2"><div title="Page 2: 0002.png"></div></a></div>
''';

void main() {
  group('comic list', () {
    final doc = html_parser.parse(_listHtml);
    const url = 'https://example.com/manga/';
    final items = findItems(doc, url, 'src');

    test('finds the comic cards and ignores menus and chapters', () {
      expect(items.map((a) => a.url).toList(), [
        'https://example.com/manga/blue-sky/',
        'https://example.com/manga/red-moon/',
        'https://example.com/manga/green-field/',
        'https://example.com/manga/gold-star/',
      ]);
    });

    test('titles, lazy covers and tags inside the card', () {
      expect(items[0].title, 'Blue Sky');
      expect(items[0].cover, 'https://example.com/covers/blue.jpg');
      expect(items[0].tags, contains(const Tag('tag', 'fantasy')));
      expect(items[0].tags, isNot(contains(const Tag('tag', 'action'))));
      expect(items[3].title, 'Gold Star');
    });

    test('next page link', () {
      expect(findNextUrl(doc, url), 'https://example.com/manga/page/2/');
    });
  });

  group('comic page', () {
    final doc = html_parser.parse(_titleHtml);
    const url = 'https://example.com/manga/blue-sky/';

    test('tags by namespace, without the site menu or counts', () {
      final tags = extractTags(doc.body!, url);
      expect(tags, containsAll(const [
        Tag('tag', 'fantasy'),
        Tag('tag', 'school life'),
        Tag('artist', 'aoi sora'),
      ]));
      expect(tags, isNot(contains(const Tag('tag', 'action'))));
    });

    test('chapters oldest first', () {
      final ch = findChapters(doc, url);
      expect(ch.map((c) => c.title).toList(), ['Chapter 1', 'Chapter 2', 'Chapter 3']);
    });
  });

  test('gallery with one image per page', () {
    final doc = html_parser.parse(_galleryHtml);
    const url = 'https://example.com/g/123/';
    final ch = findChapters(doc, url);
    expect(ch.length, 1);
    expect(ch.first.pageUrls, [
      'https://example.com/g/123/1/',
      'https://example.com/g/123/2/',
      'https://example.com/g/123/3/',
    ]);
    final tags = extractTags(doc.body!, url);
    expect(tags, containsAll(const [
      Tag('tag', 'glasses'),
      Tag('artist', 'someone'),
      Tag('language', 'english'),
    ]));
  });

  test('chapter images', () {
    final doc = html_parser.parse(_chapterHtml);
    expect(findPageImages(doc, 'https://example.com/manga/blue-sky/chapter-1/'), [
      'https://cdn.example.com/p/1.jpg',
      'https://cdn.example.com/p/2.jpg',
      'https://cdn.example.com/p/3.jpg',
    ]);
  });

  group('search queries', () {
    test('parses namespaces, exclusions and aliases', () {
      final t = parseQuery('blue tag:school_life -genre:horror author:Aoi');
      expect(t.length, 4);
      expect(t[0].ns, isNull);
      expect(t[1].ns, 'tag');
      expect(t[1].value, 'school life');
      expect(t[2].exclude, isTrue);
      expect(t[2].ns, 'tag');
      expect(t[3].ns, 'artist');
      expect(t[3].value, 'aoi');
    });

    test('builds SQL with one argument per placeholder', () {
      final w = buildWhere(parseQuery('blue tag:fantasy -artist:x source:one'),
          sources: {'a': 'One Site', 'b': 'Other'}, excluded: const [Tag('tag', 'gore')]);
      expect('?'.allMatches(w.sql).length, w.args.length);
      expect(w.args.first, 'a');
    });

    test('autocomplete token helpers', () {
      expect(lastToken('tag:a scho'), 'scho');
      expect(replaceLastToken('tag:a -scho', 'tag:school_life'), 'tag:a -tag:school_life ');
    });
  });

  group('e-hentai', () {
    test('list rows with namespaced tags, lazy covers and next link', () {
      final doc = html_parser.parse(_ehList);
      final items = parseEhList(doc, 'https://e-hentai.org/', 'eh');
      expect(items.length, 2);
      expect(items[0].title, '[KakoTheCruiser] Kiita the Aeromorph Cheeta');
      expect(items[0].url, 'https://e-hentai.org/g/4371076/d7d5b897fe/');
      expect(items[0].cover, 'https://ehgt.org/w/02/843/03144-q8euyw5a.webp');
      expect(items[0].tags, containsAll(const [
        Tag('language', 'english'),
        Tag('artist', 'kakothecruiser'),
        Tag('female', 'big breasts'),
        Tag('type', 'western'),
      ]));
      expect(items[1].cover, 'https://ehgt.org/w/02/843/03039-ujzoyznt.webp');
      expect(items[1].tags, containsAll(const [
        Tag('series', 'cyberpunk'),
        Tag('character', 'jessie'),
        Tag('other', 'nudity only'),
      ]));
      expect(parseEhNext(doc), 'https://e-hentai.org/?next=4371050');
    });

    test('gallery tags, page count and page links', () {
      final doc = html_parser.parse(_ehGallery);
      expect(parseEhTags(doc), const [Tag('series', 'cyberpunk'), Tag('other', 'nudity only')]);
      expect(ehPageCount(doc), 8);
      expect(parseEhThumbLinks(doc, 'https://e-hentai.org/g/4371075/2d54b731be/'), [
        'https://e-hentai.org/s/dfc880b783/4371075-1',
        'https://e-hentai.org/s/6915bdf8ef/4371075-2',
      ]);
    });

    test('search text uses e-hentai syntax', () {
      expect(ehSearchText('female:big_breasts -tag:guro series:cyberpunk elf'),
          'female:"big breasts\$" -"guro\$" parody:"cyberpunk\$" elf');
    });
  });

  group('luscious', () {
    test('album from the API', () {
      final a = parseLusciousAlbum({
        'id': '604760',
        'title': 'Frente Pelos',
        'url': '/albums/frente-pelos_604760/',
        'is_manga': true,
        'cover': {'url': '//cdnio.luscious.net/x/cover.jpg'},
        'language': {'title': 'English Language'},
        'content': {'title': 'Hentai'},
        'tags': [
          {'category': '', 'text': 'Big Breasts'},
          {'category': 'artist', 'text': 'Someone'},
          {'category': '', 'text': 'Female: Glasses'},
        ],
        'genres': [
          {'title': 'Comedy'},
        ],
      }, 'lus');
      expect(a.url, 'https://members.luscious.net/albums/frente-pelos_604760/');
      expect(a.cover, 'https://cdnio.luscious.net/x/cover.jpg');
      expect(a.tags, containsAll(const [
        Tag('tag', 'big breasts'),
        Tag('artist', 'someone'),
        Tag('female', 'glasses'),
        Tag('tag', 'comedy'),
        Tag('language', 'english'),
        Tag('type', 'hentai'),
        Tag('type', 'manga'),
      ]));
      expect(lusciousAlbumId(a.url), '604760');
    });

    test('picture address prefers the original', () {
      expect(
          lusciousPictureUrl({
            'url_to_original': '//w315.luscious.net/a/1.jpg',
            'thumbnails': [
              {'url': '//x/t.jpg'},
            ],
          }),
          'https://w315.luscious.net/a/1.jpg');
    });
  });

  group('violet tags', () {
    test('namespaces and types', () {
      expect(violetTags(const [
        Tag('mixed', 'group'),
        Tag('other', 'full color'),
        Tag('type', 'Artist CG'),
        Tag('language', 'translated'),
        Tag('language', 'English Language'),
        Tag('parody', 'cyberpunk'),
        Tag('female', 'big_breasts'),
      ]), const [
        Tag('tag', 'group'),
        Tag('tag', 'full color'),
        Tag('type', 'artistcg'),
        Tag('tag', 'translated'),
        Tag('language', 'english'),
        Tag('series', 'cyberpunk'),
        Tag('female', 'big breasts'),
      ]);
    });

    test('picture sets', () {
      expect(isPictureSet(const [Tag('type', 'Image Set')]), isTrue);
      expect(isPictureSet(const [Tag('type', 'pictures')]), isTrue);
      expect(isPictureSet(const [Tag('type', 'doujinshi')]), isFalse);
    });
  });

  group('hentai2read', () {
    test('images from the chapter script', () {
      const html = r'''<script>var gData = {
        'images' : ["\/k\/kisu_kara\/1\/hentai2read.com_kisu_kara_1_1.jpg","\/k\/kisu_kara\/1\/2.jpg"],
        'mainURL' : "x"};</script>''';
      expect(parseH2rImages(html), [
        'https://hentaicdn.com/hentai/k/kisu_kara/1/hentai2read.com_kisu_kara_1_1.jpg',
        'https://hentaicdn.com/hentai/k/kisu_kara/1/2.jpg',
      ]);
    });

    test('chapters and labelled tags', () {
      final doc = html_parser.parse('''
        <ul class="list list-simple-mini">
          <li><b>Parody</b> <a href="/hentai-list/category/original/">Original</a></li>
          <li><b>Artist</b> <a href="/hentai-list/artist/someone/">Someone</a></li>
          <li><b>Content</b> <a href="/hentai-list/category/big-breasts/">Big Breasts</a></li>
        </ul>
        <ul class="nav-chapters">
          <li><a href="https://hentai2read.com/kisu_kara/2/">2 - Second</a></li>
          <li><a href="https://hentai2read.com/kisu_kara/1/">1 - First</a></li>
        </ul>''');
      expect(parseH2rTags(doc, 'https://hentai2read.com/kisu_kara/'), const [
        Tag('series', 'original'),
        Tag('artist', 'someone'),
        Tag('tag', 'big breasts'),
      ]);
      expect(parseH2rChapters(doc, 'https://hentai2read.com/kisu_kara/').map((c) => c.id).toList(), [
        'https://hentai2read.com/kisu_kara/1/',
        'https://hentai2read.com/kisu_kara/2/',
      ]);
    });
  });

  group('image quality', () {
    test('largest srcset candidate and full-size links', () {
      expect(largestFromSrcset('a-300.jpg 300w, a-1200.jpg 1200w, a-800.jpg 800w'), 'a-1200.jpg');
      final doc = html_parser.parse('<a href="/full/1.jpg"><img src="/thumb/1.jpg"></a>');
      expect(fullImageOf(doc.querySelector('img')!, 'https://x.com/g/1/'), 'https://x.com/full/1.jpg');
    });

    test('one-image reader pages behind hash segments', () {
      final doc = html_parser.parse('''<div id="gdt">
        <a href="/s/aaaaaaaa11/77-1"><img src="t1"></a>
        <a href="/s/bbbbbbbb22/77-2"><img src="t2"></a>
        <a href="/s/cccccccc33/77-3"><img src="t3"></a></div>''');
      expect(galleryPageLinks(doc, 'https://x.com/g/77/abc/').length, 3);
    });
  });

  group('hentaifox family', () {
    test('every full-size page from the gallery script', () {
      const html = r'''<div class="gallery_thumb"><img class="lazy" data-src="https://i3.hentaifox.com/004/2534123/1t.jpg"></div>
        <input type="hidden" name="load_pages" id="load_pages" value="3">
        <script>var g_th = $.parseJSON('{"1":"j,1280,1807","2":"p,1280,1807","3":"w,1280,1807"}');</script>''';
      expect(imhentaiImages(html, 'https://hentaifox.com/gallery/123/'), [
        'https://i3.hentaifox.com/004/2534123/1.jpg',
        'https://i3.hentaifox.com/004/2534123/2.png',
        'https://i3.hentaifox.com/004/2534123/3.webp',
      ]);
    });

    test('falls back to the page count', () {
      const html = '<img data-src="//i3.hentaifox.com/004/9/cover.jpg"><input type="hidden" id="load_pages" value="2">';
      expect(imhentaiImages(html, 'https://hentaifox.com/gallery/9/'),
          ['https://i3.hentaifox.com/004/9/1.jpg', 'https://i3.hentaifox.com/004/9/2.jpg']);
    });

    test('tags by link type, without counts', () {
      final doc = html_parser.parse('''<div class="gallery_right">
        <ul class="tags"><a class="tag_btn" href="/tag/big-breasts/">big breasts <span class="badge">51234</span></a></ul>
        <ul class="artists"><a href="/artist/someone/">someone <span class="badge">12</span></a></ul>
        <ul class="parodies"><a href="/parody/original/">original</a></ul>
        <ul class="languages"><a href="/language/english/">english</a></ul>
        <a href="/category/doujinshi/">doujinshi</a></div>''');
      expect(imhentaiTags(doc, 'https://hentaifox.com/gallery/123/'), const [
        Tag('tag', 'big breasts'),
        Tag('artist', 'someone'),
        Tag('series', 'original'),
        Tag('language', 'english'),
        Tag('type', 'doujinshi'),
      ]);
    });
  });

  group('translator text cleanup', () {
    test('Spanish marks read as I, all caps, hyphenated words', () {
      expect(cleanOcrText(['ICLARO', 'QUE', 'SÍ!'], lang: 'es'), '¡Claro que sí!');
      expect(cleanOcrText(['IYO', 'TAMBIÉN!'], lang: 'es'), '¡Yo también!');
      expect(cleanOcrText(['IQUÉ', 'PASA?'], lang: 'es'), '¿Qué pasa?');
      expect(cleanOcrText(['ASÍ QUE', 'VAMOS A', 'DIVERTIR-', 'NOS MUCHO'], lang: 'es'),
          'Así que vamos a divertirnos mucho');
    });

    test('English is left alone apart from case', () {
      expect(cleanOcrText(['INTO THE', 'NIGHT!']), 'Into the night!');
      expect(cleanOcrText(['Already fine.']), 'Already fine.');
    });

    test('Japanese lines join without spaces', () {
      expect(cleanOcrText(['こんにちは', '世界']), 'こんにちは世界');
    });

    test('pieces of one bubble merge, separate bubbles stay apart', () {
      final merged = mergeBubbles([
        OcrBlock(const Rect.fromLTWH(100, 100, 80, 40), ['¡YO', 'TAMBIÉN!']),
        OcrBlock(const Rect.fromLTWH(95, 145, 90, 20), ['¡YO TAMBIÉN!']),
        OcrBlock(const Rect.fromLTWH(600, 900, 100, 60), ['OTRA', 'BURBUJA']),
      ]);
      expect(merged.length, 2);
      expect(merged.first.lines, ['¡YO', 'TAMBIÉN!', '¡YO TAMBIÉN!']);
    });
  });

  group('other languages', () {
    test('core titles drop the bracketed extras', () {
      expect(coreTitle('[Geso Smith] Ai Tokidoki Bonyuu (COMIC Kairakuten) [Spanish] [Neo Fansub]'),
          'ai tokidoki bonyuu');
      expect(coreTitle('(C99) [Circle (Artist)] Title Here | Translated Title [English]'), 'title here');
    });

    test('same comic across languages, different comics apart', () {
      expect(sameComic('[Geso Smith] Ai Tokidoki Bonyuu [Spanish]', '[Geso Smith] Ai Tokidoki Bonyuu [English] [Decensored]'), isTrue);
      expect(sameComic('[A] Ai Tokidoki Bonyuu', '[A] Ai Tokidoki Bonyuu 2'), isFalse);
      expect(sameComic('[A] Ai Tokidoki Bonyuu Ch. 2 [Spanish]', '[A] Ai Tokidoki Bonyuu Ch. 2 [English]'), isTrue);
      expect(sameComic('[A] Ai Tokidoki Bonyuu', '[A] Something Else Entirely'), isFalse);
    });
  });

  group('series volumes', () {
    test('volumes of one series, not the same comic or other series', () {
      expect(sameSeries('[A] Ai Tokidoki Bonyuu [English]', '[A] Ai Tokidoki Bonyuu 2 [English]'), isTrue);
      expect(sameSeries('[A] Summer Story Ch. 1', '[A] Summer Story Ch. 3'), isTrue);
      expect(sameSeries('[A] Hime Zenpen', '[A] Hime Kouhen'), isTrue);
      expect(sameSeries('[A] Ai Tokidoki Bonyuu [English]', '[A] Ai Tokidoki Bonyuu [Spanish]'), isFalse);
      expect(sameSeries('[A] Summer Story 2', '[A] Winter Tale 2'), isFalse);
    });

    test('volume numbers for ordering', () {
      expect(volumeNumber('[A] Summer Story Vol. 3 [English]'), 3);
      expect(volumeNumber('[A] Summer Story Ch.12'), 12);
      expect(volumeNumber('[A] Summer Story 2 (C99)'), 2);
      expect(volumeNumber('[A] Summer Story II'), 2);
      expect(volumeNumber('[A] Hime Kouhen'), 2);
      expect(volumeNumber('[A] Hime 前編'), 1);
      expect(volumeNumber('[A] Summer Story'), isNull);
      expect(volumeNumber('[A] Joshi Volley-bu JK, Netorareru. 3 Zenpen [English]'), 3.1);
      expect(volumeLabel('[A] Joshi Volley-bu JK, Netorareru. 3 Zenpen [English]'), '#3 · Part 1');
      expect(volumeLabel('[A] Hime Kouhen'), 'Part 2');
      expect(volumeLabel('[A] Summer Story Vol. 4'), '#4');
    });
  });

  group('vertical Japanese bubbles', () {
    test('columns of one bubble merge, read right to left', () {
      final merged = mergeBubbles([
        OcrBlock(const Rect.fromLTWH(200, 100, 30, 160), ['です']),
        OcrBlock(const Rect.fromLTWH(240, 100, 30, 180), ['これは']),
        OcrBlock(const Rect.fromLTWH(600, 100, 30, 150), ['別の']),
      ]);
      expect(merged.length, 2);
      expect(cleanOcrText(merged.first.lines), 'これはです');
    });
  });

  group('one reading language', () {
    List<String> langs(List<Tag> t, String title) =>
        [for (final x in keepReadingLanguage(t, title)) if (x.ns == 'language') x.name];
    test('HentaiFox-style language lists', () {
      expect(langs(const [Tag('language', 'english'), Tag('language', 'spanish'), Tag('tag', 'translated')], 'Parte 3'), ['spanish']);
      expect(langs(const [Tag('language', 'chinese'), Tag('language', 'english'), Tag('language', 'japanese')], 'x'), ['chinese']);
      expect(langs(const [Tag('language', 'english'), Tag('language', 'japanese')], 'Baby Bulla'), ['english']);
      expect(langs(const [Tag('language', 'english'), Tag('language', 'japanese')], 'リン エレン'), ['japanese']);
      expect(langs(const [Tag('language', 'english')], 'x'), ['english']);
    });
  });

  group('new sites', () {
    test('multporn xml + original images', () {
      const page = r'''{"jbx":"\/juicebox\/xml\/field\/node\/40928\/field_com_pages\/full?checksum=abc"}''';
      expect(multpornXmlUrl(page),
          'https://multporn.net/juicebox/xml/field/node/40928/field_com_pages/full?checksum=abc');
      const xml = '<image smallImageURL="s" largeImageURL="https://x/large/1.png" linkURL="https://x/full/1.png">'
          '<image largeImageURL="https://x/large/2.png">';
      expect(multpornImages(xml), ['https://x/full/1.png', 'https://x/large/2.png']);
      expect(drupalSlug('Teen Titans'), 'teen_titans');
    });
    test('multporn fields', () {
      final doc = hp.parse('<div class="field"><h3 class="field-label">Author: </h3><ul class="links"><li><a>Beetle</a></li></ul></div>'
          '<div class="field"><h3 class="field-label">Section: </h3><ul class="links"><li><a>Others</a></li></ul></div>'
          '<div class="field"><h3 class="field-label">Tags: </h3><ul class="links"><li><a>NTR</a></li></ul></div>');
      expect(multpornTags(doc).map((t) => t.token), ['artist:beetle', 'tag:ntr']);
    });
    test('8muses data and titles', () {
      String scramble(String s) => '!${String.fromCharCodes(s.codeUnits.map((c) => c >= 33 && c <= 126 ? 33 + (c - 33 + 47) % 94 : c))}';
      final html = '<script id="ractive-public" type="text/plain">${scramble('{"album":{"permalink":"A/B/Issue-3","displayName":"Issue 3"},"parents":[{"displayName":"JAB Comics"},{"displayName":"Ay Papi"}],"pictures":[{"publicUri":"xyz"}],"tags":[{"displayName":"milf"}]}').replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')}</script>';
      final d = eightMusesData(html);
      expect(d['album']['displayName'], 'Issue 3');
      final a = eightMusesArticle(d, 'em');
      expect(a.title, 'B - Issue 3');
      expect(a.tags.map((t) => t.token), ['artist:jab_comics', 'series:ay_papi', 'tag:milf']);
      expect(a.cover, 'https://comics.8muses.com/image/th/xyz.jpg');
      expect(eightMusesTitle('MilfToon-Comics/Lemonade/Lemonade-1', 'Lemonade 1'), 'Lemonade 1');
    });
    test('madara headings (AllPornComic)', () {
      Element(String h, String v) => '<div class="post-content_item"><div class="summary-heading"><h5>$h</h5></div><div class="summary-content"><div class="author-content"><a>$v</a></div></div></div>';
      final doc = hp.parse(Element('Characters', 'Raven') + Element('Parody', 'Teen Titans') + Element('Artist', 'Bob'));
      expect(madaraTags(doc).map((t) => t.token).toSet(), {'character:raven', 'series:teen_titans', 'artist:bob'});
    });
  });
  test('nhentai search syntax and tags', () {
    expect(nhentaiQuery('female:big_breasts -male:yaoi series:blue_archive glasses'),
        'tag:"big breasts" -tag:"yaoi" parody:"blue archive" glasses');
    expect(nhentaiTag({'type': 'category', 'name': 'Doujinshi'})?.token, 'type:doujinshi');
    expect(nhentaiTag({'type': 'parody', 'name': 'original'}), isNull);
  });
}
