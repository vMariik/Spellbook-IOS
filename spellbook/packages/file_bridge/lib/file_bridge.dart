import 'package:flutter/services.dart';

/// The iOS Files app: pick a file to read, or save one anywhere.
class FileBridge {
  static const MethodChannel _channel = MethodChannel('spellbook/file_bridge');

  /// Lets the person choose a file; returns its text, or null if cancelled.
  static Future<String?> pickText() => _channel.invokeMethod<String>('pick');

  /// Lets the person choose a file of any size; returns the path of a copy
  /// the app may move or delete, or null if cancelled.
  static Future<String?> pickFile() => _channel.invokeMethod<String>('pickFile');

  /// Lets the person choose where to save a copy of [path] (iCloud Drive,
  /// On My iPhone…). True if saved.
  static Future<bool> export(String path) async => await _channel.invokeMethod<bool>('export', {'path': path}) ?? false;
}
