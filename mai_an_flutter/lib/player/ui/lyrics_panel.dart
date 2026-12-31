import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show LyricLine, LyricsLookupError, SongLyrics, lyricIndexAt;

import '../../core/screen_awake.dart';
import '../../ui/anchored_menu.dart';
import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../player_controller.dart';
import '../song_clock.dart';
import 'lyrics_line.dart';
import 'player_transport.dart';

/// Lyrics (5.1): the words of the song playing, in place of the artwork on
/// Now playing. Kept in the library (`song_lyrics`), never in the files;
/// looked up when first opened, by the Companion when one is linked.
/// Timed ones follow the song, on this phone or on the computer it plays on:
/// the line being sung slides to the middle, beside the [LyricMarker], and a
/// tap on a line plays from there.
class LyricsPanel extends StatefulWidget {
  const LyricsPanel({
    super.key,
    required this.player,
    required this.accent,
    this.seeking,
  });

  final PlayerController player;
  final Color accent;

  /// The time under a finger on the seek bar: the words go along with it.
  final ValueListenable<Duration?>? seeking;

  /// The listener's choice, off until made: the screen stays on while timed
  /// lyrics are open and the song plays.
  static const keepOnPref = 'lyrics_keep_screen_on';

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
  final _moment = ValueNotifier(const LyricMoment());
  late final SongClock _clock;

  /// A line starts to light this long before it is sung, so it is lit when
  /// the voice comes in rather than catching up with it.
  static const _lead = 180;

  /// A rest at the start long enough to show as one.
  static const _intro = 4000;

  /// The longest a change of line takes.
  static const _move = 350;

  /// Until when scrolling by hand holds the follow off.
  DateTime _heldUntil = DateTime(0);
  Timer? _unhold;

  @override
  void initState() {
    super.initState();
    _clock = SongClock(p, next: _next, onTime: _onTime);
    _playback.addListener(_keepOn);
    widget.seeking?.addListener(_seek);
    _load();
  }

  @override
  void dispose() {
    ScreenAwake.keep(false);
    _playback.removeListener(_keepOn);
    widget.seeking?.removeListener(_seek);
    _clock.dispose();
    _unhold?.cancel();
    _moment.dispose();
    super.dispose();
  }

  void _onTime(Duration now) {
    if (!mounted) return;
    if (PlayerTransport(p).songPath != _path) {
      _load();
      return;
    }
    if (widget.seeking?.value == null) _show(now);
  }

  void _seek() {
    final to = widget.seeking?.value;
    if (to == null) return _clock.replan();
    if (_held) {
      // Looking for a place with the seek bar instead.
      _unhold?.cancel();
      setState(() => _heldUntil = DateTime(0));
    }
    _show(to);
  }

  late final _playback = Listenable.merge([p, p.onScreen, ?p.computer]);

  /// Under another page or sheet there is nothing to keep up with.
  bool _seen = true;

  void _keepOn() => ScreenAwake.keep(
    _seen &&
        _lines.isNotEmpty &&
        p.onScreen.value &&
        p.prefs.getBool(LyricsPanel.keepOnPref) &&
        PlayerTransport(p).playing,
  );

  void _toggleKeepOn() {
    const key = LyricsPanel.keepOnPref;
    unawaited(p.prefs.set(key, !p.prefs.getBool(key)));
    _keepOn();
  }

  Future<void> _load({bool force = false}) async {
    final path = PlayerTransport(p).songPath, ask = p.lyricsOf, n = ++_ask;
    setState(() {
      _path = path;
      _error = null;
      _loading = path.isNotEmpty && ask != null;
      if (!force) {
        // A hand on the last song's words says nothing about these.
        _unhold?.cancel();
        _heldUntil = DateTime(0);
        _take(null);
      }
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
      if (got != null || !force) _take(got);
    });
    if (force && err == null) {
      p.say(
        got != null && got.found
            ? 'Lyrics looked up again'
            : 'LRCLIB has none for this song',
      );
    }
    _settle();
  }

