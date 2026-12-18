import 'dart:async';

import 'package:flutter/services.dart';

/// `maian://friend` links the OS opened the app with (PLAN_FRIENDS P0).
///
/// Android's FriendLinks.kt keeps at most one link, in memory only, and
/// says `pending` when one arrives; the link crosses only when Dart takes
/// it, and taking empties the slot. Nothing is taken before [start]'s
/// `ready` (the library is open), so a link that cold-started the app
/// waits on the native side instead of racing the database. The iPhone
/// bridge may hand the link over directly as `preview`.
///
/// Only friend invitations come through here: a pairing link
/// (`maian://pair`) or anything else is dropped, never shown as one.
class FriendLinkInbox {
  FriendLinkInbox({required this.onLink, MethodChannel? channel})
    : _channel = channel ?? defaultChannel;

  static const defaultChannel = MethodChannel('mai_an/friend_links');

  /// The longest link taken (the native side caps it the same way).
  static const maxLength = 32768;

  final void Function(String link) onLink;
  final MethodChannel _channel;
  bool _disposed = false;
  bool _started = false;

  /// Waits for [ready], then listens and takes what is waiting.
  Future<void> start(Future<void> ready) async {
    await ready;
    if (_disposed || _started) return;
    _started = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'pending':
          await _take();
        case 'preview':
          _deliver(call.arguments);
      }
    });
    await _take();
  }

  Future<void> _take() async {
    Object? link;
    try {
      link = await _channel.invokeMethod<String>('take');
    } on MissingPluginException {
      // No native side (tests, desktop): links come by paste or scan.
      return;
    } on PlatformException {
      return;
    }
    _deliver(link);
  }

  void _deliver(Object? link) {
    if (_disposed || link is! String) return;
    if (!isFriendLink(link)) return;
    onLink(link);
  }

  /// A friend invitation's shape (scheme and host); its contents are
  /// checked by the preview. Oversized links come through empty from the
  /// native side and show as damaged there.
  static bool isFriendLink(String link) {
    if (link.isEmpty) return true;
    if (link.length > maxLength) return false;
    final u = Uri.tryParse(link.trim());
    return u != null &&
        u.scheme.toLowerCase() == 'maian' &&
        u.host.toLowerCase() == 'friend';
  }

  void dispose() {
    _disposed = true;
    if (_started) _channel.setMethodCallHandler(null);
  }
}
