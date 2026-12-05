/// Cleaning up what the text reader found on a comic page before it's
/// translated: merging the pieces of one speech bubble, and fixing the
/// usual misreads of manga lettering (ALL CAPS, words hyphenated across
/// lines, Spanish ¡ ¿ read as I).
library;

import 'dart:math' as math;
import 'dart:ui';

class OcrBlock {
  OcrBlock(this.rect, this.lines);
  Rect rect;
  final List<String> lines;
}

/// Merges blocks that belong to the same speech bubble: they overlap
/// sideways and sit closer vertically than about one line height.
List<OcrBlock> mergeBubbles(List<OcrBlock> blocks) {
  final items = [...blocks];
  var changed = true;
  while (changed) {
    changed = false;
    outer:
    for (var i = 0; i < items.length; i++) {
      for (var j = i + 1; j < items.length; j++) {
        if (_sameBubble(items[i], items[j])) {
          final a = items[i];
          final b = items[j];
          // Vertical text reads right to left; horizontal top to bottom.
          final first = _isColumn(a) && _isColumn(b)
              ? (a.rect.right >= b.rect.right ? a : b)
              : (a.rect.top <= b.rect.top ? a : b);
          final second = identical(first, a) ? b : a;
          items[i] = OcrBlock(a.rect.expandToInclude(b.rect), [...first.lines, ...second.lines]);
          items.removeAt(j);
          changed = true;
          break outer;
        }
      }
    }
  }
  return items;
}

double _lineHeight(OcrBlock b) => b.rect.height / math.max(1, b.lines.length);

bool _isColumn(OcrBlock b) => b.rect.height > b.rect.width * 1.8;

bool _sameBubble(OcrBlock a, OcrBlock b) {
  // Vertical (Japanese) text: columns side by side, overlapping in height,
  // closer than about one column width.
  if (_isColumn(a) && _isColumn(b)) {
    final overlapY = math.min(a.rect.bottom, b.rect.bottom) - math.max(a.rect.top, b.rect.top);
    final shorter = math.min(a.rect.height, b.rect.height);
    final gapX = math.max(a.rect.left, b.rect.left) - math.min(a.rect.right, b.rect.right);
    final column = math.max(a.rect.width, b.rect.width);
    if (overlapY >= shorter * 0.4 && gapX < column * 0.9) return true;
  }
  final overlapX = math.min(a.rect.right, b.rect.right) - math.max(a.rect.left, b.rect.left);
  final narrower = math.min(a.rect.width, b.rect.width);
  if (narrower <= 0 || overlapX < narrower * 0.3) return false;
  final gap = math.max(a.rect.top, b.rect.top) - math.min(a.rect.bottom, b.rect.bottom);
  final line = math.max(_lineHeight(a), _lineHeight(b));
  return gap < line * 0.9;
}

final RegExp _cjkRe = RegExp(r'[぀-ヿ㐀-鿿가-힯]');

/// Joins a bubble's lines into one clean sentence for the translator.
/// [lang] is the source language code when known (e.g. `es`).
String cleanOcrText(List<String> lines, {String? lang}) {
  final parts = [for (final l in lines) l.trim()]..removeWhere((l) => l.isEmpty);
  if (parts.isEmpty) return '';
  final cjk = parts.any(_cjkRe.hasMatch);
  if (cjk) return parts.join();

  // Rejoin words split across lines: "DIVER-" + "TIRNOS".
  final b = StringBuffer(parts.first);
  for (var i = 1; i < parts.length; i++) {
    final prev = b.toString();
    if (RegExp(r'\p{L}-$', unicode: true).hasMatch(prev) &&
        RegExp(r'^\p{L}', unicode: true).hasMatch(parts[i])) {
      final cut = prev.substring(0, prev.length - 1);
      b
        ..clear()
        ..write(cut)
        ..write(parts[i]);
    } else {
      b
        ..write(' ')
        ..write(parts[i]);
    }
  }
  var text = b.toString().replaceAll(RegExp(r'\s+'), ' ').trim();

  // Spanish opening marks read as I, l, | or 1: "ICLARO" → "¡CLARO".
  if (lang == 'es') text = _fixSpanishMarks(text, spanish: true);

  // ALL CAPS lettering → normal sentences (translators do much better).
  final letters = text.replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');
  final upper = letters.replaceAll(RegExp(r'[^\p{Lu}]', unicode: true), '');
  if (letters.length >= 3 && upper.length >= letters.length * 0.7) {
    text = _sentenceCase(text);
  }
  return text;
}

String _fixSpanishMarks(String text, {required bool spanish}) {
  // Only touch a leading I-like mark that's glued to an upper-case word, or
  // (in known Spanish) a lone "I" — English "I" never appears in Spanish.
  return text.replaceAllMapped(
    RegExp(r'(^|[\s.!?¡¿…])[Il|1i](?=[A-ZÁÉÍÓÚÑÜ¿¡]{2,}|[A-ZÁÉÍÓÚÑÜ][a-záéíóúñü])'),
    (m) {
      final rest = text.substring(m.end);
      final sentence = RegExp(r'^[^.!?]*[.!?]').firstMatch(rest)?.group(0) ?? rest;
      final mark = sentence.trimRight().endsWith('?') ? '¿' : '¡';
      return '${m[1]}$mark';
    },
  ).replaceAllMapped(
    RegExp(r'(^|\s)I(\s)'),
    (m) => spanish ? '${m[1]}¡${m[2]}' : m[0]!,
  );
}

String _sentenceCase(String text) {
  final lower = text.toLowerCase();
  final out = StringBuffer();
  var capitalize = true;
  for (final ch in lower.split('')) {
    if (capitalize && RegExp(r'\p{L}', unicode: true).hasMatch(ch)) {
      out.write(ch.toUpperCase());
      capitalize = false;
    } else {
      out.write(ch);
    }
    if ('.!?¡¿…'.contains(ch)) capitalize = true;
  }
  return out.toString();
}
