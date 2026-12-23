import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../core/haptics.dart';
import '../../ui/tokens.dart';
import '../playback_backend.dart';
import '../player_controller.dart';
import '../queue_entry.dart';
import 'player_controls.dart';
import 'player_transport.dart';

/// Going through the queue without playing it yet: which song a held
/// play/pause button has got to. Nothing plays until the finger lets go.
class QueueLever extends ChangeNotifier {
  QueueLever(this.player);

  final PlayerController player;

  /// How far the finger has pushed the button sideways.
  final push = ValueNotifier(0.0);

  /// Past [_steps] it moves a song; back under [_rests] it is ready again.
  static const _steps = 22.0, _rests = 12.0;

  /// This far up, letting go changes nothing.
  static const _away = 56.0;

  /// The songs in the order they play, as they were when the hold began.
  List<QueueEntry> _songs = const [];
  int _from = 0;
  bool _wraps = false, _more = false;

  bool _held = false, _pushed = false, _leaving = false;
  int _by = 0, _run = 0;
  Timer? _again;

  bool get held => _held;

  /// Songs ahead of the playing one, or behind it when negative.
  int get by => _leaving ? 0 : _by;

  /// The finger is far enough up to change nothing.
  bool get leaving => _leaving;

  /// The song it stands on; null on the playing one, and past the end of the
  /// queue, where Auto-Play picks.
  QueueEntry? get song => by == 0 ? null : _at(by);

  QueueEntry? _at(int by) {
    if (_songs.isEmpty) return null;
    final i = _from + by;
    if (_wraps) return _songs[i % _songs.length];
    return i >= 0 && i < _songs.length ? _songs[i] : null;
  }

  bool canGo(int way) {
    final to = _by + way;
    if (_songs.isEmpty) return to.abs() <= 1; // the output's own queue
    if (_wraps) return to.abs() < _songs.length;
    return _at(to) != null || (_more && _from + to == _songs.length);
  }

  void start() {
    final transport = PlayerTransport(player);
    final rows = player.queue.entries;
    final here = transport.currentIndex;
    final order = player.shuffleIndices;
    final shuffled =
        transport.remote == null &&
        player.queue.shuffle &&
        order.length == rows.length;
    final from = here == null || here < 0 || here >= rows.length
        ? -1
        : shuffled
        ? order.indexOf(here)
        : here;
    _songs = from < 0
        ? const []
        : shuffled
        ? [for (final i in order) rows[i]]
        : List.of(rows);
    _from = from;
    _wraps =
        transport.remote == null &&
        player.repeat == Repeat.all &&
        _songs.length > 1;
    _more = transport.remote == null && player.continuesAtEnd;
    _held = true;
    _pushed = _leaving = false;
    _by = _run = 0;
    Haptics.current?.trigger('select');
    notifyListeners();
  }

  void move(Offset from) {
    if (!_held) return;
    final leaving = from.dy < -_away;
    if (leaving != _leaving) {
      _leaving = leaving;
      _rest();
      if (!leaving) _by = 0;
      notifyListeners();
    }
    push.value = leaving ? 0 : from.dx;
    if (leaving) return;
    final x = from.dx;
    if (_pushed && x.abs() < _rests) _rest();
    if (!_pushed && x.abs() >= _steps) {
      _pushed = true;
      _run = 0;
      _step(x < 0 ? -1 : 1);
    }
  }

  void _step(int way) {
    if (!canGo(way)) return;
    _by += way;
    Haptics.current?.trigger('select');
    notifyListeners();
    // A moment to see the first one, then quicker and quicker.
    final wait = _run == 0 ? 480 : (340 - 30 * _run).clamp(120, 340);
    _run++;
    _again = Timer(Duration(milliseconds: wait), () => _step(way));
  }

  void _rest() {
    _again?.cancel();
    _pushed = false;
  }

  /// Lets go. Plays the song it stands on, if that is another one.
  Future<void> end() async {
    if (!_held) return;
    _rest();
    push.value = 0;
    final by = this.by, song = this.song;
    if (by != 0) {
      final transport = PlayerTransport(player);
      final at = song == null ? null : player.queue.indexOfRow(song);
      if (song == null) {
        by > 0 ? transport.next() : transport.previous();
      } else if (at != null && at != transport.currentIndex) {
        // The new song stays on show while a computer changes to it.
        final change = player.selectQueueRow(at);
        if (transport.remote != null) {
          _held = false;
          notifyListeners();
          await change;
          if (_held || _gone) return;
        }
      }
    }
    _clear();
  }

