/// How the queue names a song streamed from another device (5.0 D2.5):
/// `song:<its id>`, where a song on this phone has its file's path.
const streamPathPrefix = 'song:';

/// The queue path of the song [uid] streamed.
String streamPath(String uid) => '$streamPathPrefix$uid';

/// The song id in a streamed queue path, or null for a file's path.
String? streamedSong(String path) => path.startsWith(streamPathPrefix)
    ? path.substring(streamPathPrefix.length)
    : null;

/// A queue row's source that may play another device's file in place of this
/// phone's own ([SongStreamer.playOriginals]).
abstract interface class OwnFileBehind {
  /// Whether the other device's file is what plays.
  bool get playsOther;

  /// From now on this phone's own file, for a stream that broke off. The
  /// player has to load the source again.
  void useOwn();
}
