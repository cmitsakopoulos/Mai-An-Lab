import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/friends.dart';

import '../core/notify.dart';
import '../sync/friend_link_inbox.dart';
import '../sync/friends_phone.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart' show ModernTextField;
import 'settings_page.dart' show Dim;

/// Shows the invitation in [link] (a tapped `maian://friend` link,
/// PLAN_FRIENDS P0) and sends a request only when the user says so:
/// Cancel, or closing it, sends nothing. A link that arrives while one is
/// on screen is dropped rather than swapped in under the user's finger.
Future<void> showFriendInvitePreview(
  BuildContext context,
  PhoneFriends friends,
  String link,
) async {
  if (friends.previewing) return;
  friends.previewing = true;
  try {
    await showDialog<void>(
      context: context,
      builder: (_) => FriendInvitePreview(friends: friends, link: link),
    );
  } finally {
    friends.previewing = false;
  }
}

/// The invitation: whose it is (checked offline against its signature),
/// what being friends shares, and the name this household sends as.
class FriendInvitePreview extends StatefulWidget {
  const FriendInvitePreview({
    super.key,
    required this.friends,
    required this.link,
  });

  final PhoneFriends friends;
  final String link;

  @override
  State<FriendInvitePreview> createState() => _FriendInvitePreviewState();
}

class _FriendInvitePreviewState extends State<FriendInvitePreview> {
  final _name = TextEditingController();
  bool _checking = true;
  bool _busy = false;
  FriendInvite? _invite;
  String? _ownName;
  String? _safetyCode;
  bool _mutualPendingIn = false;
  String? _problem;
  String? _nameError;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// Checks the link without sending anything: its shape, its roster's
  /// signature, and whether it is this household's own or already listed.
  Future<void> _check() async {
    String? problem;
    FriendInvite? invite;
    try {
      final link = widget.link.trim();
      final inv = link.length > FriendLinkInbox.maxLength
          ? null
          : FriendInvite.parse(link);
      if (inv == null) {
        problem = friendErrorText(const FriendProtocolError('not_an_invite'));
      } else if (!await inv.roster.verify()) {
        problem = friendErrorText(const FriendProtocolError('bad_roster'));
      } else {
        final f = widget.friends;
        await f.whenReady();
        if (f.state['starting'] == true) await f.tick();
        final s = f.state;
        final listed = <String, Map<Object?, Object?>>{
          for (final x in (s['friends'] as List?) ?? const [])
            if (x is Map && x['identity'] is String)
              x['identity']! as String: x,
        };
        final existing = listed[inv.roster.identity];
        final existingState = existing == null
            ? null
            : '${existing['state'] ?? ''}';
        final existingFailed =
            existingState == 'pendingOut' &&
            existing?['pending_status'] == 'failed';
        if (s['available'] == false) {
          problem =
              "Friends can't run on this phone: its link library is missing.";
        } else if (s['identity'] == inv.roster.identity) {
          problem = friendErrorText(const FriendProtocolError('self'));
        } else if (existingState != null &&
            existingState != 'pendingIn' &&
            !existingFailed) {
          problem = friendErrorText(const FriendProtocolError('duplicate'));
        } else {
          invite = inv;
          _mutualPendingIn = existingState == 'pendingIn';
          _ownName = s['name'] as String?;
          _safetyCode = friendSafetyCodeOrNull(
            s['identity'] as String?,
            inv.roster.identity,
          );
        }
      }
    } catch (_) {
      problem = friendErrorText(const FriendProtocolError('bad_roster'));
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      _invite = invite;
      _problem = problem;
    });
  }

  Future<void> _send() async {
    final invite = _invite;
    if (_busy || invite == null) return;
    final name = _name.text.trim();
    if (_ownName == null && name.isEmpty) {
      setState(() => _nameError = 'Type a name for your household');
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
      _nameError = null;
    });
    try {
      if (_ownName == null) {
        await widget.friends.act('name', {'name': name});
        _ownName = name;
      }
      if (_mutualPendingIn) {
        final r = await widget.friends.act('accept', {
          'identity': invite.roster.identity,
        });
        if (!mounted) return;
        Navigator.of(context).pop();
        notify(
          'Friends',
          r['delivered'] == false
              ? 'You and ${invite.roster.name} are friends. They will see it '
                    'next time their Mai An is reachable.'
              : 'You and ${invite.roster.name} are friends!',
        );
        return;
      }
      final r = await widget.friends.act('add', {'link': widget.link.trim()});
      if (!mounted) return;
      // Nothing ran (the library isn't open for writing): not a success.
      if (r['added'] == null) {
        setState(
          () => _problem =
              'Friends are still starting on this phone. Try again in a '
              'moment.',
        );
        return;
      }
      Navigator.of(context).pop();
      final who = r['added'] ?? invite.roster.name;
      if (r['mutual'] == true) {
        notify('Friends', 'You and $who are friends!');
      } else if (r['delivered'] == false) {
        notify(
          'Friends',
          'Request saved. $who’s Mai An isn’t reachable right now; we’ll '
              'deliver it automatically.',
        );
      } else {
        notify(
          'Friends',
          'Request delivered to $who. Waiting for them to accept.',
        );
      }
    } on FriendActionRefused catch (e) {
      if (mounted) setState(() => _problem = e.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _problem =
              "Friends couldn't send the request. Check Settings → Friends "
              'and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final invite = _invite;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        backgroundColor: context.tones.surface,
        title: Text(
          'Friend invitation',
          style: TextStyle(color: context.tones.text),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              if (_checking) const LinearProgressIndicator(),
              if (invite != null) ...[
                Text(
                  _mutualPendingIn
                      ? '“${invite.roster.name}” already asked to be friends'
                      : '“${invite.roster.name}” wants to be friends',
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Dim(
                  _mutualPendingIn
                      ? 'Accepting makes you friends right away — no need to '
                            'send another request.'
                      : 'The invitation is signed by that household. Check you '
                            'know who sent you the link.',
                  size: 13,
                ),
                const Dim(
                  'Friends see song names and what you choose to share. '
                  'Music never leaves your household, and friends never '
                  'learn your files, logins or where your devices are.',
                  size: 13,
                ),
                if (_safetyCode case final code?)
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: context.tones.surface2,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        const Dim('Safety code (optional check)', size: 12),
                        Text(
                          code,
                          key: const ValueKey('preview-safety-code'),
                          style: TextStyle(
                            color: context.tones.text,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Dim(
                          'If you want to be sure, check this code matches on '
                          'their Mai An.',
                          size: 12,
                        ),
                      ],
                    ),
                  ),
                if (_ownName case final own?)
                  Dim('Sending as “$own”', size: 13)
                else
                  ModernTextField(
                    fieldKey: const ValueKey('friend-invite-name'),
                    label: 'Your household',
                    hint: 'What friends call your household',
                    controller: _name,
                    error: _nameError,
                  ),
              ],
              if (_problem case final p?)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    p,
                    style: TextStyle(color: context.tones.ink(Tokens.amber)),
                  ),
                ),
              if (_busy) const LinearProgressIndicator(),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(invite == null && !_checking ? 'Close' : 'Cancel'),
          ),
          if (invite != null)
            FilledButton(
              onPressed: _busy ? null : _send,
              child: Text(_mutualPendingIn ? 'Accept' : 'Send request'),
            ),
        ],
      ),
    );
  }
}