  void cancel() {
    if (_held) _clear();
  }

  void _clear() {
    _drop();
    notifyListeners();
  }

  void _drop() {
    _rest();
    _held = _leaving = false;
    _by = 0;
    _songs = const [];
    push.value = 0;
  }

  bool _gone = false;

  @override
  void dispose() {
    _gone = true;
    _drop();
    push.dispose();
    super.dispose();
  }
}

/// Play and pause. Held, or pushed sideways, it goes through the queue
/// ([QueueLever]): Previous and Next show beside it while it is touched.
class LeverButton extends StatefulWidget {
  const LeverButton({
    super.key,
    required this.lever,
    required this.transport,
    required this.accent,
    required this.color,
  });

  final QueueLever lever;
  final PlayerTransport transport;
  final Color accent, color;

  /// Room for Previous and Next beside the button.
  static const width = 88.0;

  @override
  State<LeverButton> createState() => _LeverButtonState();
}

class _LeverButtonState extends State<LeverButton> {
  static const _holdAfter = Duration(milliseconds: 220);

  bool _touched = false;
  Offset _down = Offset.zero;
  final _since = Stopwatch();

  QueueLever get lever => widget.lever;

  @override
  void dispose() {
    lever._drop(); // the pill went away under the finger
    super.dispose();
  }

  void _touch(bool on) {
    if (mounted) setState(() => _touched = on);
  }

  void _released() {
    // A slow tap is still a tap.
    final tap = lever.by == 0 && !lever.leaving && _since.elapsed < _slowTap;
    lever.end();
    if (tap && !_moved) widget.transport.toggle();
  }

  static const _slowTap = Duration(milliseconds: 450);
  bool _moved = false;

  void _move(Offset at) {
    final from = at - _down;
    if (from.distance > kTouchSlop) _moved = true;
    lever.move(from);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (e) {
      _down = e.position;
      _moved = false;
      _since
        ..reset()
        ..start();
      _touch(true);
    },
    onPointerUp: (_) => _touch(false),
    onPointerCancel: (_) {
      lever.cancel();
      _touch(false);
    },
    child: RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      gestures: {
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(duration: _holdAfter),
              (g) => g
                ..onLongPressStart = ((_) => lever.start())
                ..onLongPressMoveUpdate = ((d) => _move(d.globalPosition))
                ..onLongPressEnd = ((_) => _released()),
            ),
        // Pushed at once, without waiting for the hold.
        HorizontalDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
              HorizontalDragGestureRecognizer
            >(
              HorizontalDragGestureRecognizer.new,
              (g) => g
                ..onStart = ((d) {
                  lever.start();
                  _move(d.globalPosition);
                })
                ..onUpdate = ((d) => _move(d.globalPosition))
                ..onEnd = ((_) => _released()),
            ),
      },
      child: SizedBox(
        width: LeverButton.width,
        child: ListenableBuilder(
          listenable: lever,
          builder: (context, _) => Stack(
            alignment: Alignment.center,
            children: [
              _side(-1, Icons.skip_previous_rounded),
              _side(1, Icons.skip_next_rounded),
              ValueListenableBuilder(
                valueListenable: lever.push,
                builder: (context, x, child) => AnimatedSlide(
                  // Under the finger at once, back softly.
                  duration: x == 0 ? Tokens.motionBase : Duration.zero,
                  curve: Tokens.curveIn,
                  offset: Offset((x / 4).clamp(-7.0, 7.0) / 48, 0),
                  child: child,
                ),
                child: IconButton(
                  icon: PlayPauseIcon(
                    playing: widget.transport.playing,
                    size: 30,
                    color: widget.accent,
                  ),
                  tooltip: widget.transport.playing ? 'Pause' : 'Play',
                  onPressed: widget.transport.toggle,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  /// Previous or Next, coming out from behind the button.
  Widget _side(int way, IconData icon) {
    final shown = _touched || lever.held;
    final going = lever.held && lever.by.sign == way;
    final end = lever.held && !lever.canGo(way);
    return IgnorePointer(
      child: ExcludeSemantics(
        child: AnimatedSlide(
          duration: Tokens.motionBase,
          curve: Tokens.curveIn,
          offset: Offset(way * (shown ? 32 / 20 : .8), 0),
          child: AnimatedOpacity(
            duration: Tokens.motionFast,
            opacity: !shown
                ? 0
                : end
                ? .25
                : 1,
            child: Icon(
              icon,
              size: 20,
              color: going ? widget.accent : widget.color,
            ),
          ),
        ),
      ),
    );
  }
}
