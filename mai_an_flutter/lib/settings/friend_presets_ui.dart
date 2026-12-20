import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/friends.dart'
    show FriendActionRefused, PresetKind, kPresetNoteMax;

import '../core/notify.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../sync/friends_phone.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'settings_page.dart' show Dim;

/// Presets (PLAN_FRIENDS F7) on the phone: EQ and Punch presets friends
/// sent, saved or used here, and sending yours. The same as the
/// Companion's.

String _ago(int ms) {
  final m = (DateTime.now().millisecondsSinceEpoch - ms) ~/ 60000;
  if (m < 1) return 'just now';
  if (m < 90) return '$m min ago';
  if (m < 2160) return '${(m / 60).round()} h ago';
  return '${(m / 1440).round()} d ago';
}

List<Map<String, Object?>> _rows(Object? v) => [
  for (final x in (v as List?) ?? const [])
    if (x is Map) x.cast<String, Object?>(),
];

String _kind(Object? k) => k == PresetKind.eq ? 'EQ' : 'Punch';

void _problem(Object e) => notify(
  'Friends',
  e is FriendActionRefused ? e.message : '$e',
  kind: NoticeKind.problem,
);

/// Presets from friends, and the ones you sent.
Future<void> showFriendPresets(BuildContext context, PhoneFriends f) =>
    showFrostedSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _Presets(friends: f),
    );

class _Presets extends StatefulWidget {
  const _Presets({required this.friends});
  final PhoneFriends friends;

  @override
  State<_Presets> createState() => _PresetsState();
}

