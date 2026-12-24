import 'dart:async';

import 'listen.dart';
import 'protocol.dart';
import 'service.dart' show FriendLinkDown, FriendUnreachable;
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
/// Actions that only read or write what is held here. A page's answer to
/// one never waits for the roster, the endpoint or a friend.
const kFriendLocalActions = {
  'chats',
  'chat',
  'chat/send',
  'chat/retry',
  'chat/read',
  'chat/delete',
  'inbox',
  'inbox/read',
  'inbox/not_this',
  'inbox/delete',
  'shared',
  'shared/open',
  'presets',
  'presets/read',
  'presets/delete',
  'notify/kind',
  'notify/mute',
};

/// The kinds of friend notice that can be turned off one by one.
const kFriendNoticeKinds = {'message', 'song', 'listen', 'playlist', 'request'};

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
        Duration? ttl = kFriendInviteDefaultTtl;
        if (body.containsKey('ttl_ms')) {
          final ms = (body['ttl_ms'] as num?)?.toInt() ?? 0;
          ttl = ms <= 0 ? null : Duration(milliseconds: ms);
        } else if (body.containsKey('ttl_days')) {
          final days = (body['ttl_days'] as num?)?.toInt() ?? 0;
          ttl = days <= 0 ? null : Duration(days: days.clamp(1, 365));
        }
        final label = body['label'] is String ? body['label']! as String : null;
        final cap = (body['cap'] as num?)?.toInt() ?? kFriendInviteCap;
        final created = await rt.createInvite(ttl: ttl, label: label, cap: cap);
        String? svg;
        try {
          svg = qrSvg?.call(created.link);
        } catch (_) {}
        return {
          'link': created.link,
          'svg': ?svg,
          'invite': {
            'id': created.invite.id,
            'label': created.invite.label,
            'created_at': created.invite.createdAt,
            'expires_at': created.invite.expiresAt,
            'never_expires': created.invite.neverExpires,
            'cap': created.invite.cap,
          },
        };
      case 'invite/list':
        return {'invites': rt.invitesView()};
      case 'invite/revoke':
        final invId = body['id'];
        if (invId is! String || invId.isEmpty) {
          throw const FriendActionRefused('Which invitation?', 400);
        }
        await rt.revokeInvite(invId);
      case 'invite/regenerate':
        final invId = body['id'];
        if (invId is! String || invId.isEmpty) {
          throw const FriendActionRefused('Which invitation?', 400);
        }
        final created = await rt.regenerateInvite(invId);
        String? svg;
        try {
          svg = qrSvg?.call(created.link);
        } catch (_) {}
        return {
          'link': created.link,
          'svg': ?svg,
          'invite': {
            'id': created.invite.id,
            'label': created.invite.label,
            'created_at': created.invite.createdAt,
            'expires_at': created.invite.expiresAt,
            'never_expires': created.invite.neverExpires,
            'cap': created.invite.cap,
          },
        };
      case 'invite/close':
        await rt.closeInvite();
      case 'add':
        final link = body['link'];
        if (link is! String || link.trim().isEmpty) {
          throw const FriendActionRefused('Paste an invite link', 400);
        }
        final f = await rt.add(link.trim());
        return {
          'added': f.name,
          'delivered': f.isFriend || f.ask?.delivered == true,
          'mutual': f.isFriend,
        };
      case 'accept':
        await rt.accept(id);
        final delivered = !rt.store
            .messages(friend: id, outgoing: true)
            .any((m) => m.type == FriendType.addAccept && m.waiting);
        return {'accepted': true, 'delivered': delivered};
      case 'cancel':
        await rt.cancelRequest(id);
      case 'retry':
        await rt.retryPending(id.isEmpty ? null : id);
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
            cards: pick('cards', g.cards),
            library: pick('library', g.library),
            nowPlaying: pick('now_playing', g.nowPlaying),
            listenAlong: pick('listen_along', g.listenAlong),
            taste: pick('taste', g.taste),
          ),
        );
      case 'relay_only':
        await rt.setRelayOnly(body['on'] != false);
      case 'notify/kind':
        // A kind of friend notice on or off (T5).
        final kind = body['kind'];
        if (kind is! String || !kFriendNoticeKinds.contains(kind)) {
          throw const FriendActionRefused('Unknown kind of notice', 400);
        }
        final off = {...rt.store.notices.off};
        body['on'] == false ? off.add(kind) : off.remove(kind);
        rt.store.setNotices(off: off);
      case 'notify/mute':
        // One friend's notices muted or not (the chat's ⋯ menu).
        final id = body['identity'];
        if (id is! String || id.isEmpty) {
          throw const FriendActionRefused('Which friend?', 400);
        }
        final muted = {...rt.store.notices.muted};
        body['on'] == false ? muted.remove(id) : muted.add(id);
        rt.store.setNotices(muted: muted);
      case 'rotate':
        await rt.rotate();
      case 'rotate/dismiss':
        rt.store.rotateSuggested = false;
      case 'send':
        final to = body['to'];
        final uid = body['song_uid'];
        if (uid is! String || uid.isEmpty) {
          throw const FriendActionRefused('No song to send', 400);
        }
        final who = [
          if (to is List)
            for (final t in to)
              if (t is String) t,
          if (to is String) to,
        ];
        if (who.isEmpty) throw const FriendActionRefused('Pick a friend', 400);
        final note = body['note'];
        final start = body['start_ms'];
        final now = await rt.sendSong(
          who,
          uid,
          note: note is String ? note : null,
          startMs: start is num ? start.toInt() : null,
          wait: body['wait'] != false,
        );
        return {'sent': now, 'held': who.toSet().length - now};
      case 'inbox':
        return {'inbox': rt.cards.inbox(), 'sent': rt.cards.sent()};
      case 'inbox/read':
        if (body['key'] case final String k) {
          rt.cards.markRead(k);
        } else {
          rt.cards.markAllRead();
        }
        rt.inboxChanged();
      case 'inbox/not_this':
        rt.cards.notThis('${body['key'] ?? ''}');
        rt.inboxChanged();
      case 'inbox/delete':
        rt.cards.delete('${body['key'] ?? ''}');
        rt.inboxChanged();
      case 'share/get':
        final uid = rt.shares.playlistUid(body['playlist']);
        if (uid == null) {
          throw const FriendActionRefused(
            'That playlist is no longer here',
            404,
          );
        }
        return rt.shares.sharing(uid);
      case 'share/set':
        final raw = body['friends'];
        final who = <String, bool>{
          if (raw is List)
            for (final f in raw)
              if (f is Map && f['identity'] is String)
                f['identity'] as String: f['editable'] == true,
        };
        final n = await rt.setShares(body['playlist'], who);
        return {'shared': n};
      case 'shared':
        return {
          'incoming': rt.shares.incoming(),
          'outgoing': rt.shares.outgoing(),
        };
      case 'shared/open':
        final r = rt.shares.open('${body['key'] ?? ''}');
        rt.inboxChanged();
        return r;
      case 'shared/edit':
        final change = body['change'];
        if (change is! Map) throw const FriendActionRefused('No change', 400);
        await rt.editShared(
          '${body['key'] ?? ''}',
          change.cast<String, Object?>(),
        );
        return rt.shares.open('${body['key'] ?? ''}');
      case 'shared/save':
        final uid = rt.shares.save(
          '${body['key'] ?? ''}',
          asRule: body['as_rule'] == true,
        );
        rt.inboxChanged();
        return {'playlist': uid};
      case 'shared/delete':
        rt.shares.delete('${body['key'] ?? ''}');
        rt.inboxChanged();
      case 'player':
        return rt.listen.report(PlayerNow.fromJson(body)).toJson();
      case 'listen/join':
        final who = body['friend'];
        if (who is! String) throw const FriendActionRefused('Pick a friend');
        await rt.listen.join(who);
      case 'listen/leave':
        await rt.listen.leave();
      case 'listen/stop':
        await rt.listen.stopLeading();
      case 'listen/handover':
        await rt.listen.handOver('${body['device'] ?? ''}');
      case 'chats':
        return {'chats': rt.chats.list()};
      case 'chat':
        if (rt.store.friend(id) == null) {
          throw const FriendActionRefused('No such friend', 404);
        }
        final page = rt.chats.page(id, limit: _limit(body['limit']));
        return {'thread': page.items, 'more': page.more};
      case 'chat/send':
        final text = body['text'];
        if (text is! String || text.trim().isEmpty) {
          throw const FriendActionRefused('Type a message', 400);
        }
        // Pages pass wait: false: the bubble shows at once and its ticks
        // follow (C4).
        final sent = await rt.sendText(
          id,
          text,
          wait: body['wait'] != false,
          id: body['id'] as String?,
        );
        final page = rt.chats.page(id, limit: _limit(body['limit']));
        return {'sent': sent, 'thread': page.items, 'more': page.more};
      case 'chat/retry':
        // Tries what waits for this friend now (C4).
        unawaited(rt.retryPending(id));
      case 'chat/read':
        rt.chats.markRead(id);
        rt.inboxChanged();
      case 'chat/delete':
        rt.chats.delete('${body['key'] ?? ''}');
        rt.inboxChanged();
      case 'presets':
        return {'inbox': rt.presets.inbox(), 'sent': rt.presets.sent()};
      case 'presets/send':
        final to = body['to'];
        final who = [
          if (to is List)
            for (final t in to)
              if (t is String) t,
          if (to is String) to,
        ];
        if (who.isEmpty) throw const FriendActionRefused('Pick a friend', 400);
        final preset = body['preset'];
        if (preset is! Map) {
          throw const FriendActionRefused('No preset to send', 400);
        }
        final now = await rt.sendPreset(who, preset.cast<String, Object?>());
        return {'sent': now, 'held': who.toSet().length - now};
      case 'presets/read':
        if (body['key'] case final String k) {
          rt.presets.markRead(k);
        } else {
          rt.presets.markAllRead();
        }
        rt.inboxChanged();
      case 'presets/delete':
        rt.presets.delete('${body['key'] ?? ''}');
        rt.inboxChanged();
      case 'taste':
        await rt.taste.fetch(refresh: body['refresh'] == true);
        // Nested: the pages merge replies into their state, which has its
        // own 'friends'.
        return {'taste': rt.taste.view()};
      case 'taste/walk':
        return {'songs': rt.taste.walk(id)};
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

