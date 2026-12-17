import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/friends.dart';

import '../sync/friends_phone.dart';
import '../sync/p2p_link.dart';

/// The OS may deliver before Dart starts. Install the handler before draining
/// the single pending URL. A new link never replaces a preview under a tap.
///
/// On a cold launch the library may still be opening: the pending URL stays
/// with the scene bridge until [PhoneFriends.whenReady], so it is never taken
/// only to find Friends unavailable.
class FriendLinks {
  static const _channel = MethodChannel('mai_an/friend_links');
  bool _disposed = false;

  Future<void> start(BuildContext context, PhoneFriends friends) async {
    await friends.whenReady();
    if (_disposed || !context.mounted) return;
    void receive(Object? value) {
      if (context.mounted && value is String) {
        unawaited(reviewFriend(context, friends, link: value));
      }
    }

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'preview') receive(call.arguments);
    });
    try {
      receive(await _channel.invokeMethod<String>('take'));
    } on MissingPluginException {
      // Widget tests and builds without a scene bridge still support paste.
    }
  }

  void dispose() {
    _disposed = true;
    _channel.setMethodCallHandler(null);
  }
}

/// Version 1 as emitted by the current phone and Companion. Only contact
/// the named device. A missing d would allow trying the entire roster.
Future<FriendInvite?> verifiedInvitation(String input) async {
  if (input.length > 32768) return null;
  final link = input.trim();
  try {
    final uri = Uri.parse(link);
    if (uri.scheme != 'maian' ||
        uri.authority != 'friend' ||
        uri.path.isNotEmpty ||
        uri.hasFragment ||
        uri.query.split('&').length != 4) {
      return null;
    }
    final fields = uri.queryParametersAll;
    for (final field in const ['v', 't', 'd', 'r']) {
      if (fields[field]?.length != 1) return null;
    }
    final inv = FriendInvite.parse(link);
    if (inv == null || inv.device == null || !await inv.roster.verify()) {
      return null;
    }
    final roster = inv.roster;
    if (roster.name.trim().isEmpty ||
        RegExp(
          r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]',
        ).hasMatch(roster.name) ||
        roster.devices.any(
          (d) => d.relay != null && p2pRelayUrl(d.relay!) == null,
        )) {
      return null;
    }
    return inv;
  } catch (_) {
    return null;
  }
}

Future<void> reviewFriend(
  BuildContext context,
  PhoneFriends friends, {
  String? link,
}) async {
  if (friends.previewing) return;
  friends.previewing = true;
  try {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _Invitation(friends: friends, link: link),
      ),
    );
  } finally {
    friends.previewing = false;
  }
}

class _Invitation extends StatefulWidget {
  const _Invitation({required this.friends, this.link});

  final PhoneFriends friends;
  final String? link;

  @override
  State<_Invitation> createState() => _InvitationState();
}

class _InvitationState extends State<_Invitation> {
  final _name = TextEditingController();
  final _text = TextEditingController();
  FriendInvite? _invite;
  String? _problem;
  String? _ownName;
  bool _relayOnly = true;
  bool _busy = false;
  bool _sent = false;
  bool _paste = false;

  @override
  void initState() {
    super.initState();
    final link = widget.link;
    _paste = link == null;
    if (link != null) unawaited(_verify(link));
  }

