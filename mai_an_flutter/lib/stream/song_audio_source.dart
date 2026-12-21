// StreamAudioSource is marked experimental; just_audio is vendored here
// (packages/just_audio), so it can't change under us.
// ignore_for_file: experimental_member_use

import 'dart:async';
import 'dart:io';

import 'package:just_audio/just_audio.dart';

import 'package:mai_an_core/catalogue.dart' show SongStream, StreamPlan;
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
    final (plan, stream) = await streamer.open(uid);
    return _Opened(plan, stream);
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
      return _local(o.plan.localPath!, o.plan.copy!.format, start, end);
    }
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
      contentType: audioMime(s.entry!.ext),
    );
  }
}

Future<StreamAudioResponse> _local(
  String path,
  String format,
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
    contentType: audioMime(format),
  );
}

class _Opened {
  _Opened(this.plan, this.stream);
  final StreamPlan plan;
  final SongStream? stream;
}