/// [e] as the words the Friends pages show. Each cause has its own words
/// (PLAN_FRIENDS P0): the other side unreachable, an invite that ran out
/// or was closed, this device without the household key or with its own
/// link down, a damaged link, this household's own invite, a household
/// already listed. What to do next is in the sentence.
/// A thread page size from a page: 20 to 5,000, 300 when not given (C5).
int _limit(Object? v) => v is int ? v.clamp(20, 5000) : 300;

String friendErrorText(Object e) => switch (e) {
  FriendActionRefused(:final message) => message,
  FriendNameNeeded() => 'Name your household first',
  FriendKeyNeeded() =>
    "This device doesn't have your household's key yet. Connect it once "
        'to Mai An on your computer (or another device of your household), '
        'then try again.',
  FriendProtocolError(reason: 'not_open') =>
    'This invite has run out or was closed. Ask them for a new one.',
  FriendProtocolError(reason: 'expired') =>
    'This invitation has expired. Ask them for a new one.',
  FriendProtocolError(reason: 'revoked') =>
    'They turned this invitation off. Ask them for a new one.',
  FriendProtocolError(reason: 'used') =>
    'This invitation has already been used. Ask them for a new one.',
  FriendProtocolError(reason: 'unknown_token') =>
    'Their devices are still catching up with this invitation. Try again in a '
        'moment.',
  FriendProtocolError(reason: 'busy') =>
    'Their Mai An is busy with too many requests right now. Wait a moment '
        'and try again.',
  FriendProtocolError(reason: 'self') =>
    "That's your own household's invite. Send it to a friend instead.",
  FriendProtocolError(reason: 'not_an_invite') =>
    "That isn't a Mai An friend invite. Ask them to send the link again, "
        'or scan their QR code.',
  FriendProtocolError(reason: 'bad_roster') =>
    "This invite is damaged or incomplete, so it couldn't be checked. Ask "
        'them to send it again, or scan their QR code.',
  FriendProtocolError(reason: 'duplicate') => 'Already listed in Friends.',
  FriendProtocolError(reason: 'rate_limited') =>
    'They had too many requests just now. Wait a minute and try again.',
  FriendProtocolError(reason: 'not_shared') =>
    'That playlist is no longer shared with you',
  FriendProtocolError(reason: 'read_only') =>
    'Only the owner can change this playlist',
  FriendProtocolError(:final reason) => 'Refused: $reason',
  FriendUnreachable() => _unreachableText(e),
  StateError(:final message) => message,
  ArgumentError(:final message) => '$message',
  FormatException(:final message) => message,
  _ => '$e',
};

/// Why [e] didn't arrive: this device's own link, a device that answered
/// but no longer takes requests on that invite, or nobody answering.
String _unreachableText(FriendUnreachable e) {
  for (Object? c = e; c != null; c = c is FriendUnreachable ? c.cause : null) {
    if (c is FriendLinkDown) {
      return "Mai An's friend link isn't running on this device. Try again "
          'in a moment.';
    }
    // maian_p2p closes a stranger's connection with these when the
    // invite's window is shut.
    final s = '$c';
    if (s.contains('not a friend') || s.contains('add window over')) {
      return 'Their Mai An answered, but this invite has run out or was '
          'closed. Ask them for a new one.';
    }
  }
  return "Couldn't reach them: their Mai An may be closed or asleep, and "
      'an invite only works while Mai An is open there. Ask them to open '
      'Mai An and keep it on screen, then try again.';
}