  @override
  void dispose() {
    _name.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _verify(String text) async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final invite = await verifiedInvitation(text);
      if (!mounted) return;
      if (invite == null) {
        _problem = 'Invalid friend invitation. Ask for a fresh link.';
        return;
      }
      final local = await widget.friends.inspect();
      if (!mounted) return;
      if (local['identity'] == invite.roster.identity) {
        _problem = 'This is your own household.';
        return;
      }
      if (_listed(local, invite.roster.identity)) {
        _paste = false;
        _problem =
            'Already listed in Friends. Check Settings → Friends for its status.';
        return;
      }
      _ownName = local['name'] as String?;
      _relayOnly = local['relay_only'] != false;
      _paste = false;
      _text.clear();
      _invite = invite;
    } catch (_) {
      _problem =
          'Friends is unavailable. Open Settings → Friends and try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _listed(Map<String, Object?> snapshot, String identity) =>
      (snapshot['friends'] as List).any((f) => f['identity'] == identity);

  Future<void> _send() async {
    final invite = _invite;
    if (_busy || _sent || invite == null) return;
    if (_ownName == null && _name.text.trim().isEmpty) {
      setState(() => _problem = 'Enter a name for your household.');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _problem = null;
    });
    final friends = widget.friends;
    try {
      final local = await friends.inspect();
      if (!mounted) return;
      if (_listed(local, invite.roster.identity) ||
          local['name'] != _ownName ||
          (local['relay_only'] != false) != _relayOnly) {
        _problem =
            'Friends changed. Check Settings → Friends before continuing.';
        _invite = null;
        return;
      }
      if (_ownName == null) {
        await friends.act('name', {'name': _name.text.trim()});
      }
      await friends.act('add', {'link': invite.toUri()});
      _sent = true;
    } on FriendActionRefused catch (e) {
      _problem = e.message.contains('run out')
          ? e.message
          : 'Request unconfirmed. Check Friends and ask for a fresh link while both apps are open.';
    } catch (_) {
      _problem = 'Request unconfirmed. Check Settings → Friends.';
    } finally {
      // No automated resend or retained invitation on failure.
      _invite = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final invite = _invite;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _busy ? null : () => Navigator.pop(context),
                    child: Text(
                      _sent || (!_paste && invite == null && !_busy)
                          ? 'Done'
                          : 'Cancel',
                    ),
                  ),
                ),
                Text(
                  _sent ? 'Request sent' : 'Friend invitation',
                  style: theme.textTheme.headlineSmall,
                ),
                if (_sent)
                  const Text(
                    'Waiting for the other household to accept. Check Settings → Friends for updates.',
                  ),
                if (_paste) ...[
                  const Text(
                    'Paste the link you received. You can review it before sending anything.',
                  ),
                  TextField(
                    key: const ValueKey('friend-link'),
                    controller: _text,
                    enabled: !_busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    obscureText: true,
                    enableIMEPersonalizedLearning: false,
                    decoration: const InputDecoration(
                      labelText: 'Invite link',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            final data = await Clipboard.getData(
                              Clipboard.kTextPlain,
                            );
                            if (mounted && !_busy && _paste) {
                              _text.text = data?.text ?? '';
                            }
                          },
                    child: const Text('Paste'),
                  ),
                  FilledButton(
                    onPressed: _busy ? null : () => _verify(_text.text),
                    child: const Text('Preview'),
                  ),
                ],
                if (invite != null) ...[
                  Text(invite.roster.name, style: theme.textTheme.titleLarge),
                  const Text(
                    'The signature matches this household. Check that you know who sent the link.',
                  ),
                  Text(
                    _relayOnly
                        ? 'The request sends your household name and signed list of friend devices through a relay.'
                        : 'Your household allows direct connections. The other device may see your address. The request sends your household name and signed list of friend devices.',
                  ),
                  const Text(
                    'No music, listening history or household access is shared. Both apps must be open. Invitations last up to 10 minutes.',
                  ),
                  if (_ownName == null)
                    TextField(
                      key: const ValueKey('friend-name'),
                      controller: _name,
                      enabled: !_busy,
                      maxLength: kFriendNameMax,
                      decoration: const InputDecoration(
                        labelText: 'Your household',
                        helperText: 'Saved when you send the request',
                        helperMaxLines: 3,
                        border: OutlineInputBorder(),
                      ),
                    )
                  else
                    Text('Sending as “$_ownName”'),
                ],
                if (_problem case final message?)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      message,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                if (invite != null)
                  FilledButton(
                    onPressed: _busy ? null : _send,
                    child: const Text('Send request'),
                  ),
                if (_busy) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
