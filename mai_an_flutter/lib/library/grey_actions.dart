import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show CopyChoice, FormatProfile, StreamFailed, keptBytes;

import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../player/queue_entry.dart';
import '../stream/stream_path.dart';
import '../sync/sync_manager.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'track_menu.dart';
import '../ui/choice_menu.dart';

/// Songs this phone lacks (4.5): what a tap on a grey row offers, and
/// Keep on this phone (5.3 H4), which marks them and lets the fill bring
/// them. The sheet says where the song is and what it will weigh here, in the
/// quality this phone keeps its songs in ([bytesHere]).

/// "480 MB", "1.2 GB" or "12 kB".
String sizeLabel(int bytes) => bytes >= 1 << 40
    ? '${(bytes / (1 << 40)).toStringAsFixed(1)} TB'
    : bytes >= 1 << 30
    ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
    : bytes >= 1 << 20
    ? '${(bytes / (1 << 20)).toStringAsFixed(bytes >= 100 << 20 ? 0 : 1)} MB'
    : '${(bytes / 1024).toStringAsFixed(0)} kB';

/// "12 songs, 480 MB" as this phone would keep them in [format] (the size
/// left out when the catalogue has none).
String songsLabel(
  Iterable<Track> songs, [
  FormatProfile format = FormatProfile.original,
]) {
  final bytes = bytesHere(songs, format), n = songs.length;
  return '$n song${n == 1 ? '' : 's'}${bytes > 0 ? ', ${sizeLabel(bytes)}' : ''}';
}

/// About how much [songs] take on this phone, kept in [format].
int bytesHere(Iterable<Track> songs, FormatProfile format) => songs.fold(
  0,
  (sum, t) =>
      sum +
      keptBytes({
        'codec': t.format,
        'bitrate': t.bitrate,
        'sample_rate': t.sampleRate,
        'bit_depth': t.bitDepth,
        'size': t.size,
        'duration': t.duration > 0 ? t.duration : null,
      }, format),
);

/// Why a grey song can't be kept here now, in words for the person; null
/// when it can (a connected computer holds it).
String? cannotGet(Track t) {
  if (t.canGet) return null;
  final place = t.place ?? '';
  if (place == 'Nowhere') {
    return 'No device has a file of this song, so there is nothing to keep.';
  }
  if (place.endsWith('(not connected)')) {
    return 'It is on a drive that is not connected. Connect it to the computer, '
        'then keep it here.';
  }
  return 'Only another phone has it, and this phone gets songs from a computer.';
}

/// When a song kept now comes, for the Keep row and the snack. A cable alone
/// carries nothing on an iPhone: Personal Hotspot does.
String keepWhenLabel(KeepWhen w) => switch (w) {
  KeepWhen.now => 'Comes now',
  KeepWhen.freePath =>
    'Comes on Wi-Fi or '
        '${defaultTargetPlatform == TargetPlatform.iOS ? 'your Personal Hotspot' : 'the cable'}, '
        'streams until then',
  KeepWhen.inReach => 'Comes when the computer is in reach',
};

/// Keep [songs] (grey rows) on this phone (5.3 H4): marks those a
/// connected computer holds and starts the fill. Those that can't come are
/// left out and said so. [say] shows the outcome; with [quiet] only what the
/// screen doesn't show already: that they don't come now, or not all of them.
Future<void> keepGrey(
  CompanionSyncManager? sync,
  List<Track> songs, {
  required void Function(String) say,
  bool quiet = false,
}) async {
  final missing = [
    for (final t in songs)
      if (!t.onPhone) t,
  ];
  if (missing.isEmpty) return;
  if (sync == null) {
    say('Pair with your computer to keep songs on this phone.');
    return;
  }
  final can = [
    for (final t in missing)
      if (t.canGet && t.songUid != null) t,
  ];
  if (can.isEmpty) {
    say(
      missing.length == 1
          ? (cannotGet(missing.single) ?? 'It can not be kept here now.')
          : 'None of these are on a computer that is connected.',
    );
    return;
  }
  final when = await sync.keepSongs([for (final t in can) t.songUid!]);
  final left = missing.length - can.length;
  if (quiet && when == KeepWhen.now && left == 0) return;
  final what = can.length == 1
      ? "'${can.single.title}'"
      : songsLabel(can, sync.keepHere.format);
  say(
    'Keeping $what on this phone · ${keepWhenLabel(when)}'
    '${left > 0 ? ' · $left can not come now' : ''}',
  );
}

