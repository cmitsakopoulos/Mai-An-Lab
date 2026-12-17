import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/party.dart' show PartyRefused, PartyRules;

import '../core/notify.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../sync/party_phone.dart';
import 'friends_page.dart' show QrSvg;
import 'settings_kit.dart';
import 'settings_page.dart' show Dim, GroupBody;

/// Settings → Party (PLAN_FRIENDS F5), the same as the Companion's Party
/// card: guests on this Wi-Fi open a link, search your songs by name, add
/// them to the end of your queue and vote to skip. They get song names
/// only, never music, files or where anything is.
class PartyGroup extends StatefulWidget {
  const PartyGroup({super.key, required this.party});
  final PhoneParty party;

  @override
  State<PartyGroup> createState() => _PartyGroupState();
}

class _PartyGroupState extends State<PartyGroup> {
  PhoneParty get p => widget.party;
  bool _add = true, _skip = true, _busy = false;
  int _hours = 4;

  Future<void> _run(Future<void> Function() f) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await f();
    } on PartyRefused catch (e) {
      notify('Party', e.message, kind: NoticeKind.problem);
    } catch (_) {
      notify(
        'Party',
        'Unable to update the party queue.',
        kind: NoticeKind.problem,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: p,
    builder: (context, _) => p.on ? _party(context, p.toJson()) : _start(),
  );

  Widget _start() => GroupBody(
    children: [
      SettingsSection(
        header: 'Start a party',
        info:
            'Guests on the same Wi-Fi open a link or scan a code. They '
            'search your songs by name and add them to the end of your '
            'queue, a few each, and can vote to skip. They see song names '
            'only: never your music, files, logins or devices. The link '
            'stops working when the party ends.'
            '${Platform.isIOS ? ' On iPhone, the party stays open while Mai An is in the foreground and requires Local Network permission.' : ''}',
        children: [
          SettingsTile.toggle(
            title: 'Guests can add songs',
            value: _add,
            onChanged: (v) => setState(() => _add = v),
          ),
          SettingsTile.toggle(
            title: 'Guests can vote to skip',
            value: _skip,
            onChanged: (v) => setState(() => _skip = v),
          ),
          SettingsTile(
            title: 'Ends after',
            trailing: DropdownButton<int>(
              value: _hours,
              underline: const SizedBox.shrink(),
              items: [
                for (final h in const [1, 2, 3, 4, 6, 8, 12])
                  DropdownMenuItem(
                    value: h,
                    child: Text(h == 1 ? '1 hour' : '$h hours'),
                  ),
              ],
              onChanged: (v) => setState(() => _hours = v ?? _hours),
            ),
          ),
          SettingsTile.action(
            leading: const SettingsIcon(Icons.celebration_rounded),
            title: 'Start the party',
            onTap: _busy
                ? null
                : () => _run(
                    () => p.start(
                      hours: _hours,
                      rules: PartyRules(add: _add, skip: _skip),
                    ),
                  ),
          ),
        ],
      ),
    ],
  );

  Widget _party(BuildContext context, Map<String, Object?> s) {
    final url = s['url'] as String? ?? '';
    final rules = PartyRules.fromJson(
      (s['rules'] as Map?)?.cast<String, Object?>() ?? const {},
    );
    final ends = DateTime.fromMillisecondsSinceEpoch(
      (s['ends_at'] as num?)?.toInt() ?? 0,
    );
    final guests = [
      for (final g in (s['guests'] as List?) ?? const [])
        if (g is Map) g,
    ];
    final added = [
      for (final a in (s['added'] as List?) ?? const [])
        if (a is Map) a,
    ];
    return GroupBody(
      children: [
        SettingsSection(
          header: 'The party is on',
          footer: 'Ends at ${TimeOfDay.fromDateTime(ends).format(context)}.',
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  if (s['svg'] case final String svg)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 240),
                      child: QrSvg(svg),
                    ),
                  const SizedBox(height: 12),
                  SelectableText(url, textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  const Dim(
                    'Guests must be on the same Wi-Fi as this phone.',
                    size: 13,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      TextButton.icon(
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        label: const Text('Copy link'),
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: url));
                          notify('Party', 'Link copied');
                        },
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.more_time_rounded, size: 18),
                        label: const Text('An hour longer'),
                        onPressed: () =>
                            _run(() async => p.action('longer', {'hours': 1})),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        SettingsSection(
          header: 'Guests can',
          children: [
            SettingsTile.toggle(
              title: 'Add songs',
              value: rules.add,
              onChanged: (v) => _run(
                () async => p.action('rules', {...rules.toJson(), 'add': v}),
              ),
            ),
            SettingsTile.toggle(
              title: 'Vote to skip',
              subtitle: rules.skip
                  ? '${s['votes'] ?? 0} of ${s['need'] ?? 2} votes'
                  : null,
              value: rules.skip,
              onChanged: (v) => _run(
                () async => p.action('rules', {...rules.toJson(), 'skip': v}),
              ),
            ),
          ],
        ),
        SettingsSection(
          header: 'Guests',
          footer: guests.isEmpty ? 'No one has joined yet.' : null,
          children: [
            for (final g in guests)
              SettingsTile(
                leading: SettingsIcon(
                  g['here'] == true
                      ? Icons.person_rounded
                      : Icons.person_outline_rounded,
                ),
                title: '${g['name']}',
                subtitle: switch ((g['added'] as num?)?.toInt() ?? 0) {
                  0 => g['here'] == true ? 'Here' : 'Away',
                  1 => 'Added 1 song',
                  final n => 'Added $n songs',
                },
                trailing: TextButton(
                  onPressed: () async {
                    if (!await confirmDelete(
                      context,
                      title: 'Remove ${g['name']}?',
                      message:
                          'Their link stops working and the songs they sent '
                          "that aren't queued yet are dropped.",
                      confirmLabel: 'Remove',
                    )) {
                      return;
                    }
                    await _run(
                      () async => p.action('remove', {'guest': g['id']}),
                    );
                  },
                  child: const Text('Remove'),
                ),
              ),
          ],
        ),
        if (added.isNotEmpty)
          SettingsSection(
            header: 'Added by guests',
            children: [
              for (final a in added)
                SettingsTile(
                  title: '${a['title']}',
                  subtitle: [
                    if ('${a['artist']}'.isNotEmpty) '${a['artist']}',
                    'from ${a['by']}',
                    switch (a['state']) {
                      'waiting' => 'on its way',
                      'played' => 'played',
                      'gone' => 'not queued',
                      _ => 'queued',
                    },
                  ].join(' · '),
                ),
            ],
          ),
        SettingsSection(
          children: [
            SettingsTile.action(
              leading: const SettingsIcon(Icons.stop_circle_rounded),
              title: 'End the party',
              destructive: true,
              onTap: () async {
                if (!await confirmDelete(
                  context,
                  title: 'End the party?',
                  message:
                      'The link stops working for everyone. Songs already '
                      'in your queue stay.',
                  confirmLabel: 'End',
                )) {
                  return;
                }
                await _run(p.stop);
              },
            ),
          ],
        ),
      ],
    );
  }
}
