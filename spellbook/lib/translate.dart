import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_language_id/google_mlkit_language_id.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'package:vision_ocr/vision_ocr.dart';

import 'ocr_cleanup.dart';

/// On-device page translation: Google ML Kit reads the text on a page and
/// translates it to English; the reader draws the English over the
/// original text. Language models download once (about 30 MB each) and
/// then work offline.
final PageTranslator pageTranslator = PageTranslator();

/// A translation step failed; [step] says which.
class TranslateException implements Exception {
  TranslateException(this.step, this.cause);
  final String step;
  final Object cause;
  @override
  String toString() => '$step failed: $cause';
}

class TranslatedBlock {
  const TranslatedBlock(this.rect, this.text);

  /// Where the original text is, in image pixels.
  final ui.Rect rect;
  final String text;
}

class PageTranslation {
  const PageTranslation(this.width, this.height, this.blocks, {this.note});
  final double width;
  final double height;
  final List<TranslatedBlock> blocks;

  /// Why nothing was translated (already English, no text, …).
  final String? note;
}

/// How a comic's `language:` tag maps to a text recognizer and a
/// translation source language.
class _Lang {
  const _Lang(this.script, this.code);
  final TextRecognitionScript script;
  final String? code; // null = detect from the text
}

const Map<String, _Lang> _byTag = {
  'japanese': _Lang(TextRecognitionScript.japanese, 'ja'),
  'chinese': _Lang(TextRecognitionScript.chinese, 'zh'),
  'korean': _Lang(TextRecognitionScript.korean, 'ko'),
  'spanish': _Lang(TextRecognitionScript.latin, 'es'),
  'french': _Lang(TextRecognitionScript.latin, 'fr'),
  'german': _Lang(TextRecognitionScript.latin, 'de'),
  'portuguese': _Lang(TextRecognitionScript.latin, 'pt'),
  'italian': _Lang(TextRecognitionScript.latin, 'it'),
  'indonesian': _Lang(TextRecognitionScript.latin, 'id'),
  'vietnamese': _Lang(TextRecognitionScript.latin, 'vi'),
  'polish': _Lang(TextRecognitionScript.latin, 'pl'),
  'dutch': _Lang(TextRecognitionScript.latin, 'nl'),
  'tagalog': _Lang(TextRecognitionScript.latin, 'tl'),
};

/// Apple Vision language codes for the iPhone text reader.
const Map<String, List<String>> _visionLanguages = {
  'japanese': ['ja-JP'],
  'chinese': ['zh-Hans', 'zh-Hant'],
  'korean': ['ko-KR'],
};

/// True when a comic with these language tags is already in English.
bool isEnglish(Iterable<String> languages) => languages.contains('english');

/// The language to translate from, from a comic's language tags.
String? translationHint(Iterable<String> languages) {
  for (final l in languages) {
    if (_byTag.containsKey(l)) return l;
  }
  return null;
}

class PageTranslator {
  final Map<String, Future<PageTranslation>> _cache = {};
  final Map<TextRecognitionScript, TextRecognizer> _recognizers = {};
  final Map<String, OnDeviceTranslator> _translators = {};
  final LanguageIdentifier _identifier = LanguageIdentifier(confidenceThreshold: 0.4);

  /// Translates one page (cached per address for this session).
  Future<PageTranslation> translate(String url, Uint8List bytes, String? hint) {
    return _cache.putIfAbsent(url, () => _run(bytes, hint)).catchError((Object e) {
      _cache.remove(url);
      throw e;
    });
  }

  Future<PageTranslation> _run(Uint8List bytes, String? hint) async {
    // Decode in Flutter and hand ML Kit raw pixels (no temp files, and
    // no reliance on Android's decoder for WebP/AVIF).
    double w;
    double h;
    Uint8List rgba;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      w = image.width.toDouble();
      h = image.height.toDouble();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      if (data == null) throw StateError('no pixel data');
      rgba = data.buffer.asUint8List();
    } catch (e) {
      throw TranslateException('Opening the image', e);
    }

    final lang = _byTag[hint] ?? const _Lang(TextRecognitionScript.japanese, null);
    final recognizer = _recognizers.putIfAbsent(lang.script, () => TextRecognizer(script: lang.script));

    // On iPhone, ML Kit only reads Latin script; Apple's own Vision reads
    // Japanese, Chinese and Korean.
    final useVision = Platform.isIOS && lang.script != TextRecognitionScript.latin;
    final List<OcrBlock> raw;
    try {
      if (useVision) {
        final lines = await VisionOcr.recognize(bytes, _visionLanguages[hint] ?? const []);
        raw = [
          for (final l in lines) OcrBlock(ui.Rect.fromLTWH(l.x, l.y, l.width, l.height), [l.text]),
        ];
      } else {
        final found = await recognizer.processImage(
          InputImage.fromBitmap(bitmap: rgba, width: w.toInt(), height: h.toInt()),
        );
        raw = [
          for (final b in found.blocks) OcrBlock(b.boundingBox, [for (final l in b.lines) l.text]),
        ];
      }
    } catch (e) {
      throw TranslateException('Reading the text (${useVision ? 'Apple Vision' : lang.script.name})', e);
    }

    // Pieces of the same speech bubble are merged, then each bubble's text
    // is cleaned up (hyphenated words, ¡ ¿ misreads, ALL CAPS) and becomes
    // one translation.
    final bubbles = mergeBubbles(raw);
    final sources = <(ui.Rect, String)>[];
    for (final b in bubbles) {
      final text = cleanOcrText(b.lines, lang: lang.code);
      final letters = text.replaceAll(RegExp(r'[\s\d\p{P}\p{S}]', unicode: true), '');
      if (letters.length < 2) continue; // page numbers, stray marks
      sources.add((b.rect, text));
    }
    if (sources.isEmpty) return PageTranslation(w, h, const [], note: 'No text found on this page.');

    var code = lang.code;
    if (code == null) {
      final all = sources.map((s) => s.$2).join(' ');
      try {
        code = await _identifier.identifyLanguage(all);
      } catch (e) {
        throw TranslateException('Detecting the language', e);
      }
    }
    if (code == 'en' || code == 'und') {
      return PageTranslation(w, h, const [], note: 'Already in English.');
    }
    final source = _languageFor(code);
    if (source == null) {
      return PageTranslation(w, h, const [], note: 'Can\'t translate from "$code" on this phone.');
    }
    final translator = _translators.putIfAbsent(
      source.bcpCode,
      () => OnDeviceTranslator(sourceLanguage: source, targetLanguage: TranslateLanguage.english),
    );
    try {
      final models = OnDeviceTranslatorModelManager();
      for (final c in {source.bcpCode, TranslateLanguage.english.bcpCode}) {
        if (!await models.isModelDownloaded(c)) await models.downloadModel(c);
      }
    } catch (e) {
      throw TranslateException('Downloading the ${source.name} language model', e);
    }
    final out = <TranslatedBlock>[];
    try {
      for (final (rect, text) in sources) {
        final english = (await translator.translateText(text)).trim();
        if (english.isNotEmpty) out.add(TranslatedBlock(rect, english));
      }
    } catch (e) {
      throw TranslateException('Translating', e);
    }
    return PageTranslation(w, h, out);
  }

  TranslateLanguage? _languageFor(String code) {
    final base = code.split('-').first.toLowerCase();
    for (final l in TranslateLanguage.values) {
      if (l.bcpCode == base) return l;
    }
    return null;
  }

  void clearCache() => _cache.clear();
}
