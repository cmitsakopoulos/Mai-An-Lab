import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show CopyChoice, StreamFailed, StreamPlan;

import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../player/queue_entry.dart';
import '../stream/stream_path.dart';
import '../sync/sync_manager.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'track_menu.dart';
import '../ui/choice_menu.dart';

/// Songs this phone lacks (4.5): what a tap on a grey row offers, and the
/// download it starts. The sheet says where the song is and what it costs;
/// the Mac says no more than the song's best file, so the size is the one
/// the catalogue knows.

/// "480 MB", "1.2 GB" or "12 kB".
String sizeLabel(int bytes) => bytes >= 1 << 30
    ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
    : bytes >= 1 << 20
    ? '${(bytes / (1 << 20)).toStringAsFixed(bytes >= 100 << 20 ? 0 : 1)} MB'
    : '${(bytes / 1024).toStringAsFixed(0)} kB';

/// "12 songs, 480 MB" (the size left out when the catalogue has none).
String downloadLabel(List<Track> songs) {
  final bytes = _bytes(songs);
  final n = songs.length;
  return '$n song${n == 1 ? '' : 's'}${bytes > 0 ? ', ${sizeLabel(bytes)}' : ''}';
}

int _bytes(List<Track> songs) =>
    [for (final t in songs) t.size ?? 0].fold(0, (a, b) => a + b);

/// Why a grey song can't come, in words for the person; null when it can.
String? cannotGet(Track t) {
  if (t.canGet) return null;
  final place = t.place ?? '';
  if (place == 'Nowhere') {
    return 'No device has a file of this song, so there is nothing to download.';
  }
  if (place.endsWith('(not connected)')) {
    return 'It is on a drive that is not connected. Connect it to the computer, '
        'then download it.';
  }
  return 'Only another phone has it, and a computer can only send what it holds.';
}

/// Ask the Mac for [songs] (grey rows). Those no Mac can send are left out
/// and said so. [say] shows the outcome.
Future<void> downloadGrey(
  CompanionSyncManager? sync,
  List<Track> songs, {
  required void Function(String) say,
  String? what,
}) async {
  final missing = [
    for (final t in songs)
      if (!t.onPhone) t,
  ];
  if (missing.isEmpty) return;
  // Streamed whole already: kept from the cache, nothing fetched (5.0 D2.8).
  final kept =
      await sync?.streamer?.keep([for (final t in missing) ?t.songUid]) ??
      const <String>{};
  final grey = [
    for (final t in missing)
      if (!kept.contains(t.songUid)) t,
  ];
  final keptSays = kept.isEmpty
      ? ''
      : kept.length == 1
      ? 'Kept on this phone from what was streamed'
      : 'Kept ${kept.length} songs on this phone from what was streamed';
  if (grey.isEmpty) {
    say(keptSays);
    return;
  }
  if (keptSays.isNotEmpty) {
    final inner = say;
    say = (s) => inner('$keptSays · $s');
  }
  final can = [
    for (final t in grey)
      if (t.canGet && t.songUid != null) t,
  ];
  if (can.isEmpty) {
    say(
      grey.length == 1
          ? (cannotGet(grey.single) ?? 'It can not be downloaded now.')
          : 'None of these are on a computer that is connected.',
    );
    return;
  }
  if (sync == null) {
    say('Pair with your computer to download songs.');
    return;
  }
  final bytes = _bytes(can);
  final r = await sync.requestSongs(
    [for (final t in can) t.songUid!],
    bytes: bytes > 0 ? bytes : null,
    what: what ?? downloadLabel(can),
  );
  if (r.declined) return;
  final left = grey.length - can.length;
  final tail = left > 0 && r.error == null
      ? ' · $left can not be downloaded now'
      : '';
  say('${r.summary}$tail');
}

/// Plays the grey song [t] from the device that has it (5.0 D2.5), now or
/// next ([next]). Says why when it can't: streaming off, mobile data on
/// Wi-Fi only, no device that has it reachable. Over the remote link on a
/// costly path it says what it costs and asks first.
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
  if (remote != null && remote.active) {
    final row = QueueEntry.fromTrack(t).withTags({'path': streamPath(uid)});
    if (next) {
      remote.queueNextOnPhone(row);
      say('Plays next when playback returns to this phone');
    } else {
      await remote.select([row], 0);
    }
    return;
  }
  player.playStreamed(t, next: next);
  if (next) say('Plays next');
}