class _PresetsState extends State<_Presets> {
  PhoneFriends get f => widget.friends;
  List<Map<String, Object?>> _in = const [], _out = const [];
  bool _sent = false, _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final r = await f.act('presets');
      if (!mounted) return;
      setState(() {
        _in = _rows(r['inbox']);
        _out = _rows(r['sent']);
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _do(String action, Map<String, Object?> body) async {
    try {
      await f.act(action, body);
    } catch (e) {
      _problem(e);
    }
    await _load();
  }

  Future<void> _use(Map<String, Object?> p) async {
    final use = f.usePreset;
    if (use == null) return;
    final eq = p['kind'] == PresetKind.eq;
    if (!eq &&
        !await confirmDelete(
          context,
          title: 'Use ${p['from']}\'s Punch settings?',
          message:
              'They replace your Punch settings here. Punch stays on or '
              'off as it is.',
          confirmLabel: 'Use them',
        )) {
      return;
    }
    try {
      await use(p);
      notify(
        'Presets',
        eq ? 'Saved to your EQ presets: “${p['name']}”' : 'Punch settings used',
      );
      await _do('presets/read', {'key': p['key']});
    } catch (e) {
      _problem(e);
    }
  }

  Widget _received(Map<String, Object?> p) {
    final eq = p['kind'] == PresetKind.eq;
    final read = p['read'] == true;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${p['name']} · ${_kind(p['kind'])}',
            style: TextStyle(
              color: context.tones.text,
              fontSize: 15,
              fontWeight: read ? FontWeight.w400 : FontWeight.w600,
            ),
          ),
          Dim(
            'From ${p['from']} · ${_ago((p['at'] as num?)?.toInt() ?? 0)}',
            size: 12,
          ),
          if (p['note'] case final String note when note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '“$note”',
                style: TextStyle(color: context.tones.text, fontSize: 13),
              ),
            ),
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                icon: Icon(
                  eq ? Icons.save_alt_rounded : Icons.tune_rounded,
                  size: 18,
                ),
                label: Text(eq ? 'Save to my EQ' : 'Use these settings'),
                onPressed: f.usePreset == null ? null : () => _use(p),
              ),
              TextButton(
                onPressed: () => _do('presets/delete', {'key': p['key']}),
                child: const Text('Delete'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sentRow(Map<String, Object?> p) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text('${p['name']} · ${_kind(p['kind'])}'),
    subtitle: Text(
      [
        'To ${p['to']}',
        _ago((p['at'] as num?)?.toInt() ?? 0),
        switch (p['state']) {
          'delivered' => 'delivered',
          'refused' => "they don't take presets",
          _ => "goes when they're online",
        },
      ].join(' · '),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final rows = _sent ? _out : _in;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Presets',
                style: TextStyle(
                  color: context.tones.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              const Dim(
                'EQ and Punch presets: names and numbers, made by you and '
                'your friends.',
                size: 13,
              ),
              const SizedBox(height: 10),
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(
                    value: false,
                    label: Text(
                      _in.isEmpty ? 'Received' : 'Received (${_in.length})',
                    ),
                  ),
                  ButtonSegment(
                    value: true,
                    label: Text(
                      _out.isEmpty ? 'Sent' : 'Sent (${_out.length})',
                    ),
                  ),
                ],
                selected: {_sent},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() => _sent = s.first),
              ),
              const SizedBox(height: 6),
              Flexible(
                child: !_loaded
                    ? const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : rows.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Dim(
                          _sent
                              ? 'Nothing sent yet.'
                              : 'Nothing yet. When a friend sends you a '
                                    'preset, it shows here.',
                        ),
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (final p in rows)
                            _sent ? _sentRow(p) : _received(p),
                        ],
                      ),
              ),
              FilledButton.icon(
                icon: const Icon(Icons.send_rounded, size: 18),
                label: const Text('Send one of yours'),
                onPressed: f.sendablePresets == null
                    ? null
                    : () async {
                        await _sendPreset(context, f);
                        await _load();
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Friends who take presets, from the page's state.
List<Map<String, Object?>> _presetFriends(PhoneFriends f) => [
  for (final x in (f.state['friends'] as List?) ?? const [])
    if (x is Map &&
        x['state'] == 'friend' &&
        x['presets'] != false &&
        (x['grants'] as Map?)?['cards'] != false)
      x.cast<String, Object?>(),
];

Future<void> _sendPreset(BuildContext context, PhoneFriends f) async {
  final to = _presetFriends(f);
  if (to.isEmpty) {
    _problem('Add a friend first: Settings → Friends');
    return;
  }
  List<Map<String, Object?>> mine;
  try {
    mine = await f.sendablePresets!();
  } catch (e) {
    _problem(e);
    return;
  }
  if (mine.isEmpty) {
    _problem('Save an EQ preset first: Settings → Sound');
    return;
  }
  if (!context.mounted) return;
  await showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => _SendSheet(friends: f, to: to, mine: mine),
  );
}

class _SendSheet extends StatefulWidget {
  const _SendSheet({
    required this.friends,
    required this.to,
    required this.mine,
  });
  final PhoneFriends friends;
  final List<Map<String, Object?>> to, mine;

  @override
  State<_SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends State<_SendSheet> {
  late final Set<String> _picked = {
    if (widget.to.length == 1) '${widget.to.first['identity']}',
  };
  int _which = 0;
  final _note = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_picked.isEmpty) {
      _problem('Pick a friend');
      return;
    }
    setState(() => _busy = true);
    try {
      final r = await widget.friends.act('presets/send', {
        'to': _picked.toList(),
        'preset': {...widget.mine[_which], 'note': _note.text},
      });
      if (!mounted) return;
      Navigator.of(context).pop();
      final held = (r['held'] as num?)?.toInt() ?? 0;
      notify(
        'Friends',
        held == 0 ? 'Sent' : "Sent. It goes to the others when they're online.",
      );
    } catch (e) {
      _problem(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Send a preset',
                style: TextStyle(
                  color: context.tones.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              RadioGroup<int>(
                groupValue: _which,
                onChanged: (v) {
                  if (!_busy && v != null) setState(() => _which = v);
                },
                child: Column(
                  children: [
                    for (var i = 0; i < widget.mine.length; i++)
                      RadioListTile<int>(
                        contentPadding: EdgeInsets.zero,
                        value: i,
                        title: Text('${widget.mine[i]['name']}'),
                        subtitle: Text(_kind(widget.mine[i]['kind'])),
                      ),
                  ],
                ),
              ),
              const Divider(),
              for (final x in widget.to)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _picked.contains('${x['identity']}'),
                  title: Text('${x['name']}'),
                  onChanged: _busy
                      ? null
                      : (on) => setState(() {
                          final id = '${x['identity']}';
                          on == true ? _picked.add(id) : _picked.remove(id);
                        }),
                ),
              TextField(
                controller: _note,
                maxLength: kPresetNoteMax,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                  hintText: 'A note (optional)',
                ),
              ),
              const Dim(
                'They get its name and numbers, to save or try on their '
                'own player.',
                size: 12,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _send,
                icon: const Icon(Icons.send_rounded, size: 18),
                label: const Text('Send'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