/// Plays the grey song [t] from the device that has it (5.0 D2.5), now or
/// next ([next]). Says why when it can't: streaming off, mobile data on
/// Wi-Fi only, no device that has it reachable. Stream songs alone
/// decides whether it streams on mobile data (5.3): no second question.
Future<void> streamGrey(
  CompanionSyncManager? sync,
  PlayerController? player,
  Track t, {
  bool next = false,
  required void Function(String) say,
}) async {
  final uid = t.songUid;
  if (player == null || uid == null || uid.isEmpty) {
    say('Pair with your computer to play songs this phone hasn\'t got.');
    return;
  }
  // The Mac resolves the song itself. Only a request for playback on the
  // phone needs a streaming plan and data-cost approval here.
  if ((next || player.computer?.active != true) &&
      !await allowGreyStream(sync, uid, t.title, say: say)) {
    return;
  }
  final remote = player.computer;
  if (remote != null && remote.active && !(next && remote.mirrors)) {
    final row = QueueEntry.fromTrack(t).withTags({'path': streamPath(uid)});
    if (next) {
      remote.queueNextOnPhone(row);
      say('Plays next when playback returns to this phone');
    } else if (!await remote.select([row], 0)) {
      return streamGrey(sync, player, t, say: say);
    }
    return;
  }
  player.playStreamed(t, next: next);
  if (next) say('Plays next');
}

/// Check whether this phone may load a missing song before starting its
/// stream, including when bringing playback back from a Companion. The
/// Stream songs setting decides (5.3): Always streams on mobile data and
/// over the relay without asking; Wi-Fi only refuses on mobile data.
Future<bool> allowGreyStream(
  CompanionSyncManager? sync,
  String uid,
  String title, {
  required void Function(String) say,
}) async {
  final streamer = sync?.streamer;
  if (sync == null || streamer == null) {
    say('Pair with your computer to play songs this phone hasn\'t got.');
    return false;
  }
  try {
    await streamer.prepare(uid);
    return true;
  } on StreamFailed catch (e) {
    say(e.message);
    return false;
  }
}

/// The song of a queue row: a streamed row names it, a row of this
/// phone's file is looked up.
Future<String?> songOfRow(LibraryRepository? repo, String path) async =>
    streamedSong(path) ?? await repo?.songUidAt(path);

/// Plays the row now playing from the copy [c] chosen in Now playing's
/// quality menu (5.0 D2.7), this play only: the row's own file from disk,
/// any other copy through the streamer's pin (another device's as the
/// Stream songs setting allows). The row stays the same row, so its art,
/// its place in the queue and what the computer shows don't change; only
/// the sound's source does, from the same place. [uid] is the row's song.
Future<void> playCopy(
  CompanionSyncManager? sync,
  PlayerController player,
  String uid,
  CopyChoice c, {
  required void Function(String) say,
}) async {
  if (c.copy.here && c.copy.path == player.currentPath) {
    sync?.streamer?.unpin();
    player.playCurrentFrom(null);
    return;
  }
  final streamer = sync?.streamer;
  if (sync == null || streamer == null) {
    say('Pair with your computer to stream songs.');
    return;
  }
  streamer.pin(uid, c.copy);
  try {
    await streamer.prepare(uid);
  } on StreamFailed catch (e) {
    streamer.unpin();
    say(e.message);
    return;
  }
  player.playCurrentFrom(uid);
  if (!c.copy.here) say('Playing ${c.title} from ${c.copy.deviceName}');
}

