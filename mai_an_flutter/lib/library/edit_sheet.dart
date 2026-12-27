import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:maian_native/maian_native.dart';

import '../core/db_worker.dart' show DbWorkerException;
import '../core/py_text.dart' show pyLower;
import '../ui/anchored_menu.dart';
import '../ui/frost.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'browse_view.dart' show playlistColor;
import 'library_controller.dart';
import 'library_dialogs.dart' show kPlaylistColorHex, kPlaylistColors;
import 'library_pictures.dart';

/// Where the Edit finds pictures, and what follows an artist or genre that
/// changed.
abstract final class LibraryEdits {
  static List<PictureSource> Function()? _sources;
  static ArtWeb Function()? _web;
  static void Function()? _factsChanged;

  static void setUp({
    List<PictureSource> Function()? sources,
    ArtWeb Function()? web,
    void Function()? factsChanged,
  }) {
    _sources = sources;
    _web = web;
    _factsChanged = factsChanged;
  }
}

/// What Auto-Play goes by: it learns anew when one of these changed.
const _facts = {
  'by', 'guests', 'genre', 'artist', 'name', 'genres', 'country', //
  'joint', 'part',
};

/// The Edit of a song, an album, an artist or a playlist, from its long-press
/// menu: its row [id], or the one called [uid]. [cover] is what it looks like
/// now, where the library itself has no picture of it. True once saved.
Future<bool> editItem(
  BuildContext context,
  LibraryController library,
  EditKind kind, {
  int? id,
  String? uid,
  Widget Function(double size)? cover,
  required void Function(String) say,
}) async {
  final repo = library.repository;
  if (repo == null || !repo.writable) {
    say('The library is read-only here.');
    return false;
  }
  try {
    final item = await repo.readEdit(kind, id: id, uid: uid);
    final words = await repo.editWords();
    if (item == null) {
      say('There is nothing to edit here.');
      return false;
    }
    if (!context.mounted) return false;
    final saved = await showFrostedSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => EditSheet(
        kind: kind,
        item: item,
        words: words,
        cover: cover,
        onSave: (changes, picture) async {
          final there = await repo.applyEdit(
            kind,
            item['uid']! as String,
            changes,
            picture: picture,
          );
          return there ? null : 'It is no longer in your library.';
        },
      ),
    );
    if (saved == null) return false;
    await library.reload();
    if (saved.any(_facts.contains)) LibraryEdits._factsChanged?.call();
    say('Saved ${item['title'] ?? item['name']}');
    return true;
  } catch (e) {
    say('Couldn’t open it: ${_words(e)}');
    return false;
  }
}

String _words(Object e) => e is DbWorkerException ? e.message : '$e';

String _songs(Object? n) => n == 1 ? '1 song' : '$n songs';

/// The sheet itself: a picture, the fields of its kind, Save at the top. It
/// stays open, with what was typed, when saving fails.
class EditSheet extends StatefulWidget {
  const EditSheet({
    super.key,
    required this.kind,
    required this.item,
    required this.words,
    required this.onSave,
    this.cover,
  });

  final EditKind kind;

  /// What [Edits.read] gave.
  final Map<String, Object?> item;
  final EditWords words;
  final Widget Function(double size)? cover;

  /// Saves; what went wrong, or null.
  final Future<String?> Function(Map<String, Object?>, PictureChange?) onSave;

  @override
  State<EditSheet> createState() => _EditSheetState();
}

/// A joint name ("Ann & Bo") and whom it stands for.
class _Joint {
  _Joint(this.name, this.acts, this.songs)
    : several = acts.length > 1,
      names = _NameList(acts.length > 1 ? acts : namesWritten(name));
  final String name;
  final List<String> acts;
  final int songs;
  bool several;
  final _NameList names;

  List<String> get now => several && names.all.isNotEmpty ? names.all : [name];
  bool get changed => !_same(now, acts);
}

/// Names being edited: those there are, and one being typed.
class _NameList {
  _NameList(Iterable<String> names) : names = [...names];
  final List<String> names;
  final text = TextEditingController();

  bool has(String n) => names.any((x) => pyLower(x) == pyLower(n));

  List<String> get all => [
    ...names,
    if (text.text.trim() case final t when t.isNotEmpty && !has(t)) t,
  ];

