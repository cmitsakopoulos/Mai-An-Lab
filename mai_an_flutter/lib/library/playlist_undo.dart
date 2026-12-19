import 'dart:math';

import '../core/notify.dart';
import '../player/queue_store.dart';

/// The OS can launch a fresh process for Undo. Keep the operation behind an
/// opaque token in Application Support so song paths stay off the lock screen.
class PlaylistUndo {
  PlaylistUndo(this._prefs, {this.libraryReady});
  final Future<void>? libraryReady;
  final Prefs _prefs;
  static const _key = 'pending_playlist_removal';

  Future<String> remember(
    int playlist,
    List<String> paths,
    List<String> order,
  ) async {
    final random = Random.secure();
    final token = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    await _prefs.set(_key, {
      'token': token,
      'playlist': playlist,
      'paths': paths,
      'order': order,
      'expires': DateTime.now()
          .add(confirmWithButtonFor + const Duration(seconds: 30))
          .millisecondsSinceEpoch,
    });
    return 'playlist-undo:$token';
  }

  Future<void> restore(
    String token,
    Future<String?> Function(int, List<String>, List<String>) apply,
  ) async {
    final item = _prefs[_key];
    if (item is! Map || item['token'] != token) return;
    // Consume before yielding so a second tap cannot apply it twice.
    await _prefs.set(_key, null);
    if (item
        case {
          'expires': int expires,
          'playlist': int id,
          'paths': List<Object?> paths,
          'order': List<Object?> order,
        }
        when DateTime.now().millisecondsSinceEpoch <= expires &&
            paths.every((v) => v is String) &&
            order.every((v) => v is String)) {
      await libraryReady;
      final error = await apply(id, paths.cast<String>(), order.cast<String>());
      if (error != null) notify('Playlists', error, kind: NoticeKind.problem);
    }
  }

  void expire() {
    if (_prefs[_key] case {
      'expires': int expires,
    } when DateTime.now().millisecondsSinceEpoch > expires) {
      _prefs.set(_key, null).ignore();
    }
  }
}
