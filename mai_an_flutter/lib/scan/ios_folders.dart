import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Settings stores only an opaque reference. The native plugin keeps the
/// device-local bookmark and an open scope for playback of indexed paths.
class IosFolders {
  static const _channel = MethodChannel('mai_an/files_folders');
  static bool get enabled => defaultTargetPlatform == TargetPlatform.iOS;
  static bool isReference(String value) => value.startsWith('ios-files:');
  static const unavailable =
      'Files folder unavailable. Choose the folder again in Settings → Storage.';
  static Map<String, String> _roots = {};

  static Future<String?> pick({required bool download}) async {
    try {
      return await _channel.invokeMethod<String>('pick', download);
    } on PlatformException {
      throw const FolderAccessException(
        'Could not access that folder. Choose an available folder in Files.',
      );
    }
  }

  static Future<Map<String, String>> restore(
    Iterable<String> choices, {
    bool startup = false,
  }) async {
    final ids = choices.where(isReference).toSet().toList();
    _roots =
        await _channel.invokeMapMethod<String, String>('restore', {
          'ids': ids,
          'startup': startup,
        }) ??
        {};
    return _roots;
  }

  static String? referenceFor(String root) {
    for (final entry in _roots.entries) {
      if (entry.value == root) return entry.key;
    }
    return null;
  }

  static Future<Map<String, double>> listAudio(
    String id,
    List<String> extensions,
  ) async {
    try {
      return (await _channel.invokeMapMethod<String, double>('list', {
        'id': id,
        'extensions': extensions,
      }))!;
    } on PlatformException {
      throw const FolderAccessException(unavailable);
    }
  }

  /// The provider supplies each file's contents before the existing Dart
  /// tag reader runs. Release the coordinated read even on a parser error.
  static Future<T> read<T>(
    String id,
    List<String> paths,
    Future<T> Function() action,
  ) async {
    final String lease;
    try {
      lease = (await _channel.invokeMethod<String>('beginRead', {
        'id': id,
        'paths': paths,
      }))!;
    } on PlatformException {
      throw const FolderAccessException(unavailable);
    }
    try {
      return await action();
    } finally {
      await _channel.invokeMethod<void>('endRead', lease);
    }
  }

  static Future<String> publish(
    String id,
    String source,
    List<String> components,
  ) async {
    try {
      return (await _channel.invokeMethod<String>('publish', {
        'id': id,
        'source': source,
        'components': components,
      }))!;
    } on PlatformException {
      throw const FolderAccessException(
        'Could not save to the selected Files folder. Check its permissions '
        'and free space, then retry.',
      );
    }
  }
}

class FolderAccessException implements Exception {
  const FolderAccessException(this.message);
  final String message;
  @override
  String toString() => message;
}
