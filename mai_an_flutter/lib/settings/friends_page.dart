import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/friends.dart' show FriendActionRefused;

import '../core/notify.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../sync/friends_phone.dart';
import 'friend_cards_ui.dart';
import 'friend_playlists_ui.dart';
import 'friend_presets_ui.dart';
import 'friend_taste_ui.dart';
import '../sync/qr_scan_page.dart';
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
  }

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
      return await f.act(action, body);
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
      return null;
    } catch (e) {
      notify('Friends', '$e', kind: NoticeKind.problem);
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<Map<String, Object?>> _friends(Map<String, Object?> s) => [
    for (final x in (s['friends'] as List?) ?? const [])
      if (x is Map) x.cast<String, Object?>(),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: f,
    builder: (context, _) => _build(context, f.state),
  );

  Widget _build(BuildContext context, Map<String, Object?> s) {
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
    return GroupBody(
      children: [
        if (s['rotate_suggested'] == true) _rotateCard(),
        if (s['error'] case final String e)
          Dim("The friend link isn't running: $e", color: Tokens.amber),
        ?_listening(s),
        if (friends.isNotEmpty)
          SettingsSection(
            header: 'Songs from friends',
            children: [
              SettingsTile.nav(
                leading: const SettingsIcon(Icons.inbox_rounded),
                title: 'Inbox',
                subtitle: switch ((s['unread'] as num?)?.toInt() ?? 0) {
                  0 => 'Songs friends sent, and the ones you sent',
                  1 => '1 new song',
                  final n => '$n new songs',
                },
                onTap: () => showFriendInbox(context, f),
              ),
              SettingsTile.nav(
                leading: const SettingsIcon(Icons.queue_music_rounded),
                title: 'Shared playlists',
                subtitle: switch ((s['shared_new'] as num?)?.toInt() ?? 0) {
                  0 => 'Playlists friends shared, and the ones you share',
                  1 => '1 new or changed',
                  final n => '$n new or changed',
                },
                onTap: () => showSharedPlaylists(context, f),
              ),
              SettingsTile.nav(
                leading: const SettingsIcon(Icons.insights_rounded),
                title: 'Taste',
                subtitle: 'How your tastes match, and what your circle plays',
                onTap: () => showFriendTaste(context, f),
              ),
              SettingsTile.nav(
                leading: const SettingsIcon(Icons.equalizer_rounded),
                title: 'Presets',
                subtitle: switch ((s['presets_new'] as num?)?.toInt() ?? 0) {
                  0 => 'EQ and Punch presets, from friends and to them',
                  1 => '1 new preset',
                  final n => '$n new presets',
                },
                onTap: () => showFriendPresets(context, f),
              ),
            ],
          ),
        SettingsSection(
          header: 'Friends',
          info:
              'Friends see song names and what you choose to share: '
              'playlists you pick, and only if you say so your whole song '
              "list or what you're playing. Music never leaves your "
              'household, and friends never learn your files, logins, '
              'downloads or where your devices are.',
          footer: 'Friends see you as “$name”.',
          children: [
            for (final x in [...asks, ...waiting, ...friends]) _friendTile(x),
            if (all.isEmpty)
              const SettingsCustomTile(
                child: Dim(
                  'No friends yet. Show your invite to a friend, or scan '
                  'theirs.',
                ),
              ),
          ],
        ),
        SettingsSection(
          header: 'Add a friend',
          children: [
            SettingsTile.nav(
              leading: const SettingsIcon(Icons.qr_code_2_rounded),
              title: 'Show my invite',
              subtitle: s['inviting'] == true
                  ? 'Showing now, for up to 10 minutes'
                  : 'A QR code and a link, for 10 minutes',
              onTap: _busy ? null : _showInvite,
            ),
            SettingsTile.nav(
              leading: const SettingsIcon(Icons.qr_code_scanner_rounded),
              title: 'Scan their invite',
              onTap: _busy || f.lib == null ? null : _scan,
            ),
            SettingsTile.nav(
              leading: const SettingsIcon(Icons.link_rounded),
              title: 'Paste a link',
              onTap: _busy ? null : _paste,
            ),
            if (s['inviting'] == true)
              SettingsTile.action(
                leading: const SettingsIcon(Icons.close_rounded),
                title: 'Stop inviting',
                onTap: _busy ? null : () => _act('invite/close'),
              ),
          ],
        ),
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
        return 'Waiting for them to accept';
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

  static String _song(Object? song) {
    if (song is! Map) return 'Waiting for a song';
    final a = song['artist'];
    return a is String && a.isNotEmpty
        ? '${song['title']} · $a'
        : '${song['title']}';
  }

  /// What friends play, and listening along (F4): the same as the
  /// Companion's Friends card.
  Widget? _listening(Map<String, Object?> s) {
    final l = (s['listen'] as Map?) ?? const {};
    final following = l['following'] as Map?;
    final leading = [
      for (final x in (l['leading'] as List?) ?? const [])
        if (x is Map) x,
    ];
    final now = [
      for (final x in (s['now'] as List?) ?? const [])
        if (x is Map && x['friend'] != following?['friend']) x,
    ];
    if (following == null && leading.isEmpty && now.isEmpty) return null;
    return SettingsSection(
      header: 'Listening',
      info:
          'Listening along plays your own copy of the song they play, in '
          'step with them. A song you don\'t have is skipped and left in '
          'your inbox. Playing something else stops it.',
      children: [
        if (following != null)
          SettingsTile(
            leading: const SettingsIcon(Icons.headphones_rounded),
            title: 'Listening along with ${following['name']}',
            subtitle:
                _song(following['song']) +
                (following['playing'] == true ? '' : ' · paused'),
            trailing: TextButton(
              onPressed: _busy ? null : () => _act('listen/leave'),
              child: const Text('Leave'),
            ),
          ),
        if (leading.isNotEmpty)
          SettingsTile(
            leading: const SettingsIcon(Icons.group_rounded),
            title: leading.length == 1
                ? '${leading.single['name']} is listening along'
                : '${leading.length} friends are listening along',
            subtitle: 'They hear what you play',
            trailing: TextButton(
              onPressed: _busy ? null : () => _act('listen/stop'),
              child: const Text('Stop'),
            ),
          ),
        for (final x in leading)
          if (x['can_hand_over'] == true)
            SettingsTile(
              title: 'Let ${x['name']} choose the songs',
              trailing: TextButton(
                onPressed: _busy
                    ? null
                    : () => _act('listen/handover', {'device': x['device']}),
                child: const Text('Hand over'),
              ),
            ),
        for (final x in now)
          SettingsTile(
            leading: const SettingsIcon(Icons.music_note_rounded),
            title:
                '${x['name']} ${x['playing'] == true ? 'is playing' : 'paused'}',
            subtitle:
                _song(x['song']) +
                ((x['match'] as Map?)?['where'] == 'none'
                    ? ' · not in your library'
                    : ''),
            trailing: x['can_listen'] == true
                ? TextButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            if (await _act('listen/join', {
                                  'friend': x['friend'],
                                }) !=
                                null) {
                              unawaited(f.report());
                            }
                          },
                    child: const Text('Listen along'),
                  )
                : null,
          ),
      ],
    );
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
        return SettingsCustomTile(
          title: title,
          subtitle: 'Wants to be friends',
          child: Row(
            children: [
              FilledButton(
                onPressed: _busy
                    ? null
                    : () async {
                        if (await _act('accept', {'identity': id}) != null) {
                          notify('Friends', 'You and $name are friends');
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
        );
      case 'pendingOut':
        return SettingsTile.nav(
          leading: const SettingsIcon(Icons.hourglass_top_rounded),
          title: title,
          subtitle: _seen(x),
          onTap: () => _remove(x, pending: true),
        );
    }
    return SettingsTile.nav(
      leading: const SettingsIcon(Icons.person_rounded),
      title: title,
      subtitle: '${_seen(x)}\nSees ${canSee(x)}',
      onTap: () => _details(id),
    );
  }

  Future<void> _remove(Map<String, Object?> x, {bool pending = false}) async {
    final name = '${x['name']}';
    final ok = await confirmDelete(
      context,
      title: pending ? 'Cancel the request to $name?' : 'Remove $name?',
      message: pending
          ? "They won't see it anymore."
          : 'Everything you hold from them goes, on every device here. '
                "They can't reach your household until you add each other "
                'again.',
      confirmLabel: pending ? 'Cancel request' : 'Remove',
      cancelLabel: pending ? 'Keep' : 'Cancel',
    );
    if (!ok) return;
    if (await _act('remove', {'identity': x['identity']}) != null) {
      notify('Friends', pending ? 'Request cancelled' : '$name is removed');
    }
  }

  Future<void> _details(String id) => showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => _FriendSheet(
      friends: f,
      identity: id,
      act: _act,
      remove: (x) async {
        Navigator.of(ctx).pop();
        await _remove(x);
      },
    ),
  );

  Future<void> _showInvite() async {
    final r = await _act('invite');
    if (r == null || !mounted) return;
    final link = r['link'] as String?;
    if (link == null) return;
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
              const Text(
                'Show this to a friend',
                style: TextStyle(
                  color: Tokens.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              const Dim(
                'In Mai An: Settings → Friends → Scan their invite. It works '
                'for 10 minutes, from anywhere, while Mai An is open here.',
                size: 13,
              ),
              const SizedBox(height: 16),
              if (r['svg'] case final String svg)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: QrSvg(svg),
                ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  TextButton.icon(
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Copy link'),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: link));
                      notify('Friends', 'Invite link copied');
                    },
                  ),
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
      notify('Friends', 'Asked ${r['added'] ?? 'them'}. They need to accept.');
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
    final ctl = TextEditingController(
      text: clip.startsWith('maian://friend?') ? clip : '',
    );
    final link = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: Tokens.surface,
        title: const Text(
          'Paste an invite link',
          style: TextStyle(color: Tokens.text),
        ),
        content: TextField(
          controller: ctl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'maian://friend?…'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, ctl.text.trim()),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (link != null && link.isNotEmpty) await _add(link);
  }
}

/// One friend: their name here, what they can do, and remove.
class _FriendSheet extends StatefulWidget {
  const _FriendSheet({
    required this.friends,
    required this.identity,
    required this.act,
    required this.remove,
  });
  final PhoneFriends friends;
  final String identity;
  final Future<Map<String, Object?>?> Function(String, Map<String, Object?>)
  act;
  final Future<void> Function(Map<String, Object?>) remove;

  @override
  State<_FriendSheet> createState() => _FriendSheetState();
}

class _FriendSheetState extends State<_FriendSheet> {
  late final TextEditingController _name;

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
    final was = _friend?['name'];
    if (n.isNotEmpty && n != was) {
      unawaited(widget.act('rename', {'identity': widget.identity, 'name': n}));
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
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsSection(
                header: 'Name',
                children: [
                  SettingsCustomTile(
                    child: ModernTextField(
                      label: 'Their name here',
                      controller: _name,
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
                      onChanged: (on) => widget.act('grants', {
                        'identity': widget.identity,
                        k: on,
                      }),
                    ),
                ],
              ),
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