  /// New words, or a new width for them, are laid out next: go to the current
  /// line without a glide, and wait for the line after it. The player may have
  /// named that line before there was a place to scroll to, so go there also
  /// when it is no news.
  void _settle() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    _clock.replan();
    if (_lines.isNotEmpty) _follow(true);
  });

  double? _width;

  /// Another width wraps the lines anew: the current one is elsewhere.
  void _laidOut(double width) {
    if (_width != null && _width != width) _settle();
    _width = width;
  }

  void _take(SongLyrics? l) {
    _l = l;
    final all = l?.lines ?? const <LyricLine>[];
    _lines = [
      // The rest before the first line counts down like any other.
      if (all.isNotEmpty && all.first.text.isNotEmpty && all.first.ms >= _intro)
        const LyricLine(0, ''),
      for (final (i, line) in all.indexed)
        // Files often mark one rest several times over.
        if (line.text.isNotEmpty || i == 0 || all[i - 1].text.isNotEmpty) line,
    ];
    _keys = [for (final _ in _lines) GlobalKey()];
    _moment.value = const LyricMoment();
  }

  /// When what [now] shows changes next: a line, a word, or a step of a rest.
  Duration? _next(Duration now) {
    if (_lines.isEmpty) return null;
    final at = now.inMilliseconds + _lead;
    final i = lyricIndexAt(_lines, at);
    var to = i + 1 < _lines.length ? _lines[i + 1].ms : null;
    if (i >= 0) {
      final line = _lines[i];
      for (final w in line.words) {
        if (w.ms > at) {
          if (to == null || w.ms < to) to = w.ms;
          break;
        }
      }
      if (line.text.isEmpty && to != null) {
        final step = _gapStep(line.ms, to);
        to = line.ms + ((at - line.ms) ~/ step + 1) * step;
      }
    }
    return to == null ? null : Duration(milliseconds: to - _lead);
  }

  /// How long one step of the dots takes in a rest from [from] to [to].
  static int _gapStep(int from, int to) =>
      ((to - from) / LyricGapDots.steps).ceil().clamp(150, 1 << 31);

  void _show(Duration now) {
    if (_lines.isEmpty) return;
    final at = now.inMilliseconds + _lead;
    final was = _moment.value;
    final i = lyricIndexAt(_lines, at);
    final line = i < 0 ? null : _lines[i];
    final end = i + 1 < _lines.length ? _lines[i + 1].ms : null;
    final moved = i != was.line;
    final jump = moved && (was.line == -2 || (i - was.line).abs() > 3);
    // Quick lines settle quicker, so the movement never falls behind.
    final move = MediaQuery.disableAnimationsOf(context) || jump
        ? 0
        : end == null
        ? _move
        : ((end - (line?.ms ?? 0)) * .6).round().clamp(120, _move);
    _moment.value = LyricMoment(
      line: i,
      word: line == null ? 0 : line.words.where((w) => w.ms <= at).length,
      gap: line == null || line.text.isNotEmpty || end == null
          ? 0
          : (at - line.ms) ~/ _gapStep(line.ms, end),
      move: moved ? Duration(milliseconds: move) : was.move,
      reading: _held,
    );
    if (moved) _follow(jump);
  }

  bool get _held => DateTime.now().isBefore(_heldUntil);

  void _follow(bool jump) {
    final at = _moment.value;
    if (_held || at.line >= _keys.length) return;
    final ctx = _keys[at.line < 0 ? 0 : at.line].currentContext;
    if (ctx == null) return;
    final time = jump || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : at.move > Duration.zero
        ? at.move
        : const Duration(milliseconds: _move);
    // Follow only inside the lyrics. A new line must not yank the outer
    // player away from the controls while the user is seeking.
    final position = Scrollable.of(ctx).position;
    if (at.line < 0) {
      // Before the first line: it waits just below the middle.
      position.moveTo(0, duration: time, curve: Tokens.curveIn);
      return;
    }
    position.ensureVisible(
      ctx.findRenderObject()!,
      // The middle of the line on the middle of the view, one row or more.
      alignment: .5,
      duration: time,
      // The same movement as the lines themselves.
      curve: Tokens.curveIn,
    );
  }

  void _hold() {
    _heldUntil = DateTime.now().add(const Duration(seconds: 5));
    _unhold?.cancel();
    _unhold = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      setState(() {});
      _clock.replan();
      _follow(false);
    });
    setState(() {});
    _clock.replan();
  }

  void _resume() {
    _unhold?.cancel();
    setState(() => _heldUntil = DateTime(0));
    _clock.replan();
    _follow(false);
  }

  List<AnchoredMenuItem<String>> _options() {
    final l = _l;
    return [
      const AnchoredMenuItem(
        value: 'again',
        label: 'Look up again',
        leading: Icon(Icons.refresh_rounded, size: 20),
      ),
      if (p.setLyrics != null && l != null)
        AnchoredMenuItem(
          value: 'edit',
          label: l.found ? 'Edit lyrics…' : 'Add lyrics…',
          subtitle: 'Kept in the library, never written into your files',
          leading: const Icon(Icons.edit_rounded, size: 20),
        ),
      if (_lines.isNotEmpty)
        AnchoredMenuItem(
          value: 'awake',
          label: 'Keep the screen on',
          leading: const Icon(Icons.light_mode_outlined, size: 20),
          checked: p.prefs.getBool(LyricsPanel.keepOnPref),
          dividerBefore: true,
        ),
    ];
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
        _take(l);
      });
      _settle();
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
    _clock.active = _seen = ModalRoute.isCurrentOf(context) ?? true;
    _keepOn();
    final l = _l;
    Widget body;
    if (_path.isEmpty) {
      body = _empty(Icons.lyrics_outlined, 'Nothing playing');
    } else if (_loading && l == null) {
      // Kept words are here within a few frames: only a real lookup says so.
      body = TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 450),
        curve: const Interval(.65, 1),
        builder: (context, shown, child) =>
            Opacity(opacity: shown, child: child),
        child: Center(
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
            for (final (i, line) in _lines.indexed)
              LyricLineView(
                key: _keys[i],
                line: line,
                index: i,
                moment: _moment,
                last: i == _lines.length - 1,
                onTap: () {
                  PlayerTransport(p).seek(Duration(milliseconds: line.ms));
                  _resume();
                },
              ),
          ],
        ),
      );
    }

    final held = _lines.isNotEmpty && _held;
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
              AnchoredMenuButton<String>(
                style: IconButton.styleFrom(overlayColor: Colors.transparent),
                // In line with the song's own.
                icon: Transform.translate(
                  offset: const Offset(21, 0),
                  child: const Icon(Icons.more_vert_rounded),
                ),
                tooltip: 'Lyrics options',
                alignRight: true,
                items: _options,
                onSelected: (v) => switch (v) {
                  'again' => _load(force: true),
                  'edit' => _edit(),
                  'awake' => _toggleKeepOn(),
                  _ => null,
                },
              ),
          ],
        ),
        Expanded(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(child: body),
              if (_lines.isNotEmpty)
                Positioned(
                  // In the page's margin: the words keep their full width.
                  left: -LyricMarker.radius - 4,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: LyricMarker(moment: _moment, color: widget.accent),
                  ),
                ),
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
          child: LayoutBuilder(
            builder: (context, box) {
              _laidOut(box.maxWidth);
              return SingleChildScrollView(
                padding: _lines.isEmpty
                    ? const EdgeInsets.only(top: 18, bottom: 24)
                    // Timed: the first and last line reach the middle too.
                    : EdgeInsets.symmetric(vertical: box.maxHeight / 2),
                child: SizedBox(width: double.infinity, child: child),
              );
            },
          ),
        ),
      );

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
