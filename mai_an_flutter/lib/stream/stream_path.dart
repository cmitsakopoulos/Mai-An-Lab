/// How the queue names a song streamed from another device (5.0 D2.5):
/// `song:<its id>`, where a song on this phone has its file's path.
const streamPathPrefix = 'song:';

/// The queue path of the song [uid] streamed.
String streamPath(String uid) => '$streamPathPrefix$uid';

/// The song id in a streamed queue path, or null for a file's path.
String? streamedSong(String path) => path.startsWith(streamPathPrefix)
    ? path.substring(streamPathPrefix.length)
    : null;
