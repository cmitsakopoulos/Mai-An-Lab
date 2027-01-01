import 'link_pace.dart';
import 'song_stream.dart';

/// What a streamed song is doing before and while it plays (5.3).
enum StreamStage {
  /// The link to the device is on its way back.
  linking,

  /// The phone holding it is asleep and was called.
  waking,

  /// The device holding it makes the smaller copy.
  converting,

  /// Its first part is on the way.
  starting,

  /// It plays.
  playing,
}

/// How a streamed song does, in words for the person listening: the same on
/// the phone's player and the Companion's. [words] is null when there is
/// nothing to say: a song that plays well needs no line.
class StreamStatus {
  const StreamStatus({
    required this.stage,
    this.from = '',
    this.waiting = false,
    this.ahead,
    this.until,
    this.whole = false,
    this.behind = false,
    this.original = false,
    this.file,
    this.into,
    this.arrived,
  });

  /// The status of [s] playing at [position] (seconds). [waiting]: the
  /// player stands still for more of it.
  factory StreamStatus.playing(
    SongStream s, {
    required double position,
    required bool original,
    String? file,
    bool waiting = false,
  }) {
    final by = s.from, need = s.kbps;
    final pace = by == null ? null : LinkPace.of(by.device);
    final gives = pace?.kbps;
    return StreamStatus(
      stage: StreamStage.playing,
      from: by?.name ?? '',
      waiting: waiting,
      ahead: s.readyAhead(position),
      until: s.readyFraction(position),
      whole: s.done,
      behind:
          (pace?.weak ?? false) ||
          (gives != null && need != null && gives < need),
      original: original,
      file: file,
    );
  }

  final StreamStage stage;

  /// The device it comes from.
  final String from;

  /// The player stands still, for want of more of the song.
  final bool waiting;

  /// Seconds of it here from where it plays.
  final double? ahead;

  /// How far it is here from where it plays, as a fraction of the song:
  /// the seek bar's lighter part.
  final double? until;

  /// All of it is here.
  final bool whole;

  /// The link gives less than the song takes.
  final bool behind;

  /// It streams as the original.
  final bool original;

  /// What the original is, "FLAC 24/96": also while a copy of it plays.
  final String? file;

  /// What the smaller copy is, "Opus 192", while it is made and sent.
  final String? into;

  /// How much of the first part came, as a fraction, while it is on the way
  /// ([StreamStage.starting]). Null: not known.
  final double? arrived;

  /// The first part is on the way, [got] of [of] bytes here: a copy that
  /// was being made is made by then.
  StreamStatus arriving(int got, int of) => StreamStatus(
    stage: StreamStage.starting,
    from: from,
    original: original,
    file: file,
    into: into,
    arrived: of <= 0 ? null : (got / of).clamp(0.0, 1.0),
  );

  /// With this much ahead a slow link isn't worth a word.
  static const enough = 20.0;

  bool get _weak => behind && !whole && (ahead ?? enough) < enough;

  /// Whether there is trouble, not only a wait.
  bool get trouble =>
      stage == StreamStage.playing && (_weak || (waiting && !whole));

  /// Whether a smaller copy would help: offered beside [words].
  bool get easier => original && trouble && behind;

  String? get words {
    final by = from.isEmpty ? 'the other device' : from;
    return switch (stage) {
      StreamStage.linking => 'Reconnecting to $by…',
      StreamStage.waking => 'Waking $by…',
      StreamStage.converting => 'Making the ${into ?? 'smaller'} copy on $by…',
      StreamStage.starting => 'Getting the song from $by…',
      StreamStage.playing when whole => null,
      StreamStage.playing when waiting =>
        behind
            ? 'Weak connection: waiting for more of the song'
            : 'Waiting for more of the song from $by',
      StreamStage.playing when _weak =>
        'Weak connection: ${ahead!.floor()} s ready',
      StreamStage.playing => null,
    };
  }

  /// [toJson] as another device sent it: the fields known, of the right
  /// kind. Null when it isn't one. Not [arrived]: it is old when it comes.
  static Map<String, Object?>? read(Object? v) {
    if (v is! Map || !StreamStage.values.any((s) => s.name == v['stage'])) {
      return null;
    }
    final words = v['words'], until = v['until'], file = v['file'];
    final into = v['into'];
    return {
      'stage': v['stage'],
      if (words is String && words.isNotEmpty)
        'words': words.length > 200 ? words.substring(0, 200) : words,
      if (v['trouble'] == true) 'trouble': true,
      if (v['easier'] == true) 'easier': true,
      if (until is num && until.isFinite) 'until': until.clamp(0, 1),
      if (file is String && file.isNotEmpty && file.length <= 40) 'file': file,
      if (into is String && into.isNotEmpty && into.length <= 40) 'into': into,
    };
  }

  Map<String, Object?> toJson() => {
    'stage': stage.name,
    'words': ?words,
    if (trouble) 'trouble': true,
    if (easier) 'easier': true,
    'until': ?until,
    'file': ?file,
    'into': ?into,
    'arrived': ?arrived,
  };
}