  void add([String? name]) {
    final t = (name ?? text.text).trim();
    if (t.isNotEmpty && !has(t)) names.add(t);
    text.clear();
  }
}

bool _same(List<String> a, List<String> b) =>
    a.length == b.length && a.indexed.every((e) => e.$2 == b[e.$1]);

class _EditSheetState extends State<EditSheet> {
  Map<String, Object?> get item => widget.item;
  EditKind get kind => widget.kind;

  static const _texts = {
    EditKind.song: [
      'title', 'album', 'album_artist', 'year', 'track_no', 'genre', //
    ],
    EditKind.album: ['title', 'artist', 'year'],
    EditKind.artist: ['name'],
    EditKind.playlist: ['name'],
  };
  static const _lists = {
    EditKind.song: ['by', 'guests'],
    EditKind.artist: ['genres'],
  };

  late final _text = {
    for (final f in _texts[kind]!) f: TextEditingController(text: _was(f)),
  };
  late final _names = {
    for (final f in _lists[kind] ?? const <String>[]) f: _NameList(_list(f)),
  };
  late final _joint = [
    for (final j in (item['joint'] as List<Object?>?) ?? const [])
      if (j case {
        'name': final String name,
        'acts': final List<Object?> acts,
        'songs': final int n,
      })
        _Joint(name, acts.cast<String>(), n),
  ];
  late String _country = _was('country');
  late String _color = _was('color');
  final _part = <String>{};

  PictureChange? _picture;
  late bool _songOnly = item['song_only'] == true;
  bool _online = false, _allJoint = false, _saving = false;
  static int _nextPick = 0;
  int? _pendingPick;
  bool get _picking => _pendingPick != null;
  String? _error;

  String _was(String f) => '${item[f] ?? ''}';
  List<String> _list(String f) =>
      ((item[f] as List<Object?>?) ?? const []).cast<String>();

  @override
  void dispose() {
    if (_pendingPick case final id?) {
      MaianNative.cancelPicture(id).ignore();
    }
    for (final t in [
      ..._text.values,
      for (final n in _names.values) n.text,
      for (final j in _joint) j.names.text,
    ]) {
      t.dispose();
    }
    super.dispose();
  }

  String _now(String f) => _text[f]!.text.trim();

  Map<String, Object?> get _changes => {
    for (final f in _text.keys)
      if (_now(f) != _was(f).trim()) f: _now(f),
    for (final MapEntry(:key, value: v) in _names.entries)
      if (!_same(v.all, _list(key))) key: v.all,
    if (_country != _was('country')) 'country': _country,
    if (_color != _was('color')) 'color': _color,
    if (_joint.where((j) => j.changed).toList() case final js
        when js.isNotEmpty)
      'joint': [
        for (final j in js) {'name': j.name, 'acts': j.now},
      ],
    if (_part.isNotEmpty) 'part': [..._part],
  };

  /// Whom or what it can't be without.
  static const _needed = {
    'title': 'It needs a title',
    'name': 'It needs a name',
  };

  String? _wrong(String f) => switch (f) {
    'year' when _now(f).isNotEmpty && _now(f) != _was(f) =>
      RegExp(r'^\d{4}$').hasMatch(_now(f)) ? null : 'A year has four digits',
    _ when _now(f).isEmpty => _needed[f],
    _ => null,
  };

  bool get _canSave =>
      !_saving &&
      !_picking &&
      _text.keys.every((f) => _wrong(f) == null) &&
      (_picture != null || _changes.isNotEmpty);

