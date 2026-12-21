import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/friends.dart'
    show
        FriendActionRefused,
        FriendInvite,
        FriendProtocolError,
        friendErrorText;

import '../core/notify.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../sync/friends_phone.dart';
import 'friend_playlists_ui.dart' show showSharedPlaylists;
import 'friend_presets_ui.dart' show showFriendPresets;
import 'friend_taste_ui.dart' show showFriendTaste;
import '../sync/qr_scan_page.dart';
import '../ui/anchored_menu.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';
import 'settings_page.dart' show Dim, GroupBody;

/// Settings → Friends (PLAN_FRIENDS F1): the same as the Companion's
/// Friends card. Name the household, show an invite, add a friend by
/// scanning theirs or pasting a link, answer requests, and choose what
/// each friend can see.
class FriendsGroup extends StatefulWidget {
  const FriendsGroup({super.key, required this.friends});
  final PhoneFriends friends;

  /// A way to add a friend picked elsewhere (the Hub's +): 'invite', 'scan'
  /// or 'paste'. The page runs it once when it opens.
  static String? pendingAdd;

  @override
  State<FriendsGroup> createState() => _FriendsGroupState();
}

class _FriendsGroupState extends State<FriendsGroup> {
  PhoneFriends get f => widget.friends;
  final _name = TextEditingController();
  String? _nameError;
  bool _renaming = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(f.tick());
    if (FriendsGroup.pendingAdd case final a?) {
      FriendsGroup.pendingAdd = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_addBy(a));
      });
    }
  }

  Future<void> _addBy(String how) => switch (how) {
    'invite' => _createInvite(),
    'scan' => _scan(),
    _ => _paste(),
  };

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// Runs [action]; a refusal shows as a problem notice. Null on refusal.
  Future<Map<String, Object?>?> _act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    if (_busy) return null;
    setState(() => _busy = true);
    try {
      return await _run(f, action, body);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static Future<Map<String, Object?>?> _run(
    PhoneFriends friends,
    String action,
    Map<String, Object?> body,
  ) async {
    try {
      return await friends.act(action, body);
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
      return null;
    } catch (e) {
      notify('Friends', '$e', kind: NoticeKind.problem);
      return null;
    }
  }

  List<Map<String, Object?>> _friends(Map<String, Object?> s) => [
    for (final x in (s['friends'] as List?) ?? const [])
      if (x is Map) x.cast<String, Object?>(),
  ];

  List<Map<String, Object?>> _invites(Map<String, Object?> s) => [
    for (final x in (s['invites'] as List?) ?? const [])
      if (x is Map) x.cast<String, Object?>(),
  ];

  static String _relayLabel(Object? raw) {
    if (raw is! String || raw.isEmpty) return 'connecting…';
    final host = Uri.tryParse(raw)?.host.toLowerCase() ?? raw;
    if (host.startsWith('euc')) return 'Mai An relay (Europe)';
    if (host.startsWith('use')) return 'Mai An relay (US East)';
    if (host.startsWith('usw')) return 'Mai An relay (US West)';
    if (host.startsWith('aps')) return 'Mai An relay (Asia)';
    if (host.endsWith('.relay.n0.iroh.link')) return 'Mai An relay';
    return host;
  }

  static String _linkFooter(Map<String, Object?> s) {
    if (s['running'] != true) {
      return 'Friend link: idle (starts automatically when you have friends or '
          'an active invitation).';
    }
    final ep = (s['endpoint'] as Map?) ?? const {};
    final online = ep['online'] == true;
    final relay = _relayLabel(ep['home_relay']);
    return online
        ? 'Friend link: running · $relay'
        : 'Friend link: starting · $relay';
  }

  static String _expiryText(Map<String, Object?> inv) {
    if (inv['never_expires'] == true || (inv['expires_at'] as num? ?? 0) <= 0) {
      return 'Until turned off';
    }
    final exp = (inv['expires_at'] as num).toInt();
    final left = exp - DateTime.now().millisecondsSinceEpoch;
    if (left <= 0) return 'Expired';
    final hours = left ~/ 3600000;
    if (hours < 24) {
      return hours <= 1 ? 'Under 1 hour left' : '$hours hours left';
    }
    final days = (left / 86400000).ceil();
    return days == 1 ? '1 day left' : '$days days left';
  }

  static String _usesText(Map<String, Object?> inv) {
    final uses = (inv['uses'] as num?)?.toInt() ?? 0;
    final cap = (inv['cap'] as num?)?.toInt() ?? 3;
    if (uses == 0) return 'not used yet';
    if (uses == 1) return '1 request (cap $cap)';
    return '$uses requests (cap $cap)';
  }

  static String _untilPhrase(Map<String, Object?>? inv) {
    if (inv == null) return 'for 7 days';
    if (inv['never_expires'] == true || (inv['expires_at'] as num? ?? 0) <= 0) {
      return 'until you turn it off';
    }
    final dt = DateTime.fromMillisecondsSinceEpoch(
      (inv['expires_at'] as num).toInt(),
    );
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return 'until ${dt.day} ${months[dt.month - 1]}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: f,
    builder: (context, _) => _build(context, f.state),
  );

  Widget _build(BuildContext context, Map<String, Object?> s) {
    if (s['starting'] == true) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Dim('Friends are starting…', size: 14),
        ),
      );
    }
    if (s['available'] == false) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Dim(
            "Friends can't run on this phone: its link library is missing.",
            size: 14,
          ),
        ),
      );
    }
    final name = s['name'] as String?;
    if (name == null || _renaming) {
      return GroupBody(children: [_nameForm(name)]);
    }
    final all = _friends(s);
    final asks = all.where((x) => x['state'] == 'pendingIn').toList();
    final waiting = all.where((x) => x['state'] == 'pendingOut').toList();
    final friends = all.where((x) => x['state'] == 'friend').toList();
    final activeInvites = _invites(
      s,
    ).where((i) => i['active'] == true).toList();
    return GroupBody(
      children: [
        if (s['rotate_suggested'] == true) _rotateCard(),
        if (s['error'] case final String e)
          Dim(
            "The friend link isn't running: $e",
            color: context.tones.ink(Tokens.amber),
          ),
        SettingsSection(
          header: 'Friends',
          info:
              'Friends see song names and what you choose to share: '
              'playlists you pick, and only if you say so your whole song '
              "list or what you're playing. Music never leaves your "
              'household, and friends never learn your files, logins, '
              'downloads or where your devices are.',
          footer: Theme.of(context).platform == TargetPlatform.iOS
              ? 'Friends see you as “$name”. Keep Mai An open for invitations. Other deliveries wait for a connected household device.'
              : 'Friends see you as “$name”. ${_linkFooter(s)}',
          children: [
            for (final x in [...asks, ...waiting, ...friends]) _friendTile(x),
            if (all.isEmpty)
              const SettingsCustomTile(
                child: Dim(
                  'No friends yet. Invite someone, or scan their invite.',
                ),
              ),
            // One row, three ways in a dropdown (5.3 fixes S1).
            Builder(
              builder: (row) => SettingsTile.nav(
                leading: const SettingsIcon(Icons.person_add_alt_1_rounded),
                title: 'Add a friend',
                subtitle: 'Invite, scan their invite, or paste a link',
                onTap: _busy
                    ? null
                    : () async {
                        final how = await showAnchoredMenu<String>(
                          row,
                          alignRight: true,
                          items: friendAddItems(canScan: f.lib != null),
                        );
                        if (how != null && mounted) await _addBy(how);
                      },
              ),
            ),
          ],
        ),
        // Moved here from the Hub (5.3 fixes round 5).
        if (friends.isNotEmpty)
          SettingsSection(
            header: 'With friends',
            children: [
              SettingsTile.nav(
                leading: const SettingsIcon(Icons.queue_music_rounded),
                title: 'Shared playlists',
                subtitle: switch ((s['shared_new'] as num?)?.toInt() ?? 0) {
                  0 => 'Playlists friends shared, and yours',
                  1 => '1 new or changed',
                  final n => '$n new or changed',
                },
                onTap: () => showSharedPlaylists(context, f),
              ),
              SettingsTile.nav(
                leading: const SettingsIcon(Icons.insights_rounded),
                title: 'Songs you both have',
                subtitle: 'Taste in common, one friend at a time',
                onTap: () => showFriendTaste(context, f),
              ),
              SettingsTile.nav(
                leading: const SettingsIcon(Icons.equalizer_rounded),
                title: 'Presets',
                subtitle: switch ((s['presets_new'] as num?)?.toInt() ?? 0) {
                  0 => 'EQ and Punch settings friends sent',
                  1 => '1 new preset',
                  final n => '$n new presets',
                },
                onTap: () => showFriendPresets(context, f),
              ),
            ],
          ),
        if (activeInvites.isNotEmpty)
          SettingsSection(
            header: 'Invitations',
            footer: s['has_always_on'] == true
                ? 'One person per link (up to 3 requests). Your computer answers '
                      'while your phone sleeps, and turning a link off syncs to '
                      'every device.'
                : 'One person per link (up to 3 requests). Turning a link off '
                      'syncs to every device in your household.',
            children: [for (final inv in activeInvites) _inviteTile(inv)],
          ),
        _notices(s),
        SettingsSection(
          header: 'Privacy',
          children: [
            SettingsTile.toggle(
              leading: const SettingsIcon(Icons.shield_outlined),
              title: 'Hide our address from friends',
              subtitle:
                  'Friend messages go through a relay, so friends never '
                  'learn where your devices are. For the whole household.',
              value: s['relay_only'] != false,
              onChanged: _busy ? null : (on) => _act('relay_only', {'on': on}),
            ),
            SettingsTile.nav(
              leading: const SettingsIcon(Icons.edit_outlined),
              title: 'Household name',
              value: name,
              onTap: () => setState(() {
                _renaming = true;
                _name.text = name;
              }),
            ),
          ],
        ),
      ],
    );
  }

  /// Which friend notices this household gets (Together, T5); shared
  /// with the Companion. Muting one friend is in their chat's ⋯ menu.
  static const _noticeKinds = [
    ('message', Icons.chat_bubble_outline_rounded, 'Messages'),
    ('song', Icons.music_note_rounded, 'Songs sent to you'),
    ('listen', Icons.headphones_rounded, 'Friends starting to play'),
    ('playlist', Icons.queue_music_rounded, 'Shared playlists'),
    ('request', Icons.person_add_alt_rounded, 'Friend requests'),
  ];

  Widget _notices(Map<String, Object?> s) {
    final n = (s['notify'] as Map?) ?? const <Object?, Object?>{};
    final off = (n['off'] as List?) ?? const [];
    final muted = ((n['muted'] as List?) ?? const []).length;
    return SettingsSection(
      header: 'Notifications',
      footer: [
        'For the whole household.',
        switch (muted) {
          0 => 'To mute one friend, use ⋯ in their chat.',
          1 => '1 friend is muted (⋯ in their chat).',
          _ => '$muted friends are muted (⋯ in their chat).',
        },
      ].join(' '),
      children: [
        // One row with a ticked list, not five switches (5.3 fixes S2).
        Builder(
          builder: (row) {
            final on = _noticeKinds.where((k) => !off.contains(k.$1)).length;
            return SettingsTile.nav(
              leading: const SettingsIcon(Icons.notifications_outlined),
              title: 'Notify me about',
              value: switch (on) {
                0 => 'Nothing',
                _ when on == _noticeKinds.length => 'Everything',
                _ => '$on of ${_noticeKinds.length}',
              },
              onTap: () => showAnchoredMenu<String>(
                row,
                alignRight: true,
                items: [
                  for (final (kind, icon, title) in _noticeKinds)
                    AnchoredMenuItem(
                      value: kind,
                      label: title,
                      leading: Icon(icon, size: 20),
                      checked: !off.contains(kind),
                    ),
                ],
                // Straight to the runtime: quick taps mustn't be dropped
                // while another is still going (_act skips when busy).
                onToggle: (kind, on) => unawaited(
                  f.act('notify/kind', {'kind': kind, 'on': on}).catchError((
                    Object e,
                  ) {
                    notify('Friends', '$e', kind: NoticeKind.problem);
                    return const <String, Object?>{};
                  }),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _nameForm(String? current) => SettingsSection(
    header: 'Name your household',
    footer:
        'What friends call your household. Every device here uses this '
        'name.',
    children: [
      SettingsCustomTile(
        child: ModernTextField(
          fieldKey: const ValueKey('friends-name'),
          label: 'Household name',
          hint: 'Like “The Smiths at No. 12”',
          controller: _name,
          error: _nameError,
        ),
      ),
      SettingsTile.action(
        leading: const SettingsIcon(Icons.check_rounded),
        title: 'Save',
        onTap: _busy
            ? null
            : () async {
                final n = _name.text.trim();
                if (n.isEmpty) {
                  setState(() => _nameError = 'Type a name');
                  return;
                }
                setState(() => _nameError = null);
                if (await _act('name', {'name': n}) != null && mounted) {
                  setState(() => _renaming = false);
                }
              },
      ),
      if (current != null)
        SettingsTile.action(
          title: 'Cancel',
          onTap: () => setState(() => _renaming = false),
        ),
    ],
  );

  Widget _rotateCard() => SettingsSection(
    header: 'A device left this household',
    footer:
        'It may still know the household’s friend key. Make a new key: '
        'friends move to it on their own, and the old one stops working.',
    children: [
      SettingsTile.action(
        leading: const SettingsIcon(Icons.key_rounded),
        title: 'Make a new key',
        onTap: _busy
            ? null
            : () async {
                if (await _act('rotate') != null) {
                  notify('Friends', 'New friend key made; friends are told');
                }
              },
      ),
      SettingsTile.action(
        title: 'Not now',
        onTap: _busy ? null : () => _act('rotate/dismiss'),
      ),
    ],
  );

  static String _seen(Map<String, Object?> x) {
    switch (x['state']) {
      case 'pendingOut':
        final status = x['pending_status'] as String?;
        final ask = x['ask'] as Map?;
        if (status == 'failed') {
          final reason = '${ask?['failed'] ?? 'not_open'}';
          return friendErrorText(FriendProtocolError(reason));
        }
        if (status == 'waiting_peer') {
          final last = (ask?['last'] as num?)?.toInt();
          final when = last == null ? '' : ' (tried ${_ago(last)})';
          final err = ask?['last_error'];
          final why = err == 'unknown_token'
              ? 'Their devices are still catching up$when'
              : 'Request not delivered yet$when · retrying automatically';
          return why;
        }
        return 'Request delivered · waiting for them to accept';
      case 'pendingIn':
        return 'Wants to be friends';
    }
    final at = (x['last_seen'] as num?)?.toInt();
    final parts = [
      at == null ? 'Not in touch yet' : 'In touch ${_ago(at)}',
      if ((x['waiting'] as num? ?? 0) > 0) '${x['waiting']} waiting to go',
    ];
    return parts.join(' · ');
  }

  static String _ago(int ms) {
    final s = DateTime.now().millisecondsSinceEpoch - ms;
    final m = s ~/ 60000;
    if (m < 1) return 'just now';
    if (m < 90) return '$m min ago';
    if (m < 2160) return '${(m / 60).round()} h ago';
    return '${(m / 1440).round()} d ago';
  }

  /// What friend [x] may see, in one line.
  static String canSee(Map<String, Object?> x) {
    final g = (x['grants'] as Map?) ?? const {};
    return [
      g['library'] == true
          ? 'your whole song list'
          : 'only playlists you share',
      if (g['now_playing'] == true) "what you're playing",
      if (g['listen_along'] == true) 'listening along',
      if (g['taste'] == true) 'your taste',
      if (g['cards'] == false) 'no song cards',
    ].join(' · ');
  }

  Widget _friendTile(Map<String, Object?> x) {
    final name = '${x['name']}';
    final household = x['household'] as String?;
    final title = household != null && household != name
        ? '$name ($household)'
        : name;
    final id = '${x['identity']}';
    switch (x['state']) {
      case 'pendingIn':
        final viaLabel = x['via_label'] as String?;
        final viaUses = (x['via_uses'] as num?)?.toInt() ?? 0;
        final safetyCode = x['safety_code'] as String?;
        final sub = viaLabel != null && viaLabel.isNotEmpty
            ? 'Wants to be friends · via “$viaLabel”'
            : 'Wants to be friends';
        return SettingsCustomTile(
          title: title,
          subtitle: sub,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              if (viaUses > 1)
                Dim(
                  'More than one household used this link — check who sent it.',
                  size: 12,
                  color: context.tones.ink(Tokens.amber),
                ),
              if (safetyCode != null)
                Dim('Safety code: $safetyCode (optional check)', size: 12),
              Row(
                children: [
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            final r = await _act('accept', {'identity': id});
                            if (r != null) {
                              notify(
                                'Friends',
                                r['delivered'] == false
                                    ? 'You’re friends. $name will see it next '
                                          'time their Mai An is reachable.'
                                    : 'You and $name are friends',
                              );
                            }
                          },
                    child: const Text('Accept'),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => _act('decline', {'identity': id}),
                    child: const Text('Decline'),
                  ),
                ],
              ),
            ],
          ),
        );
      case 'pendingOut':
        final status = x['pending_status'] as String?;
        final isFailed = status == 'failed';
        final isWaitingPeer = status == 'waiting_peer';
        return SettingsCustomTile(
          title: title,
          subtitle: _seen(x),
          child: Row(
            children: [
              if (isWaitingPeer) ...[
                FilledButton.tonal(
                  onPressed: _busy
                      ? null
                      : () async {
                          await _act('retry', {'identity': id});
                        },
                  child: const Text('Check now'),
                ),
                const SizedBox(width: 8),
              ],
              TextButton(
                onPressed: _busy
                    ? null
                    : () async {
                        if (await _act('cancel', {'identity': id}) != null) {
                          notify(
                            'Friends',
                            isFailed ? 'Removed' : 'Request cancelled',
                          );
                        }
                      },
                child: Text(isFailed ? 'Dismiss' : 'Cancel request'),
              ),
            ],
          ),
        );
    }
    return SettingsTile.nav(
      leading: const SettingsIcon(Icons.person_rounded),
      title: title,
      subtitle: '${_seen(x)}\nSees ${canSee(x)}',
      onTap: () => _details(id),
    );
  }

  Future<void> _remove(Map<String, Object?> x) async {
    final name = '${x['name']}';
    final ok = await confirmDelete(
      context,
      title: 'Remove $name?',
      message:
          'Everything you hold from them goes, on every device here. '
          "They can't reach your household until you add each other "
          'again.',
      confirmLabel: 'Remove',
      cancelLabel: 'Cancel',
    );
    if (!ok) return;
    if (await _act('remove', {'identity': x['identity']}) != null) {
      notify('Friends', '$name is removed');
    }
  }

  Future<void> _details(String id) => showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    // The route owns the handle, above the editor's own SafeArea.
    useSafeArea: Theme.of(context).platform == TargetPlatform.iOS,
    showDragHandle: true,
    dismissOnHandleTap: Theme.of(context).platform == TargetPlatform.iOS,
    builder: (ctx) => _FriendSheet(
      friends: f,
      identity: id,
      remove: (x) async {
        Navigator.of(ctx).pop();
        await _remove(x);
      },
    ),
  );

  Widget _inviteTile(Map<String, Object?> inv) {
    final label = inv['label'] as String? ?? '';
    final title = label.isNotEmpty ? label : 'Friend invitation';
    return SettingsTile.nav(
      leading: const SettingsIcon(Icons.mail_outline_rounded),
      title: title,
      subtitle: '${_expiryText(inv)} · ${_usesText(inv)}',
      onTap: _busy ? null : () => _manageInvite(inv),
    );
  }

  Future<void> _shareLink(String link, Map<String, Object?>? inv) async {
    final until = _untilPhrase(inv);
    final text = 'Add me as a friend on Mai An ($until): $link';
    try {
      const ch = MethodChannel('mai_an/app');
      final ok = await ch.invokeMethod<bool>('shareText', text);
      if (ok == true) return;
    } catch (_) {}
    await Clipboard.setData(ClipboardData(text: link));
    notify('Friends', 'Invite link copied');
  }

  Future<void> _createInvite() async {
    final choice = await showDialog<({int ttlDays, String label})>(
      context: context,
      builder: (_) => const _CreateInviteDialog(),
    );
    if (choice == null || !mounted) return;
    final r = await _act('invite', {
      'ttl_days': choice.ttlDays,
      if (choice.label.isNotEmpty) 'label': choice.label,
    });
    if (r == null || !mounted) return;
    final link = r['link'] as String?;
    if (link == null) return;
    await _showInviteSheet(
      link,
      svg: r['svg'] as String?,
      inv: (r['invite'] as Map?)?.cast<String, Object?>(),
    );
  }

  Future<void> _manageInvite(Map<String, Object?> inv) async {
    final id = '${inv['id']}';
    final link = inv['link'] as String?;
    String? svg;
    if (link != null) {
      try {
        svg = f.lib?.qrSvg(link);
      } catch (_) {}
    }
    await _showInviteSheet(link, svg: svg, inv: inv, inviteId: id);
  }

  Future<void> _showInviteSheet(
    String? link, {
    String? svg,
    Map<String, Object?>? inv,
    String? inviteId,
  }) async {
    final label = inv?['label'] as String? ?? '';
    final until = _untilPhrase(inv);
    final cap = (inv?['cap'] as num?)?.toInt() ?? 3;
    final alwaysOn = f.state['has_always_on'] == true;
    final effectiveId = inviteId ?? inv?['id'] as String?;
    await showFrostedSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label.isNotEmpty ? 'Invitation · $label' : 'Invitation ready',
                style: TextStyle(
                  color: ctx.tones.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Dim(
                alwaysOn
                    ? 'Works $until, for one person (up to $cap requests). You '
                          'can close Mai An: your computer answers while your '
                          'phone sleeps.'
                    : 'Works $until, for one person (up to $cap requests). '
                          'Their request arrives the next time both of your '
                          'Mai Ans are open.',
                size: 13,
              ),
              if (svg != null) ...[
                const SizedBox(height: 16),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: QrSvg(svg),
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (link != null) ...[
                    FilledButton.icon(
                      icon: const Icon(Icons.share_rounded, size: 18),
                      label: const Text('Share…'),
                      onPressed: () => _shareLink(link, inv),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      label: const Text('Copy link'),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: link));
                        notify('Friends', 'Invite link copied');
                      },
                    ),
                  ],
                  if (effectiveId != null) ...[
                    TextButton.icon(
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('New link'),
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        final r = await _act('invite/regenerate', {
                          'id': effectiveId,
                        });
                        if (r != null && mounted && r['link'] is String) {
                          notify(
                            'Friends',
                            'Previous link turned off; new link ready',
                          );
                          await _showInviteSheet(
                            r['link']! as String,
                            svg: r['svg'] as String?,
                            inv: (r['invite'] as Map?)?.cast<String, Object?>(),
                          );
                        }
                      },
                    ),
                    TextButton.icon(
                      icon: Icon(
                        Icons.block_rounded,
                        size: 18,
                        color: ctx.tones.ink(Tokens.amber),
                      ),
                      label: Text(
                        'Turn off',
                        style: TextStyle(color: ctx.tones.ink(Tokens.amber)),
                      ),
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        if (await _act('invite/revoke', {'id': effectiveId}) !=
                            null) {
                          notify('Friends', 'Invitation turned off');
                        }
                      },
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _add(String link) async {
    final r = await _act('add', {'link': link});
    if (r != null) {
      final who = r['added'] ?? 'them';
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
    }
  }

  Future<void> _scan() async {
    final lib = f.lib;
    if (lib == null) return;
    final link = await QrScanPage.friendInvite(context, lib);
    if (link != null) await _add(link);
  }

  Future<void> _paste() async {
    final clip = (await Clipboard.getData('text/plain'))?.text?.trim() ?? '';
    if (!mounted) return;
    final initial = FriendInvite.extractUri(clip) ?? '';
    final link = await showDialog<String>(
      context: context,
      builder: (_) => _PasteInviteDialog(initial: initial),
    );
    if (link != null && link.isNotEmpty) await _add(link);
  }
}

class _PasteInviteDialog extends StatefulWidget {
  const _PasteInviteDialog({required this.initial});
  final String initial;

  @override
  State<_PasteInviteDialog> createState() => _PasteInviteDialogState();
}

class _PasteInviteDialogState extends State<_PasteInviteDialog> {
  late final _ctl = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: context.tones.surface,
    title: Text(
      'Paste an invite link',
      style: TextStyle(color: context.tones.text),
    ),
    content: TextField(
      controller: _ctl,
      autofocus: true,
      decoration: const InputDecoration(hintText: 'maian://friend?…'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          final raw = _ctl.text.trim();
          Navigator.pop(context, FriendInvite.extractUri(raw) ?? raw);
        },
        child: const Text('Add'),
      ),
    ],
  );
}