/// What a tap or long press on a grey row opens: where the song is, Play,
/// Keep on this phone (with what it weighs and [keepWhen], when it comes;
/// Stop keeping when [kept]), Select and (when [delete] is given) Delete
/// from library. Each action runs after the sheet has closed.
Future<void> showGreySheet(
  BuildContext context,
  Track t, {
  required VoidCallback? select,
  VoidCallback? delete,
  bool kept = false,
  VoidCallback? keep,
  String? keepWhen,
  VoidCallback? play,
  String? playsOn,
  VoidCallback? playNext,
  VoidCallback? convert,
  VoidCallback? edit,
}) async {
  final danger = context.status(const Color(0xFFFF4444));
  final why = cannotGet(t);
  final facts = [
    if (t.format.isNotEmpty) t.format.toUpperCase(),
    if (t.size != null && t.size! > 0) sizeLabel(t.size!),
  ].join(' · ');
  final picked = await showFrostedSheet<VoidCallback>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TrackMenuCard(track: t),
            if (convert != null)
              MenuRow(
                icon: Icons.autorenew_rounded,
                title: 'Convert…',
                onTap: () => Navigator.pop(sheet, convert),
              ),
            const SizedBox(height: 6),
            ListTile(
              leading: Icon(Icons.cloud_outlined, color: sheet.tones.dim),
              title: Text(t.place ?? ''),
              subtitle: Text(
                why ?? 'Not on this phone yet.',
                style: TextStyle(color: sheet.tones.dim, fontSize: 12),
              ),
            ),
            if (play != null)
              ListTile(
                leading: Icon(
                  Icons.play_arrow_rounded,
                  color: sheet.palette.accent,
                ),
                title: const Text('Play'),
                subtitle: Text(
                  playsOn == null
                      ? 'Streams it${(t.place ?? '').isEmpty ? '' : ' from ${t.place}'}'
                      : 'Plays on $playsOn',
                  style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                ),
                onTap: () => Navigator.pop(sheet, play),
              ),
            if (playNext != null)
              ListTile(
                leading: Icon(
                  Icons.queue_play_next_rounded,
                  color: sheet.palette.accent,
                ),
                title: Text(
                  playsOn == null ? 'Play next' : 'Play next on this phone',
                ),
                onTap: () => Navigator.pop(sheet, playNext),
              ),
            if (keep != null)
              ListTile(
                leading: Icon(
                  kept ? Icons.push_pin_outlined : Icons.download_rounded,
                  color: sheet.palette.accent,
                ),
                title: Text(
                  kept ? 'Stop keeping on this phone' : 'Keep on this phone',
                ),
                subtitle: Text(
                  kept
                      ? 'Waiting for it · ${keepWhen ?? 'it comes on its own'}'
                      : [if (facts.isNotEmpty) facts, ?keepWhen].join(' · '),
                  style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                ),
                enabled: kept || why == null,
                onTap: kept || why == null
                    ? () => Navigator.pop(sheet, keep)
                    : null,
              ),
            ListTile(
              leading: Icon(
                Icons.checklist_rounded,
                color: sheet.palette.accent,
              ),
              title: const Text('Select…'),
              subtitle: Text(
                'Keep several songs on this phone',
                style: TextStyle(color: sheet.tones.dim, fontSize: 12),
              ),
              enabled: select != null,
              onTap: select == null ? null : () => Navigator.pop(sheet, select),
            ),
            if (edit != null)
              MenuRow(
                icon: Icons.edit_rounded,
                title: 'Edit',
                subtitle: 'Title, artists, album, cover and more',
                onTap: () => Navigator.pop(sheet, edit),
              ),
            if (delete != null)
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: danger),
                title: Text(
                  'Delete from library',
                  style: TextStyle(color: danger),
                ),
                subtitle: Text(
                  'Removes the song on every device',
                  style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                ),
                onTap: () => Navigator.pop(sheet, delete),
              ),
          ],
        ),
      ),
    ),
  );
  picked?.call();
}

/// An artist or a playlist: Edit, and with songs this phone lacks how many,
/// what they weigh, and Keep on this phone. [songs] are the grey rows; each
/// action runs after the sheet has closed.
Future<void> showGreyGroupSheet(
  BuildContext context, {
  required String title,
  required List<Track> songs,
  required VoidCallback? keep,
  VoidCallback? convert,
  VoidCallback? edit,
}) async {
  final can = [
    for (final t in songs)
      if (t.canGet) t,
  ];
  final left = songs.length - can.length;
  final picked = await showFrostedSheet<VoidCallback>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
            ),
            subtitle: songs.isEmpty
                ? null
                : Text(
                    '${songs.length} not on this phone'
                    '${left > 0 ? ' · $left can not come now' : ''}',
                    style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                  ),
          ),
          Divider(height: 1, color: sheet.tones.borderSubtle),
          if (convert != null)
            MenuRow(
              icon: Icons.autorenew_rounded,
              title: 'Convert…',
              onTap: () => Navigator.pop(sheet, convert),
            ),
          if (songs.isNotEmpty)
            ListTile(
              leading: Icon(
                Icons.download_rounded,
                color: sheet.palette.accent,
              ),
              title: Text(
                can.isEmpty
                    ? 'Nothing can come now'
                    : 'Keep ${songsLabel(can)} on this phone',
              ),
              enabled: keep != null && can.isNotEmpty,
              onTap: keep == null || can.isEmpty
                  ? null
                  : () => Navigator.pop(sheet, keep),
            ),
          if (edit != null)
            MenuRow(
              icon: Icons.edit_rounded,
              title: 'Edit',
              subtitle: 'Name, picture, genres and country',
              onTap: () => Navigator.pop(sheet, edit),
            ),
        ],
      ),
    ),
  );
  picked?.call();
}
