import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show LyricLine, LyricsLookupError, SongLyrics, lyricIndexAt;

import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../player_controller.dart';

/// Lyrics (5.1): the words of the song playing, in place of the artwork on
/// Now playing. Kept in the library (`song_lyrics`), never in the files;
/// looked up when first opened, by the Companion when one is linked.
/// Timed ones follow the song: the line being sung lit and kept in view,
/// and a tap on a line plays from there.
class LyricsPanel extends StatefulWidget {
  const LyricsPanel({super.key, required this.player, required this.accent});

  final PlayerController player;
  final Color accent;

  @override
  State<LyricsPanel> createState() => LyricsPanelState();
}

@visibleForTesting
class LyricsPanelState extends State<LyricsPanel> {
  PlayerController get p => widget.player;

  String _path = '';
  SongLyrics? _l;
  String? _error;
  bool _loading = false;
  int _ask = 0;

  List<LyricLine> _lines = const [];
  List<GlobalKey> _keys = const [];
  int _cur = -2;

  /// Until when scrolling by hand holds the follow off.
  DateTime _heldUntil = DateTime(0);
  Timer? _unhold;

  @override
  void initState() {
    super.initState();
    p.addListener(_onPlayer);
    p.position.addListener(_onPos);
    _load();
  }

  @override
  void dispose() {
    p.removeListener(_onPlayer);
    p.position.removeListener(_onPos);
    _unhold?.cancel();
    super.dispose();
  }

  void _onPlayer() {
    if (p.currentPath != _path) _load();
  }

  Future<void> _load({bool force = false}) async {
    final path = p.currentPath, ask = p.lyricsOf, n = ++_ask;
    setState(() {
      _path = path;
      _error = null;
      _loading = path.isNotEmpty && ask != null;
      if (!force) _show(null);
    });
    if (!_loading) return;
    SongLyrics? got;
    String? err;
    try {
      got = await ask!(path, force: force);
    } on LyricsLookupError catch (e) {
      err = e.message;
    } catch (_) {
      err = 'Couldn’t get the lyrics';
    }
    if (!mounted || n != _ask) return;
    setState(() {
      _loading = false;
      _error = err;
      if (got != null || !force) _show(got);
    });
    if (force && err == null) {
      p.say(
        got != null && got.found
            ? 'Lyrics looked up again'
            : 'LRCLIB has none for this song',
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _onPos(jump: true));
  }

  void _show(SongLyrics? l) {
    _l = l;
    _lines = l?.lines ?? const [];
    _keys = [for (final _ in _lines) GlobalKey()];
    _cur = -2;
  }

  void _onPos({bool jump = false}) {
    if (_lines.isEmpty || !mounted) return;
    // A little ahead: a line lights as it starts to be sung, not after.
    final i = lyricIndexAt(_lines, p.position.value.inMilliseconds + 250);
    if (i == _cur && !jump) return;
    final was = _cur;
    setState(() => _cur = i);
    _follow(jump || (i - was).abs() > 3);
  }

  void _follow(bool jump) {
    if (DateTime.now().isBefore(_heldUntil) || _cur < 0) return;
    final ctx = _keys[_cur].currentContext;
    if (ctx == null) return;
    // Follow only inside the lyrics. A new line must not yank the outer
    // player away from the controls while the user is seeking.
    Scrollable.of(ctx).position.ensureVisible(
      ctx.findRenderObject()!,
      alignment: 0.36,
      duration: jump || MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 380),
      curve: Curves.easeOutCubic,
    );
  }