class _CreateInviteDialog extends StatefulWidget {
  const _CreateInviteDialog();

  @override
  State<_CreateInviteDialog> createState() => _CreateInviteDialogState();
}

class _CreateInviteDialogState extends State<_CreateInviteDialog> {
  final _label = TextEditingController();
  int _ttlDays = 7;

  static String _ttlText(int days) => switch (days) {
    0 => 'Until turned off',
    1 => '1 day',
    _ => '$days days',
  };

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: context.tones.surface,
    title: Text('Invite someone', style: TextStyle(color: context.tones.text)),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          ModernTextField(
            fieldKey: const ValueKey('invite-label'),
            label: 'Who is it for? (optional)',
            hint: 'For Chris',
            controller: _label,
          ),
          // A dropdown, not three chips (5.3 fixes S3).
          Row(
            children: [
              const Expanded(
                child: Dim('How long should this link work?', size: 13),
              ),
              DropdownPill<int>(
                key: const ValueKey('invite-ttl'),
                label: _ttlText(_ttlDays),
                value: _ttlDays,
                items: [
                  for (final d in const [1, 7, 0])
                    AnchoredMenuItem(value: d, label: _ttlText(d)),
                ],
                onChanged: (d) => setState(() => _ttlDays = d),
              ),
            ],
          ),
          const Dim(
            'Each link is for one person (up to 3 requests) and can be turned '
            'off at any time from any device.',
            size: 12,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('invite-create-confirm'),
        onPressed: () => Navigator.pop(context, (
          ttlDays: _ttlDays,
          label: _label.text.trim(),
        )),
        child: const Text('Create invitation'),
      ),
    ],
  );
}