  Future<void> _save() async {
    if (!_canSave) return;
    final changes = _changes, picture = _picture;
    setState(() {
      _saving = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.onSave(
        changes,
        picture == null
            ? null
            : PictureChange(picture.picture, songOnly: _oneSong),
      );
    } catch (e) {
      error = 'Couldn’t save: ${_words(e)}';
    }
    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context, {...changes.keys, if (picture != null) 'picture'});
    } else {
      setState(() {
        _saving = false;
        _error = error;
      });
    }
  }

  /// The picture is only this song's: chosen so, or it has no album.
  bool get _oneSong => _songOnly && _albumSongs > 1;
  int get _albumSongs => (item['album_songs'] as int?) ?? 0;

  // ── the picture ──

  Map<Object?, Object?>? get _has => item['picture'] as Map<Object?, Object?>?;

  /// Whether there is one to take away: chosen, found, or just picked.
  bool get _removable =>
      _picture?.picture != null ||
      _picture == null && (_has?['chosen'] == true || _has?['url'] != null);

  Widget _shown(double size) {
    final picked = _picture;
    if (picked?.picture case final p?) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(
          kind == EditKind.artist ? size / 2 : Tokens.tileRadius(size),
        ),
        child: Image.memory(
          p.bytes,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
        ),
      );
    }
    final hash = picked == null ? (_has?['hash'] as String?) : null;
    if (hash == null && picked == null && widget.cover != null) {
      return widget.cover!(size);
    }
    return LibraryPicture(hash, size: size, artist: kind == EditKind.artist);
  }

  Future<void> _own() async {
    if (_picking || _saving) return;
    final id = ++_nextPick;
    setState(() => _pendingPick = id);
    try {
      final bytes = await MaianNative.pickPicture(
        requestId: id,
        maxPx: 500,
        maxBytes: kThumbMaxBytes,
      );
      if (bytes == null || !mounted) return;
      final picture = ArtPicture(bytes);
      if (!picture.fits) {
        setState(() => _error = 'This picture can’t be read.');
        return;
      }
      setState(() {
        _picture = PictureChange(picture);
        _online = false;
        _error = null;
      });
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.message ?? 'No picture came.');
    } finally {
      if (mounted) setState(() => _pendingPick = null);
    }
  }

  Widget _pictures() {
    final artist = kind == EditKind.artist;
    Widget button(IconData icon, String label, VoidCallback run) =>
        TextButton.icon(
          onPressed: _saving || _picking ? null : run,
          icon: Icon(icon, size: 19),
          label: Text(label),
          style: TextButton.styleFrom(
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            AnimatedSwitcher(
              duration: _still ? Duration.zero : Tokens.motionBase,
              child: KeyedSubtree(
                key: ValueKey(_picture),
                child: Semantics(
                  image: true,
                  label: artist ? 'Picture' : 'Cover',
                  child: _shown(112),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (LibraryEdits._sources != null)
                    button(
                      _online
                          ? Icons.expand_less_rounded
                          : Icons.travel_explore_rounded,
                      'Find one online',
                      () => setState(() => _online = !_online),
                    ),
                  if (MaianNative.picksPictures)
                    button(
                      Icons.photo_library_outlined,
                      'Pick a photo',
                      () => _own().ignore(),
                    ),
                  if (_removable)
                    button(
                      Icons.hide_image_outlined,
                      artist ? 'Take the picture off' : 'Take the cover off',
                      () => setState(
                        () => _picture = _has == null
                            ? null
                            : const PictureChange(null),
                      ),
                    )
                  else if (_picture != null)
                    button(
                      Icons.undo_rounded,
                      'Leave it as it was',
                      () => setState(() => _picture = null),
                    ),
                ],
              ),
            ),
          ],
        ),
        Reveal(
          child: !_online
              ? null
              : _Online(
                  key: const ValueKey('online'),
                  kind: kind,
                  artist: switch (kind) {
                    EditKind.song =>
                      _was('album_artist').isNotEmpty
                          ? _was('album_artist')
                          : _was('album_by').isNotEmpty
                          ? _was('album_by')
                          : _list('by').join(' '),
                    EditKind.album => _was('artist'),
                    _ => '',
                  },
                  words: switch (kind) {
                    EditKind.song =>
                      _albumSongs > 0 ? _was('album') : _was('title'),
                    EditKind.album => _was('title'),
                    EditKind.artist => _was('name'),
                    EditKind.playlist => '',
                  },
                  chosen: _picture?.picture,
                  onPick: (p) {
                    if (_picking || _saving) return;
                    setState(() {
                      _picture = PictureChange(p);
                      _error = null;
                    });
                  },
                ),
        ),
        Reveal(
          child: _picture == null || _albumSongs < 2
              ? null
              : Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: false,
                        label: Text('All $_albumSongs songs of the album'),
                      ),
                      const ButtonSegment(
                        value: true,
                        label: Text('Only this song'),
                      ),
                    ],
                    selected: {_songOnly},
                    onSelectionChanged: (s) =>
                        setState(() => _songOnly = s.single),
                  ),
                ),
        ),
      ],
    );
  }

  // ── the fields ──

  bool get _still => MediaQuery.disableAnimationsOf(context);

  static const _labels = {
    'title': 'Title',
    'name': 'Name',
    'album': 'Album',
    'album_artist': 'Album artist',
    'artist': 'Artist',
    'year': 'Year',
    'track_no': 'Track number',
    'genre': 'Genre',
    'genres': 'Genres',
    'by': 'Artists',
    'guests': 'Guests',
    'country': 'Country',
  };

  InputDecoration _box(String f, {String? hint, Widget? end}) {
    final found = _list('found').contains(f);
    final now = _text[f] == null ? null : _now(f);
    final is_ = switch (f) {
      'country' => _country == _was(f),
      'genres' => _same(_names[f]!.all, _list(f)),
      _ => now == _was(f),
    };
    return InputDecoration(
      labelText: _labels[f],
      floatingLabelBehavior: FloatingLabelBehavior.always,
      hintText: hint,
      hintStyle: TextStyle(color: context.tones.textTertiary),
      helperMaxLines: 2,
      helperText: !found
          ? null
          : is_
          ? kind == EditKind.song
                ? 'Found online. Not in your music file'
                : 'Found online'
          : now == ''
          ? 'Stays empty from now on'
          : null,
      errorText: _text[f] == null ? null : _wrong(f),
      suffixIcon: found && is_ && _text[f] != null
          ? TextButton(
              onPressed: () => setState(_text[f]!.clear),
              child: const Text('Undo'),
            )
          : end,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Tokens.radiusControl),
      ),
    );
  }

  Widget _field(String f, {String? hint}) {
    final number = f == 'year' || f == 'track_no';
    return TextField(
      key: ValueKey('edit $f'),
      controller: _text[f],
      enabled: !_saving,
      keyboardType: number ? TextInputType.number : TextInputType.text,
      textCapitalization: TextCapitalization.words,
      textInputAction: TextInputAction.next,
      inputFormatters: [
        if (f == 'track_no') FilteringTextInputFormatter.digitsOnly,
      ],
      onChanged: (_) => setState(() {}),
      decoration: _box(f, hint: hint),
    );
  }

  Widget _nameField(String f, List<String> known, String add) {
    return _Names(
      key: ValueKey('edit $f'),
      list: _names[f]!,
      known: known,
      add: add,
      decoration: _box(f),
      onChanged: () => setState(() {}),
    );
  }

  List<Widget> _songFields() => [
    _field('title'),
    _nameField('by', widget.words.artists, 'Add an artist'),
    _nameField('guests', widget.words.artists, 'Add a guest (feat.)'),
    _field('album'),
    _field('album_artist', hint: _was('album_by')),
    Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: _field('year')),
        const SizedBox(width: 12),
        Expanded(child: _field('track_no')),
      ],
    ),
    _field('genre'),
  ];

  Widget _countryField() => Builder(
    builder: (context) => InkWell(
      key: const ValueKey('edit country'),
      borderRadius: BorderRadius.circular(Tokens.radiusControl),
      onTap: _saving
          ? null
          : () async {
              final here = {...widget.words.countries.take(8)};
              final rest = kCountryNames.keys.toList()
                ..removeWhere(here.contains)
                ..sort((a, b) => countryLabel(a).compareTo(countryLabel(b)));
              final picked = await showAnchoredMenu<String>(
                context,
                selected: _country,
                filterHint: 'Find a country',
                items: [
                  const AnchoredMenuItem(value: '', label: 'None'),
                  for (final c in here)
                    AnchoredMenuItem(value: c, label: countryLabel(c)),
                  for (final (i, c) in rest.indexed)
                    AnchoredMenuItem(
                      value: c,
                      label: countryLabel(c),
                      dividerBefore: i == 0,
                    ),
                ],
              );
              if (picked != null && mounted) setState(() => _country = picked);
            },
      child: InputDecorator(
        decoration: _box(
          'country',
          end: Icon(Icons.expand_more_rounded, color: context.tones.dim),
        ),
        child: Text(
          _country.isEmpty ? 'None' : countryLabel(_country),
          style: TextStyle(
            color: _country.isEmpty ? context.tones.dim : context.tones.text,
            fontSize: 16,
          ),
        ),
      ),
    ),
  );

  List<Widget> _artistFields() => [
    _field('name'),
    _nameField('genres', widget.words.genres, 'Add a genre'),
    _countryField(),
    if (_joint.isNotEmpty) _jointPart(),
    if (_list('aliases').isNotEmpty) _aliases(),
  ];

  /// Joint names shown before "Show all".
  static const _fewJoint = 2;

  Widget _jointPart() {
    final shown = _allJoint ? _joint : _joint.take(_fewJoint);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('One act or several?'),
        for (final j in shown)
          Padding(
            key: ValueKey('joint ${j.name}'),
            padding: const EdgeInsets.only(top: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '“${j.name}” · ${_songs(j.songs)}',
                  style: TextStyle(color: context.tones.text, fontSize: 14),
                ),
                const SizedBox(height: 8),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, label: Text('One act')),
                    ButtonSegment(value: true, label: Text('Several')),
                  ],
                  selected: {j.several},
                  onSelectionChanged: _saving
                      ? null
                      : (s) => setState(() => j.several = s.single),
                ),
                Reveal(
                  child: !j.several
                      ? null
                      : Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: _Names(
                            list: j.names,
                            known: widget.words.artists,
                            add: 'Add an artist',
                            decoration: InputDecoration(
                              labelText: 'They are',
                              floatingLabelBehavior:
                                  FloatingLabelBehavior.always,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(
                                  Tokens.radiusControl,
                                ),
                              ),
                            ),
                            onChanged: () => setState(() {}),
                          ),
                        ),
                ),
              ],
            ),
          ),
        if (_joint.length > _fewJoint)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _allJoint = !_allJoint),
              child: Text(
                _allJoint ? 'Show less' : 'Show all ${_joint.length}',
              ),
            ),
          ),
      ],
    );
  }

  Widget _aliases() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _heading('Also written as'),
      for (final a in _list('aliases'))
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              a,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _part.contains(a)
                    ? context.tones.dim
                    : context.tones.text,
                fontSize: 14,
              ),
            ),
            TextButton(
              onPressed: _saving
                  ? null
                  : () => setState(
                      () => _part.contains(a) ? _part.remove(a) : _part.add(a),
                    ),
              child: Text(
                _part.contains(a) ? 'Keep together' : 'Somebody else',
              ),
            ),
          ],
        ),
    ],
  );

  Widget _heading(String text) => Text(
    text,
    style: TextStyle(
      color: context.tones.text,
      fontSize: 15,
      fontWeight: FontWeight.w700,
    ),
  );

  Widget _colors() {
    final now = _color.isEmpty ? kPlaylistColorHex : _color;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading('Colour'),
        const SizedBox(height: 6),
        Wrap(
          children: [
            for (final c in {kPlaylistColorHex, ...kPlaylistColors, now})
              Semantics(
                button: true,
                selected: c == now,
                label: 'Colour $c',
                child: InkResponse(
                  key: ValueKey('color $c'),
                  radius: 22,
                  onTap: _saving ? null : () => setState(() => _color = c),
                  child: SizedBox.square(
                    dimension: 44,
                    child: Center(
                      child: AnimatedContainer(
                        duration: _still ? Duration.zero : Tokens.motionFast,
                        width: c == now ? 32 : 26,
                        height: c == now ? 32 : 26,
                        decoration: BoxDecoration(
                          color: playlistColor(c),
                          shape: BoxShape.circle,
                          border: Border.all(
                            width: c == now ? 3 : 1,
                            color: c == now
                                ? context.tones.text
                                : context.tones.border,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  String get _title => switch (kind) {
    EditKind.song => 'Edit song',
    EditKind.album => 'Edit album',
    EditKind.artist => 'Edit artist',
    EditKind.playlist => 'Edit playlist',
  };

  String get _note => switch (kind) {
    EditKind.song =>
      'What you type goes to all your devices and into your music files. '
          'A cover you choose stays in your library.',
    EditKind.album =>
      'Changes ${_songs(item['songs'])}, on all your devices and in your '
          'music files. A cover you choose stays in your library.',
    EditKind.artist =>
      'A new name goes into your music files. Everything else stays in your '
          'library, on all your devices.',
    EditKind.playlist => 'Changes it on all your devices.',
  };

  @override
  Widget build(BuildContext context) {
    final fields = switch (kind) {
      EditKind.song => _songFields(),
      EditKind.album => [_field('title'), _field('artist'), _field('year')],
      EditKind.artist => _artistFields(),
      EditKind.playlist => [_field('name'), _colors()],
    };
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 12, 4),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  color: context.tones.dim,
                  tooltip: 'Close without saving',
                  onPressed: () => Navigator.pop(context),
                ),
                Expanded(
                  child: Text(
                    _title,
                    style: TextStyle(
                      color: context.tones.text,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                FilledButton(
                  onPressed: _canSave ? () => _save().ignore() : null,
                  child: _saving
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save'),
                ),
              ],
            ),
          ),
          Reveal(
            child: _error == null
                ? null
                : Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: context.status(const Color(0xFFFF4444)),
                        fontSize: 13,
                      ),
                    ),
                  ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _pictures(),
                  for (final f in fields) ...[const SizedBox(height: 18), f],
                  const SizedBox(height: 16),
                  Text(
                    _note,
                    style: TextStyle(color: context.tones.dim, fontSize: 12.5),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── names ──────────────────────────────────────────────────────────────────

/// Several names in one field: each a chip that goes with its ✕ and is typed
/// over with a tap, and room to type another. What the library already knows
/// is offered while typing.
class _Names extends StatelessWidget {
  const _Names({
    super.key,
    required this.list,
    required this.known,
    required this.add,
    required this.decoration,
    required this.onChanged,
  });

  final _NameList list;
  final List<String> known;
  final String add;
  final InputDecoration decoration;
  final VoidCallback onChanged;

  List<String> get _offers {
    final t = pyLower(list.text.text.trim());
    if (t.isEmpty) return const [];
    final starts = <String>[], holds = <String>[];
    for (final k in known) {
      final l = pyLower(k);
      if (l == t && k == list.text.text.trim() || list.has(k)) continue;
      if (l.startsWith(t)) {
        starts.add(k);
      } else if (l.contains(t)) {
        holds.add(k);
      }
      if (starts.length >= 4) break;
    }
    return [...starts, ...holds].take(4).toList();
  }

  @override
  Widget build(BuildContext context) {
    void did(VoidCallback run) {
      run();
      onChanged();
    }

    return InputDecorator(
      decoration: decoration.copyWith(
        contentPadding: const EdgeInsets.fromLTRB(12, 14, 12, 6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (list.names.isNotEmpty)
            Wrap(
              spacing: 8,
              children: [
                for (final n in list.names)
                  InputChip(
                    label: Text(n),
                    tooltip: 'Change $n',
                    deleteButtonTooltipMessage: 'Take $n off',
                    onPressed: () => did(() {
                      list.add();
                      list.names.remove(n);
                      list.text.text = n;
                    }),
                    onDeleted: () => did(() => list.names.remove(n)),
                  ),
              ],
            ),
          TextField(
            controller: list.text,
            textCapitalization: TextCapitalization.words,
            onChanged: (_) => onChanged(),
            onSubmitted: (_) => did(list.add),
            decoration: InputDecoration(
              hintText: add,
              hintStyle: TextStyle(color: context.tones.dim, fontSize: 14),
              border: InputBorder.none,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
              suffixIcon: list.text.text.trim().isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.add_rounded),
                      tooltip: 'Add ${list.text.text.trim()}',
                      onPressed: () => did(list.add),
                    ),
            ),
          ),
          if (_offers case final offers when offers.isNotEmpty)
            Wrap(
              spacing: 8,
              children: [
                for (final o in offers)
                  ActionChip(
                    avatar: const Icon(Icons.add_rounded, size: 16),
                    label: Text(o),
                    onPressed: () => did(() => list.add(o)),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

// ── pictures online ────────────────────────────────────────────────────────

/// What the shops and MusicBrainz have, to choose from. Asked for by the
/// user's own tap, so also while looking things up by itself is off.
class _Online extends StatefulWidget {
  const _Online({
    super.key,
    required this.kind,
    required this.artist,
    required this.words,
    required this.chosen,
    required this.onPick,
  });

  final EditKind kind;

  /// Whose covers.
  final String artist;

  /// Looked for first.
  final String words;
  final ArtPicture? chosen;
  final void Function(ArtPicture) onPick;

  @override
  State<_Online> createState() => _OnlineState();
}

class _OnlineState extends State<_Online> {
  late final _field = TextEditingController(text: widget.words);
  final _web = LibraryEdits._web?.call();
  List<PictureOffer>? _offers;
  final _small = <String, Future<ArtPicture?>>{};
  bool _busy = false;
  String? _why;
  StreamSubscription<List<PictureOffer>>? _looking;

  /// Offered, but the picture itself couldn't be had.
  final _broken = <String>{};

  bool get _artist => widget.kind == EditKind.artist;

  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void dispose() {
    _looking?.cancel();
    _web?.close();
    _field.dispose();
    super.dispose();
  }

  void _look() {
    final words = _field.text.trim();
    if (words.isEmpty) return;
    _looking?.cancel();
    setState(() {
      _busy = true;
      _why = null;
      _offers = null;
      _broken.clear();
    });
    // What the quick one has is there at once, the rest comes after it.
    _looking =
        findPictures(
          LibraryEdits._sources!(),
          artist: _artist ? words : widget.artist,
          album: _artist ? null : words,
        ).listen(
          (found) => setState(() => _offers = found),
          onError: (Object e) => _why = e is SourceUnavailable
              ? 'Couldn’t reach Deezer or MusicBrainz. Try again later.'
              : '$e',
          onDone: () => setState(() {
            _busy = false;
            if (_offers?.isEmpty ?? true) {
              _why ??= 'Nothing found. Try other words.';
            }
          }),
        );
  }

  Future<ArtPicture?> _get(String url) => _small[url] ??= () async {
    ArtPicture? p;
    try {
      p = await _web?.small(url);
    } catch (_) {}
    if (p == null && mounted) {
      setState(() => _broken.add(url));
      _small.remove(url)?.ignore();
    }
    return p;
  }();

  Widget _offer(PictureOffer o) => SizedBox(
    width: 104,
    child: FutureBuilder(
      future: _get(o.url),
      builder: (context, got) {
        final p = got.data;
        final on = p != null && identical(p, widget.chosen);
        final accent = Theme.of(context).colorScheme.primary;
        final under = [o.by, o.year].where((s) => s.isNotEmpty).join(' · ');
        final radius = _artist ? 50.0 : Tokens.tileRadius(96) + 3;
        return Semantics(
          button: true,
          selected: on,
          label: '${_artist ? 'Picture of' : 'Cover of'} ${o.title} $under',
          child: InkWell(
            borderRadius: BorderRadius.circular(radius),
            onTap: p == null ? null : () => widget.onPick(p),
            child: Column(
              children: [
                AnimatedContainer(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : Tokens.motionFast,
                  width: 100,
                  height: 100,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(radius),
                    border: Border.all(
                      width: 2,
                      color: on ? accent : Colors.transparent,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(radius - 3),
                    child: p != null
                        ? Image.memory(p.bytes, fit: BoxFit.cover)
                        : ColoredBox(color: context.tones.surfaceElevated),
                  ),
                ),
                Text(
                  o.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.tones.text, fontSize: 12),
                ),
                if (under.isNotEmpty)
                  Text(
                    under,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.tones.dim, fontSize: 11),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final offers = [
      for (final o in _offers ?? const <PictureOffer>[])
        if (!_broken.contains(o.url)) o,
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('find picture'),
            controller: _field,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _look(),
            decoration: InputDecoration(
              isDense: true,
              hintText: _artist
                  ? 'Artist'
                  : widget.kind == EditKind.playlist
                  ? 'An album whose cover you like'
                  : 'Album',
              hintStyle: TextStyle(color: context.tones.dim),
              suffixIcon: IconButton(
                icon: const Icon(Icons.search_rounded),
                tooltip: 'Look for pictures',
                onPressed: _look,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Tokens.radiusControl),
              ),
            ),
          ),
          SizedBox(
            height: 3,
            child: _busy ? const LinearProgressIndicator(minHeight: 3) : null,
          ),
          if (_why case final why?)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                why,
                style: TextStyle(color: context.tones.dim, fontSize: 13),
              ),
            ),
          Reveal(
            child: offers.isEmpty
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: SizedBox(
                      height: 106 + MediaQuery.textScalerOf(context).scale(36),
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: offers.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 6),
                        itemBuilder: (_, i) => KeyedSubtree(
                          key: ValueKey(offers[i].url),
                          child: _offer(offers[i]),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
