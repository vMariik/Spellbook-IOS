import 'package:flutter/services.dart';

/// One line of text Apple Vision found, in image pixels (top-left origin).
class VisionLine {
  const VisionLine(this.text, this.x, this.y, this.width, this.height);
  final String text;
  final double x;
  final double y;
  final double width;
  final double height;
}

/// Apple Vision text recognition (iOS). Reads Japanese, Korean and Chinese,
/// which Google ML Kit can't do on iPhone yet.
class VisionOcr {
  static const MethodChannel _channel = MethodChannel('spellbook/vision_ocr');

  /// [languages] are Vision codes like `ja-JP`, `ko-KR`, `zh-Hans`; empty
  /// means detect automatically (iOS 16+).
  static Future<List<VisionLine>> recognize(Uint8List imageBytes, List<String> languages) async {
    final raw = await _channel.invokeMethod<List<dynamic>>('recognize', {
      'bytes': imageBytes,
      'languages': languages,
    });
    return [
      for (final l in raw ?? const [])
        if (l is Map)
          VisionLine(
            (l['text'] ?? '').toString(),
            (l['x'] as num).toDouble(),
            (l['y'] as num).toDouble(),
            (l['w'] as num).toDouble(),
            (l['h'] as num).toDouble(),
          ),
    ];
  }
}
