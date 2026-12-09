import 'package:flutter/material.dart';

import '../ui/tokens.dart';
import 'grey_actions.dart' show sizeLabel;

/// Free up space (5.0 D.5): what it needs of the library. LibraryController
/// is the app's.
abstract interface class FreeUpLibrary {
  /// How much music is here, and how much is of songs another device also
  /// has; null when the library can't be changed.
  Future<({int here, int files, int could, int couldFiles})?> freeUpCheck(
    Set<String> keep,
  );

  /// Frees up to [bytes], each file under the last-copy rule.
  Future<({int bytes, int files, int kept, String? failed})> freeUp(
    int bytes, {
    Set<String> keep,
    void Function(String path)? release,
  });
}

const _gb = 1 << 30;
const _amounts = [1 * _gb, 5 * _gb, 10 * _gb, 25 * _gb, 50 * _gb];

/// Free up space on this phone: how much is here and could go, a choice of
/// how much to free, then the run, then what it came to (a snackbar).
Future<void> freeUpSpace(
  BuildContext context,
  FreeUpLibrary lib, {
  required Set<String> keep,
  void Function(String path)? release,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String t) => messenger.showSnackBar(SnackBar(content: Text(t)));
  final c = await lib.freeUpCheck(keep);
  if (!context.mounted) return;
  if (c == null) return say('The library is read-only.');
  if (c.couldFiles == 0) {
    return say('Nothing can go: no other device holds music this phone has.');
  }
  final choices = [
    for (final a in _amounts)
      if (a < c.could) a,
  ];
  var pick = choices.isEmpty ? c.could : choices[choices.length > 1 ? 1 : 0];
  final go = await showDialog<int>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, set) => AlertDialog(
        backgroundColor: Tokens.surface,
        title: const Text(
          'Free up space',
          style: TextStyle(color: Tokens.text),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Music on this phone: ${sizeLabel(c.here)} in ${c.files} '
              'files. Up to ${sizeLabel(c.could)} (${c.couldFiles} files) is '
              'of songs another device also has; each goes only if another '
              'device holds the very same file.',
              style: const TextStyle(color: Tokens.dim, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final a in [...choices, c.could])
                  ChoiceChip(
                    label: Text(
                      a == c.could ? 'All that can go' : sizeLabel(a),
                    ),
                    selected: pick == a,
                    onSelected: (_) => set(() => pick = a),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'The longest unplayed go first. Songs you marked Keep on this '
              'phone stay. The songs stay in your library, grey here, and '
              'can come back from a device that has them.',
              style: TextStyle(color: Tokens.dim, fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, pick),
            child: const Text('Free up space'),
          ),
        ],
      ),
    ),
  );
  if (go == null || !context.mounted) return;
  messenger.showSnackBar(
    const SnackBar(
      content: Text('Freeing up space…'),
      duration: Duration(minutes: 5),
    ),
  );
  final r = await lib.freeUp(go, keep: keep, release: release);
  messenger.hideCurrentSnackBar();
  final why = r.failed != null
      ? ' — ${r.failed}'
      : r.kept > 0
      ? ' — ${r.kept} kept: no other device is known to hold the same file'
      : '';
  say(
    'Freed ${sizeLabel(r.bytes)} (${r.files} '
    'file${r.files == 1 ? '' : 's'})$why',
  );
}