  void _hold() {
    _heldUntil = DateTime.now().add(const Duration(seconds: 5));
    _unhold?.cancel();
    _unhold = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      setState(() {});
      _follow(false);
    });
    setState(() {});
  }

  void _resume() {
    _unhold?.cancel();
    setState(() => _heldUntil = DateTime(0));
    _follow(false);
  }

  Future<void> _edit() async {
    final set = p.setLyrics;
    if (set == null) return;
    final path = _path;
    final ctl = TextEditingController(text: _l?.found == true ? _l!.text : '');
    final save = await showFrostedSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          MediaQuery.viewInsetsOf(sheet).bottom + 16,
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _l?.found == true ? 'Edit lyrics' : 'Add lyrics',
                  style: TextStyle(
                    color: sheet.tones.text,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Plain words, or timed ones (LRC: [mm:ss.xx] before each '
                  'line). Kept in the library and synced to your devices; '
                  'never written into the file. Leave it empty to say the '
                  'song has none.',
                  style: TextStyle(color: sheet.tones.dim, fontSize: 13),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctl,
                  minLines: 8,
                  maxLines: 14,
                  autofocus: true,
                  style: TextStyle(color: sheet.tones.text, fontSize: 14),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: sheet.tones.surface2,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(sheet, false),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () => Navigator.pop(sheet, true),
                      child: const Text('Save'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final text = ctl.text;
    ctl.dispose();
    if (save != true || !mounted) return;
    try {
      final l = await set(path, text);
      if (!mounted || path != _path) return;
      setState(() {
        _error = null;
        _show(l);
      });
      p.say('Lyrics saved');
    } catch (_) {
      p.say('Couldn’t save the lyrics');
    }
  }

  static const _sources = {
    'lrclib': 'LRCLIB',
    'tags': 'the song’s tags',
    'manual': 'you',
  };

  @override
  Widget build(BuildContext context) {
    final l = _l;
    Widget body;
    if (_path.isEmpty) {
      body = _empty(Icons.lyrics_outlined, 'Nothing playing');
    } else if (_loading && l == null) {
      body = Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(height: 12),
              Text(
                'Looking up the lyrics…',
                style: TextStyle(color: context.tones.dim, fontSize: 13),
              ),
            ],
          ),
        ),
      );
    } else if (l == null && _error != null) {
      body = _empty(
        Icons.cloud_off_rounded,
        'Couldn’t get the lyrics',
        detail: _error,
        action: ('Try again', () => _load(force: true)),
      );
    } else if (l == null) {
      body = _empty(
        Icons.lyrics_outlined,
        'No lyrics for this song',
        detail: 'It isn’t in the library yet, so there’s nowhere to keep them.',
      );
    } else if (l.status == 'instrumental') {
      body = _empty(
        Icons.music_note_rounded,
        'Instrumental',
        detail: 'No words to show.',
      );
    } else if (!l.found) {
      body = _empty(
        Icons.lyrics_outlined,
        'No lyrics found',
        detail: l.source == 'manual'
            ? 'You said this song has none.'
            : 'LRCLIB doesn’t have this song. You can add them yourself.',
        action: p.setLyrics == null ? null : ('Add lyrics…', _edit),
      );
    } else if (_lines.isEmpty) {
      body = _scroller(
        Text(
          l.plain,
          style: TextStyle(
            color: context.tones.text,
            fontSize: 17,
            height: 1.55,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    } else {
      body = _scroller(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < _lines.length; i++) _line(i),
            const SizedBox(height: 160),
          ],
        ),
      );
    }

    final held = _lines.isNotEmpty && DateTime.now().isBefore(_heldUntil);
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l == null || !l.found
                    ? 'Lyrics'
                    : '${l.synced ? 'Timed lyrics' : 'Lyrics'}'
                          '${_sources.containsKey(l.source) ? ' · from ${_sources[l.source]}' : ''}',
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
            ),
            if (_loading && l != null)
              const Padding(
                padding: EdgeInsets.only(right: 4),
                child: SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.6),
                ),
              ),
            if (_path.isNotEmpty)
              PopupMenuButton<String>(
                icon: Icon(Icons.more_horiz_rounded, color: context.tones.dim),
                tooltip: 'Lyrics options',
                color: context.tones.surface2,
                onSelected: (v) => switch (v) {
                  'again' => _load(force: true),
                  'edit' => _edit(),
                  _ => null,
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'again',
                    child: Text('Look up again'),
                  ),
                  if (p.setLyrics != null && l != null)
                    PopupMenuItem(
                      value: 'edit',
                      child: Text(l.found ? 'Edit lyrics…' : 'Add lyrics…'),
                    ),
                  PopupMenuItem(
                    enabled: false,
                    child: Text(
                      'Kept in the library, never written into your files.',
                      style: TextStyle(color: context.tones.dim, fontSize: 12),
                    ),
                  ),
                ],
              ),
          ],
        ),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(child: body),
              if (held)
                Positioned(
                  right: 0,
                  bottom: 8,
                  child: ActionChip(
                    avatar: const Icon(Icons.my_location_rounded, size: 16),
                    label: const Text('Follow'),
                    backgroundColor: context.tones.surface2,
                    onPressed: _resume,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _scroller(Widget child) =>
      NotificationListener<UserScrollNotification>(
        onNotification: (_) {
          _hold();
          return false;
        },
        child: ShaderMask(
          // Lines fade at the top and bottom edges.
          shaderCallback: (r) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0x00FFFFFF),
              Color(0xFFFFFFFF),
              Color(0xFFFFFFFF),
              Color(0x00FFFFFF),
            ],
            stops: [0, 0.07, 0.88, 1],
          ).createShader(r),
          blendMode: BlendMode.dstIn,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 18, bottom: 24),
            child: SizedBox(width: double.infinity, child: child),
          ),
        ),
      );

  Widget _line(int i) {
    final ln = _lines[i];
    final now = i == _cur, past = i < _cur;
    final gap = ln.text.trim().isEmpty;
    return InkWell(
      key: _keys[i],
      borderRadius: BorderRadius.circular(10),
      onTap: () {
        p.seek(Duration(milliseconds: ln.ms));
        _resume();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
        child: AnimatedDefaultTextStyle(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          style: TextStyle(
            fontSize: 22,
            height: 1.25,
            fontWeight: FontWeight.w800,
            color: now
                ? context.tones.text
                : context.tones.text.withValues(alpha: past ? 0.28 : 0.42),
          ),
          child: Text(gap ? '♪' : ln.text),
        ),
      ),
    );
  }

  Widget _empty(
    IconData icon,
    String title, {
    String? detail,
    (String, VoidCallback)? action,
  }) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: context.tones.dim),
          const SizedBox(height: 10),
          Text(
            title,
            style: TextStyle(
              color: context.tones.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (detail != null) ...[
            const SizedBox(height: 6),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.tones.dim, fontSize: 13),
            ),
          ],
          if (action != null) ...[
            const SizedBox(height: 10),
            TextButton(onPressed: action.$2, child: Text(action.$1)),
          ],
        ],
      ),
    ),
  );
}
