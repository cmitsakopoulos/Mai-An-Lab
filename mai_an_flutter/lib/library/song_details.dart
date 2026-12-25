import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/catalogue_sync.dart' show SongDetails, kEditableFacts;
import '../data/library_repository.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';

/// A song's year, genre and track number by hand, from its menu. What was
/// found online says so and can be taken back. True when something changed.
Future<bool> showSongDetails(
  BuildContext context,
  LibraryRepository repo,
  String uid,
) async {
  final d = await repo.songDetails(uid);
  if (d == null || !context.mounted) return false;
  final changes = await showFrostedSheet<Map<String, Object?>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _SongDetails(d),
  );
  if (changes == null || changes.isEmpty) return false;
  return repo.editSongDetails(uid, changes);
}

class _SongDetails extends StatefulWidget {
  const _SongDetails(this.song);
  final SongDetails song;

  @override
  State<_SongDetails> createState() => _SongDetailsState();
}

class _SongDetailsState extends State<_SongDetails> {
  late final _fields = {
    for (final f in kEditableFacts)
      f: TextEditingController(text: widget.song.fields[f]),
  };

  static const _names = {
    'year': 'Year',
    'genre': 'Genre',
    'track_no': 'Track number',
  };

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  String _text(String f) => _fields[f]!.text.trim();

  Map<String, Object?> get _changes => {
    for (final f in kEditableFacts)
      if (_text(f) != widget.song.fields[f]) f: _text(f),
  };

  /// Why it can't be saved; null when it can.
  String? get _wrong => switch (_text('year')) {
    '' => null,
    // A whole date that was there already may stay.
    final y when y == widget.song.fields['year'] => null,
    final y when RegExp(r'^\d{4}$').hasMatch(y) => null,
    _ => 'A year has four digits',
  };

  Widget _field(String f) {
    final song = widget.song, number = f != 'genre';
    // Still what was found, not something typed since.
    final found = song.found.contains(f) && _text(f) == song.fields[f];
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: TextField(
        controller: _fields[f],
        keyboardType: number ? TextInputType.number : TextInputType.text,
        textCapitalization: TextCapitalization.words,
        inputFormatters: [
          if (f == 'track_no') FilteringTextInputFormatter.digitsOnly,
        ],
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: _names[f],
          helperText: found
              ? 'Found online. Not in your music file'
              : song.found.contains(f) && _text(f).isEmpty
              ? 'Stays empty from now on'
              : null,
          errorText: f == 'year' ? _wrong : null,
          suffixIcon: found
              ? TextButton(
                  onPressed: () => setState(_fields[f]!.clear),
                  child: const Text('Undo'),
                )
              : null,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Tokens.radiusControl),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final song = widget.song, changes = _changes;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        18,
        0,
        18,
        18 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            song.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.tones.text,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          Text(
            [
              for (final s in [song.artist, song.album])
                if (s.isNotEmpty) s,
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: context.tones.dim, fontSize: 13),
          ),
          for (final f in kEditableFacts) _field(f),
          const SizedBox(height: 12),
          Text(
            'What you type goes to all your devices and into your music '
            'files too.',
            style: TextStyle(color: context.tones.dim, fontSize: 12.5),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: changes.isEmpty || _wrong != null
                ? null
                : () => Navigator.pop(context, changes),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}