/// Check whether this phone may load a missing song before starting its
/// stream, including when bringing playback back from a Companion.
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
    final (:plan, :cached) = await streamer.prepare(uid);
    if (plan.localPath != null || cached) return true;
    return sync.okToMove('Stream $title?', () => plan.copy?.size, go: 'Stream');
  } on StreamFailed catch (e) {
    say(e.message);
    return false;
  }
}

/// The song of a queue row: a streamed row names it, a row of this
/// phone's file is looked up.
Future<String?> songOfRow(LibraryRepository? repo, String path) async =>
    streamedSong(path) ?? await repo?.songUidAt(path);

/// Plays the row at [path] from the copy [c] chosen in Now playing's
/// quality menu (5.0 D2.7), this play only: the phone's own file from
/// disk, another device's streamed (the data-cost question as for any
/// stream). [uid] is the row's song.
Future<void> playCopy(
  CompanionSyncManager? sync,
  PlayerController player,
  String uid,
  CopyChoice c, {
  required void Function(String) say,
}) async {
  if (c.copy.here) {
    sync?.streamer?.unpin();
    player.replaceCurrent(c.copy.path);
    return;
  }
  final streamer = sync?.streamer;
  if (sync == null || streamer == null) {
    say('Pair with your computer to stream songs.');
    return;
  }
  streamer.pin(uid, c.copy);
  final StreamPlan plan;
  final bool cached;
  try {
    (:plan, :cached) = await streamer.prepare(uid);
  } on StreamFailed catch (e) {
    streamer.unpin();
    say(e.message);
    return;
  }
  if (plan.localPath == null && !cached) {
    final ok = await sync.okToMove(
      'Stream ${c.title}?',
      () => plan.copy?.size,
      go: 'Stream',
    );
    if (!ok) {
      streamer.unpin();
      return;
    }
  }
  player.replaceCurrent(streamPath(uid));
  say('Playing ${c.title} from ${c.copy.deviceName}');
}

/// What a tap or long press on a grey row opens: where the song is, what
/// downloading costs, Download, Select and (when [delete] is given) Delete
/// from library. Each action runs after the sheet has closed.
Future<void> showGreySheet(
  BuildContext context,
  Track t, {
  required VoidCallback? download,
  required VoidCallback? select,
  VoidCallback? delete,
  bool kept = false,
  VoidCallback? keep,
  VoidCallback? play,
  String? playsOn,
  VoidCallback? playNext,
  VoidCallback? convert,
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
            ListTile(
              leading: Icon(
                Icons.download_rounded,
                color: sheet.palette.accent,
              ),
              title: const Text('Download'),
              subtitle: facts.isEmpty
                  ? null
                  : Text(
                      facts,
                      style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                    ),
              enabled: download != null && why == null,
              onTap: download == null || why != null
                  ? null
                  : () => Navigator.pop(sheet, download),
            ),
            if (keep != null)
              ListTile(
                leading: Icon(
                  kept ? Icons.push_pin_outlined : Icons.push_pin_rounded,
                  color: sheet.palette.accent,
                ),
                title: Text(
                  kept ? 'Stop keeping on this phone' : 'Keep on this phone',
                ),
                subtitle: Text(
                  kept
                      ? 'It no longer comes on its own'
                      : 'It comes on its own over Wi-Fi when you choose What '
                            'I mark under How your library works',
                  style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                ),
                onTap: () => Navigator.pop(sheet, keep),
              ),
            ListTile(
              leading: Icon(
                Icons.checklist_rounded,
                color: sheet.palette.accent,
              ),
              title: const Text('Select…'),
              subtitle: Text(
                'Download several songs',
                style: TextStyle(color: sheet.tones.dim, fontSize: 12),
              ),
              enabled: select != null,
              onTap: select == null ? null : () => Navigator.pop(sheet, select),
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

/// An album, an artist or a playlist with songs this phone lacks: how many,
/// what downloading them costs, and Download. [songs] are the grey rows;
/// [download] runs after the sheet has closed.
Future<void> showGreyGroupSheet(
  BuildContext context, {
  required String title,
  required List<Track> songs,
  required VoidCallback? download,
  VoidCallback? convert,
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
            subtitle: Text(
              '${songs.length} not on this phone'
              '${left > 0 ? ' · $left can not be downloaded now' : ''}',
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
          ListTile(
            leading: Icon(Icons.download_rounded, color: sheet.palette.accent),
            title: Text(
              can.isEmpty
                  ? 'Nothing to download now'
                  : 'Download ${downloadLabel(can)}',
            ),
            enabled: download != null && can.isNotEmpty,
            onTap: download == null || can.isEmpty
                ? null
                : () => Navigator.pop(sheet, download),
          ),
        ],
      ),
    ),
  );
  picked?.call();
}
