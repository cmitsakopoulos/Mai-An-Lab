import 'protocol.dart';
import 'service.dart' show FriendUnreachable;
import 'runtime.dart';
import 'store.dart';

/// A Friends page action that can't be done, in the words the page shows.
class FriendActionRefused implements Exception {
  const FriendActionRefused(this.message, [this.status = 409]);
  final String message;

  /// The HTTP status the Companion answers with.
  final int status;

  @override
  String toString() => message;
}

/// Runs the Friends page's [action] with [body] on [rt], the same on the
/// phone and the Companion. Returns what the page needs beyond the state
/// (`link` and `svg` for an invite, `added` for an add); throws
/// [FriendActionRefused].
///
/// [makeKey] runs before naming: the identity is sealed under the
/// household key, so a device that never had one makes it then. [qrSvg]
/// draws the invite's QR code.
Future<Map<String, Object?>> friendAction(
  FriendsRuntime rt,
  String action,
  Map<String, Object?> body, {
  Future<void> Function()? makeKey,
  String? Function(String link)? qrSvg,
}) async {
  final id = body['identity'] is String ? body['identity']! as String : '';
  try {
    switch (action) {
      case 'name':
        final n = body['name'];
        if (n is! String || n.trim().isEmpty) {
          throw const FriendActionRefused(
            'Type a name for your household',
            400,
          );
        }
        await makeKey?.call();
        await rt.setName(n);
      case 'invite':
        final link = await rt.invite();
        String? svg;
        try {
          svg = qrSvg?.call(link);
        } catch (_) {}
        return {'link': link, 'svg': ?svg};
      case 'invite/close':
        await rt.closeInvite();
      case 'add':
        final link = body['link'];
        if (link is! String || link.trim().isEmpty) {
          throw const FriendActionRefused('Paste an invite link', 400);
        }
        final f = await rt.add(link.trim());
        return {'added': f.name};
      case 'accept':
        await rt.accept(id);
      case 'decline':
        await rt.decline(id);
      case 'remove':
        await rt.remove(id);
      case 'rename':
        rt.rename(id, body['name'] is String ? body['name']! as String : '');
      case 'grants':
        final f = rt.store.friend(id);
        if (f == null) throw const FriendActionRefused('No such friend', 404);
        final g = f.grants;
        bool pick(String k, bool v) => body[k] is bool ? body[k]! as bool : v;
        rt.setGrants(
          id,
          FriendGrants(
            taste: g.taste,
            cards: pick('cards', g.cards),
            library: pick('library', g.library),
            nowPlaying: pick('now_playing', g.nowPlaying),
            listenAlong: pick('listen_along', g.listenAlong),
          ),
        );
      case 'relay_only':
        await rt.setRelayOnly(body['on'] != false);
      case 'rotate':
        await rt.rotate();
      case 'rotate/dismiss':
        rt.store.rotateSuggested = false;
      default:
        throw const FriendActionRefused('Unknown action', 404);
    }
  } on FriendActionRefused {
    rethrow;
  } catch (e) {
    throw FriendActionRefused(friendErrorText(e));
  }
  return const {};
}

/// [e] as the words the Friends pages show.
String friendErrorText(Object e) => switch (e) {
  FriendActionRefused(:final message) => message,
  FriendNameNeeded() => 'Name your household first',
  FriendProtocolError(reason: 'not_open') =>
    'That invite has run out or was closed. Ask for a new one.',
  FriendProtocolError(reason: 'self') => "That's this household's own invite",
  FriendProtocolError(reason: 'not_an_invite') =>
    "That isn't a Mai An friend invite",
  FriendProtocolError(reason: 'bad_roster') =>
    "That invite couldn't be checked",
  FriendProtocolError(reason: 'duplicate') => 'Already listed in Friends.',
  FriendProtocolError() => 'The other device refused this request.',
  FriendUnreachable() =>
    "Couldn't reach them. The device that showed the invite must be online.",
  StateError(:final message) => message,
  ArgumentError(:final message) => '$message',
  FormatException(:final message) => message,
  _ => '$e',
};