/// One friend: their name here, what they can do, and remove.
class _FriendSheet extends StatefulWidget {
  const _FriendSheet({
    required this.friends,
    required this.identity,
    required this.remove,
  });
  final PhoneFriends friends;
  final String identity;
  final Future<void> Function(Map<String, Object?>) remove;

  @override
  State<_FriendSheet> createState() => _FriendSheetState();
}

class _FriendSheetState extends State<_FriendSheet> {
  late final TextEditingController _name;

  // Closing while a grant is saving must not drop the rename through the
  // page's busy guard, or call setState while the sheet is being disposed.
  Future<void> _edits = Future.value();

  void _edit(String action, Map<String, Object?> changes) {
    final friends = widget.friends;
    final body = {'identity': widget.identity, ...changes};
    _edits = _edits.then((_) async {
      await _FriendsGroupState._run(friends, action, body);
    });
  }

  Map<String, Object?>? get _friend {
    for (final x in (widget.friends.state['friends'] as List?) ?? const []) {
      if (x is Map && x['identity'] == widget.identity) {
        return x.cast<String, Object?>();
      }
    }
    return null;
  }

  static const _grants = [
    (
      'cards',
      'Send me songs and presets',
      'A song they think you should hear, its name and artist, never the '
          'file; or an EQ or Punch preset of theirs.',
    ),
    (
      'library',
      'See my whole song list',
      'Every song name in your library. Off, they see only playlists you '
          'share.',
    ),
    (
      'now_playing',
      "See what I'm playing",
      'The song playing here right now, while it plays.',
    ),
    (
      'listen_along',
      'Listen along',
      'They play the same song on their own copy, in step with you.',
    ),
    (
      'taste',
      'See my taste',
      'Your top artists and most played songs of the last year, as names '
          'and counts, so you can see how your tastes match.',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: '${_friend?['name'] ?? ''}');
  }

