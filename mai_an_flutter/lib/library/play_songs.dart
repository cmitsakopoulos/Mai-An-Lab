import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../sync/sync_manager.dart';
import 'grey_actions.dart';

/// Playing the library's songs, wherever they are: a file here from disk, one
/// that only the computer holds streamed. The lists don't tell them apart.

/// Of [songs], those that can play now: the files here, and the streamed ones
/// while there is a way to stream them. [from], the song asked for, stays.
Future<List<Track>> playableNow(
  CompanionSyncManager? sync,
  PlayerController? player,
  List<Track> songs, {
  Track? from,
}) async {
  if (songs.every((t) => t.onPhone)) return songs;
  // On the computer's own player nothing streams.
  final can =
      player?.computer?.active == true ||
      (sync?.streamer != null && await sync!.streamer!.whyNot() == null);
  return [
    for (final t in songs)
      if (t.onPhone || can && t.canGet || identical(t, from)) t,
  ];
}

/// The song asked for last: one that takes a moment to stream doesn't cut off
/// another tapped after it.
int _asked = 0;

/// Plays [t] with [context], the list it was tapped in, as the queue. A song
/// that can't stream now says why and leaves what plays alone.
Future<void> playSong(
  CompanionSyncManager? sync,
  PlayerController player,
  Track t, {
  required List<Track> context,
  required void Function(String) say,
  bool generalView = false,
  String? source,
}) async {
  final mine = ++_asked;
  if (!t.onPhone && player.computer?.active != true) {
    if (!await allowGreyStream(sync, t.songUid ?? '', t.title, say: say)) {
      return;
    }
  }
  final rows = await playableNow(sync, player, context, from: t);
  if (mine != _asked) return;
  await player.playTrack(
    t,
    context: rows,
    generalView: generalView,
    source: source,
  );
}

/// Puts [songs] in the queue: right after what plays ([next]) or after what is
/// queued already. Returns how many went in; says why when none could.
Future<int> queueSongs(
  CompanionSyncManager? sync,
  PlayerController player,
  List<Track> songs, {
  bool next = false,
  required void Function(String) say,
}) async {
  if (songs.length == 1 && !songs.single.onPhone) {
    final t = songs.single;
    if (next) {
      return await streamGrey(sync, player, t, next: true, say: say) ? 1 : 0;
    }
    if (player.computer?.active != true &&
        !await allowGreyStream(sync, t.songUid ?? '', t.title, say: say)) {
      return 0;
    }
  }
  final rows = songs.length == 1
      ? songs
      : await playableNow(sync, player, songs);
  if (next && rows.length == 1) {
    player.queueNext(rows.single);
  } else {
    player.queueLastMany(rows);
  }
  if (rows.length < songs.length) say(leftOut(songs.length - rows.length));
  return rows.length;
}

/// "3 songs can't stream now, so they are left out."
String leftOut(int n) =>
    "$n ${n == 1 ? 'song' : 'songs'} can't stream now, "
    'so ${n == 1 ? 'it is' : 'they are'} left out.';
