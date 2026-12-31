// StreamAudioSource is marked experimental; just_audio is vendored here
// (packages/just_audio), so it can't change under us.
// ignore_for_file: experimental_member_use

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:just_audio/just_audio.dart';

import 'package:mai_an_core/catalogue.dart'
    show SongStream, StreamFailed, StreamPlan;
import 'stream_path.dart';
import 'streamer.dart';

/// The MIME type the player is told for a format ("flac").
String audioMime(String format) => switch (format.toLowerCase()) {
  'flac' => 'audio/flac',
  'mp3' => 'audio/mpeg',
  'm4a' || 'aac' || 'alac' || 'mp4' => 'audio/mp4',
  'ogg' || 'opus' || 'vorbis' => 'audio/ogg',
  'wav' => 'audio/wav',
  'aiff' || 'aif' => 'audio/aiff',
  _ => 'application/octet-stream',
};

/// The MIME type of a file of [format], whose bytes [read] gives. "aac" is
/// the name of a bare AAC file (ADTS) and of AAC in an M4A, converted copies
/// among them. AVFoundation goes by the type and can't open the first as
/// audio/mp4, so on iPhone the first bytes say which it is. They do for
/// FLAC too, which can be in an M4A. Android finds out by itself.
Future<String> _typeOf(
  String format,
  Stream<List<int>> Function(int start, int end) read,
) async {
  final type = audioMime(format);
  final flac = format.toLowerCase() == 'flac';
  if (!flac && format.toLowerCase() != 'aac' ||
      defaultTargetPlatform != TargetPlatform.iOS) {
    return type;
  }
  if (flac) {
    final head = [await for (final part in read(0, 8)) ...part];
    return _isMp4(head) ? 'audio/mp4' : type;
  }
  final head = [await for (final part in read(0, 3)) ...part];
  return _bareAac(head) ? 'audio/aac' : type;
}

/// Whether a file starting with [head] is an MP4: its first box is `ftyp`.
bool _isMp4(List<int> head) => switch (head) {
  [_, _, _, _, 0x66, 0x74, 0x79, 0x70, ...] => true,
  _ => false,
};

/// Whether a file starting with [head] is bare AAC: an ADTS frame (twelve
/// bits set, then a layer of 0, which MP3 never has), or an ID3 tag before
/// one. An M4A starts with the size of its first box.
bool _bareAac(List<int> head) => switch (head) {
  [0xff, final b, ...] => b & 0xf6 == 0xf0,
  [0x49, 0x44, 0x33, ...] => true, // "ID3"
  _ => false,
};

/// A song streamed from another device, for just_audio (5.0 D2.5). The
/// copy is chosen when the player first asks for bytes, so a queue of
/// streamed songs costs nothing until each one plays; it plays as the bytes
/// arrive and can seek ahead (the part asked for is fetched first). The
/// phone's own file, when it turns out to have one, is read from disk.
class SongAudioSource extends StreamAudioSource {
  SongAudioSource(this.streamer, this.uid, {super.tag});

  final SongStreamer streamer;
  final String uid;
  Future<_Opened>? _opened;

  Future<_Opened> _open() async {
    final (plan, s) = await streamer.open(uid);
    if (s == null) {
      final file = File(plan.localPath!);
      return _Opened(plan, s, await _typeOf(plan.copy!.format, file.openRead));
    }
    try {
      return _Opened(plan, s, await _typeOf(s.entry!.ext, s.read));
    } catch (e) {
      // In plain words: the error can name an address or a file, and the
      // journal goes to the computer. Words that don't quote the error, such
      // as those on a weak link, go as they are.
      final plain =
          e is StreamFailed &&
          (e.cause == null || !e.message.contains('${e.cause}'));
      streamer.readFailed(
        plan.key,
        plain
            ? e
            : const StreamFailed('The start of the song couldn\'t be read'),
      );
      rethrow;
    }
  }

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final Future<_Opened> f = _opened ??= _open();
    final _Opened o;
    try {
      o = await f;
    } catch (_) {
      _opened = null; // the next request tries again
      rethrow;
    }
    final s = o.stream;
    if (s == null) {
      // The phone's own file.
      return _local(o.plan.localPath!, o.type, start, end);
    }
    return _streamed(streamer, o, start, end);
  }
}

/// A song of this phone's own, [path], that plays from the better file
/// another device holds when that is to be had at once
/// ([SongStreamer.openOriginal]), else from disk. Which one is settled when
/// the player first asks for bytes, and stays: the two can't be mixed.
class OriginalFirstSource extends StreamAudioSource implements OwnFileBehind {
  OriginalFirstSource(this.streamer, this.path, {super.tag});

  final SongStreamer streamer;
  final String path;
  Future<_Opened?>? _opened;
  bool _other = false;

  /// The files that can be a small copy of something better. The others play
  /// from disk as ever.
  static bool suits(String path) => _small.hasMatch(path);
  static final _small = RegExp(r'\.(m4a|opus|ogg)$', caseSensitive: false);

  @override
  bool get playsOther => _other;

  @override
  void useOwn() {
    _other = false;
    _opened = Future.value();
    streamer.endOriginal(path);
  }

  Future<_Opened?> _open() async {
    final o = await streamer.openOriginal(path);
    if (o == null) return null;
    final (plan, s) = o;
    try {
      final opened = _Opened(plan, s, await _typeOf(s.entry!.ext, s.read));
      _other = true;
      return opened;
    } catch (e) {
      streamer.endOriginal(path);
      streamer.release(plan.key);
      return null;
    }
  }

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final o = await (_opened ??= _open());
    if (o == null) {
      return _local(
        path,
        await _typeOf(path.split('.').last, File(path).openRead),
        start,
        end,
      );
    }
    return _streamed(streamer, o, start, end);
  }
}

/// The part from [start] to [end] of the stream [o].
StreamAudioResponse _streamed(
  SongStreamer streamer,
  _Opened o,
  int? start,
  int? end,
) {
  final s = o.stream!;
  streamer.nowPlaying(o.plan.key);
  final from = start ?? 0;
  final to = end ?? s.total;
  return StreamAudioResponse(
    sourceLength: s.total,
    contentLength: to - from,
    offset: from,
    stream: s
        .read(from, to)
        .transform(
          StreamTransformer<List<int>, List<int>>.fromHandlers(
            handleError: (e, st, sink) {
              streamer.readFailed(o.plan.key, e);
              sink.addError(e, st);
            },
          ),
        ),
    contentType: o.type,
  );
}

Future<StreamAudioResponse> _local(
  String path,
  String type,
  int? start,
  int? end,
) async {
  final f = File(path);
  final total = await f.length();
  final from = start ?? 0, to = end ?? total;
  return StreamAudioResponse(
    sourceLength: total,
    contentLength: to - from,
    offset: from,
    stream: f.openRead(from, to),
    contentType: type,
  );
}

class _Opened {
  _Opened(this.plan, this.stream, this.type);
  final StreamPlan plan;
  final SongStream? stream;

  /// What the player is told it is.
  final String type;
}