  @override
  void dispose() {
    final n = _name.text.trim();
    final friend = _friend;
    if (friend != null && n.isNotEmpty && n != friend['name']) {
      _edit('rename', {'name': n});
    }
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.friends,
    builder: (context, _) {
      final x = _friend;
      if (x == null) return const SizedBox(height: 120);
      final g = (x['grants'] as Map?) ?? const {};
      final ios = Theme.of(context).platform == TargetPlatform.iOS;
      return SafeArea(
        minimum: EdgeInsets.only(
          bottom: ios ? MediaQuery.viewInsetsOf(context).bottom : 0,
        ),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ios
              ? ScrollViewKeyboardDismissBehavior.onDrag
              : null,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsSection(
                header: 'Name',
                children: [
                  SettingsCustomTile(
                    child: TapRegion(
                      onTapOutside: ios
                          ? (_) => FocusScope.of(context).unfocus()
                          : null,
                      child: ModernTextField(
                        label: 'Their name here',
                        controller: _name,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              SettingsSection(
                header: 'What ${x['name']} can do',
                footer:
                    'They see ${_FriendsGroupState.canSee(x)}. Never shared: '
                    'your files, logins, downloads, or where your devices '
                    'are.',
                children: [
                  for (final (k, t, sub) in _grants)
                    SettingsTile.toggle(
                      title: t,
                      subtitle: sub,
                      value: k == 'cards' ? g[k] != false : g[k] == true,
                      onChanged: (on) => _edit('grants', {k: on}),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              if (x['safety_code'] case final String code) ...[
                SettingsSection(
                  header: 'Safety code',
                  footer:
                      'Optional: if you want to be sure, check these six words '
                      'match on ${x['name']}’s Mai An.',
                  children: [
                    SettingsCustomTile(
                      child: SelectableText(
                        code,
                        key: const ValueKey('friend-safety-code'),
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
              ],
              _connectionSection(x),
              const SizedBox(height: 20),
              SettingsSection(
                children: [
                  SettingsTile.action(
                    title: 'Remove friend',
                    destructive: true,
                    onTap: () => widget.remove(x),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _connectionSection(Map<String, Object?> x) {
    final s = widget.friends.state;
    final ep = (s['endpoint'] as Map?) ?? const {};
    final online = ep['online'] == true;
    final relay = _FriendsGroupState._relayLabel(ep['home_relay']);
    final devs = [
      for (final d in (x['roster_devices'] as List?) ?? const [])
        if (d is Map) d.cast<String, Object?>(),
    ];
    String dialSummary(Map<String, Object?> d) {
      final role = switch (d['role']) {
        'companion' => 'Computer',
        'server' => 'Server',
        _ => 'Phone',
      };
      final dial = d['last_dial'] as Map?;
      if (dial == null) return '$role · not tried yet';
      final at = (dial['at'] as num?)?.toInt();
      final when = at == null ? '' : '${_FriendsGroupState._ago(at)}: ';
      final what = switch (dial['result']) {
        'ok' => 'answered',
        'timeout' => 'no answer (closed or asleep)',
        'refused' => 'refused',
        'no_address' => 'address not found yet',
        _ => 'connection closed',
      };
      return '$role · $when$what';
    }

    return SettingsSection(
      header: 'Connection',
      children: [
        SettingsCustomTile(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Dim(
                s['running'] == true
                    ? (online
                          ? 'Friend link: running · $relay'
                          : 'Friend link: starting · $relay')
                    : 'Friend link: not running',
                size: 13,
              ),
              for (final d in devs) Dim(dialSummary(d), size: 12),
            ],
          ),
        ),
      ],
    );
  }
}

/// maian_p2p's QR code SVG (rows of `M x y h w v1 h-w z` runs on a white
/// square), painted without an SVG library.
class QrSvg extends StatelessWidget {
  const QrSvg(this.svg, {super.key});
  final String svg;

  @override
  Widget build(BuildContext context) {
    final size =
        double.tryParse(
          RegExp(r'viewBox="0 0 (\d+)').firstMatch(svg)?.group(1) ?? '',
        ) ??
        0;
    final runs = [
      for (final m in RegExp(r'M(\d+) (\d+)h(\d+)').allMatches(svg))
        (
          double.parse(m.group(1)!),
          double.parse(m.group(2)!),
          double.parse(m.group(3)!),
        ),
    ];
    return AspectRatio(
      aspectRatio: 1,
      child: CustomPaint(painter: _QrPainter(size, runs)),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.modules, this.runs);
  final double modules;
  final List<(double, double, double)> runs;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12)),
      Paint()..color = Colors.white,
    );
    if (modules <= 0) return;
    final u = size.width / modules;
    final ink = Paint()..color = Colors.black;
    for (final (x, y, w) in runs) {
      canvas.drawRect(Rect.fromLTWH(x * u, y * u, w * u + 0.5, u + 0.5), ink);
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.runs != runs;
}

/// The ways to add a friend, for a dropdown: the Friends page's "Add a
/// friend" row and the Hub's + (5.3 fixes S1).
List<AnchoredMenuItem<String>> friendAddItems({required bool canScan}) => [
  const AnchoredMenuItem(
    value: 'invite',
    label: 'Invite someone',
    subtitle: 'A QR code and a link',
    leading: Icon(Icons.qr_code_2_rounded, size: 20),
  ),
  AnchoredMenuItem(
    value: 'scan',
    label: 'Scan their invite',
    dimmed: !canScan,
    leading: const Icon(Icons.qr_code_scanner_rounded, size: 20),
  ),
  const AnchoredMenuItem(
    value: 'paste',
    label: 'Paste a link',
    leading: Icon(Icons.link_rounded, size: 20),
  ),
];
