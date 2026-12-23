import 'package:audio_service/audio_service.dart';

import 'computer_remote.dart';

/// The iOS system player while the Companion owns playback. The local
/// decoder stays paused and its saved queue is left alone.
class ComputerAudioHandler extends BaseAudioHandler {
  ComputerAudioHandler(this.remote);

  final ComputerRemote remote;

  void bind(SwitchAudioHandler output) {
    final local = output.inner;
    void update() {
      final useRemote = remote.active && !remote.activatingPhone;
      if (useRemote) _publish();
      final target = useRemote ? this : local;
      if (!identical(output.inner, target)) output.inner = target;
    }

    remote.addListener(update);
    // A seek on the computer too.
    remote.time.addListener(update);
    update();
  }

  void _publish() {
    final now = remote.now;
    final title = now?['title']?.toString();
    final playing = now?['playing'] == true && !remote.reconnecting;
    final duration = (now?['dur'] as num?)?.round() ?? 0;
    final position = (now?['pos'] as num?)?.round() ?? 0;
    final item = MediaItem(
      id: 'companion:${now?['i']}:${title ?? ''}',
      title: title ?? remote.on!,
      artist: now?['artist']?.toString(),
      album: now?['album']?.toString(),
      duration: duration > 0 ? Duration(milliseconds: duration) : null,
    );
    final old = mediaItem.value;
    if (old != item ||
        old?.artist != item.artist ||
        old?.album != item.album ||
        old?.duration != item.duration) {
      mediaItem.add(item);
    }
    playbackState.add(
      PlaybackState(
        playing: playing,
        processingState: remote.reconnecting || now?['loading'] == true
            ? AudioProcessingState.buffering
            : AudioProcessingState.ready,
        updatePosition: Duration(milliseconds: position),
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: {if (duration > 0) MediaAction.seek},
      ),
    );
  }

  @override
  Future<void> play() => remote.systemCommand('play');
  @override
  Future<void> pause() => remote.systemCommand('pause');
  @override
  Future<void> skipToNext() => remote.systemCommand('next');
  @override
  Future<void> skipToPrevious() => remote.systemCommand('previous');
  @override
  Future<void> seek(Duration position) =>
      remote.systemCommand('seek', ms: position.inMilliseconds);
}
