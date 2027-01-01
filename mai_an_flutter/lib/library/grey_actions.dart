import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:maian_native/maian_native.dart';
import 'package:mai_an_core/catalogue.dart'
    show CopyChoice, FormatProfile, StreamFailed, keptBytes;

import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../player/queue_entry.dart';
import '../stream/stream_path.dart';
import '../sync/sync_manager.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import '../ui/choice_menu.dart';
import 'track_menu.dart' show BringHere;

/// Songs this phone lacks (4.5): what a tap on a grey row offers, and
/// Download (5.3 H4), which marks them and lets the fill bring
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

/// The one row of a song's menu about having it on this phone, for a song
/// that is not: Download with what it weighs, Cancel while it is on its way,
/// or greyed with why it can't come. Null for a song that is here, and
/// without a computer to get it from. [download] starts it, in the quality
/// picked in the row's dropdown; without one as every other song.
BringHere? bringHere(
  CompanionSyncManager? sync,
  Track t, {
  required void Function([FormatProfile? as]) download,
}) {
  BringHere row({bool cancels = false, String? line, VoidCallback? run}) =>
      (cancels: cancels, line: line, run: run, quality: null, as: const []);
  final uid = t.songUid;
  if (t.onPhone || sync == null || uid == null) return null;
  final why = t.canGet ? null : _whereNot(t.place ?? 'Nowhere');
  // Every song comes: there is nothing to ask for, or to cancel.
  if (sync.coming.all) {
    return row(line: why ?? 'Comes by itself: this phone keeps every song');
  }
  if (sync.keepHere.isKept(uid)) {
    return row(
      cancels: true,
      line: why ?? 'On its way to this phone',
      run: () => sync.stopComing([uid]),
    );
  }
  if (why != null) return row(line: why);
  final keep = sync.keepHere;
  String? size(FormatProfile f) => switch (bytesHere([t], f)) {
    0 => null,
    final n => sizeLabel(n),
  };
  // An MP3 or AAC comes as it is: nothing to choose. Nor before the first
  // download, which asks for the quality of all of them.
  if (!keep.qualityPicked || !qualityMatters([t])) {
    return row(line: size(keep.format), run: download);
  }
  final now = keep.format;
  return (
    cancels: false,
    line: size(now),
    run: download,
    quality: now == FormatProfile.original ? 'Original' : now.shortLabel,
    as: [
      for (final (f, title, _) in _qualities(now))
        (
          title: title,
          line: [
            if (f != FormatProfile.original && f.shortLabel != title)
              f.shortLabel,
            ?size(f),
          ].join(' · '),
          usual: f == now,
          run: () => download(f),
        ),
    ],
  );
}

/// Where a song is that can't come now, from its [Track.place], in one line.
String _whereNot(String place) {
  if (place == 'Nowhere') return 'No device has a file of it';
  // The drive's name says more than its computer's.
  if (place.endsWith('(not connected)')) return place.split(' · ').last;
  return 'Only ${place.replaceFirst('On ', 'on ')}';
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

/// Download [songs] (grey rows) to this phone (5.3 H4): marks those a
/// connected computer holds and starts the fill. Those that can't come are
/// left out and said so. [say] shows the outcome; with [quiet] only what the
/// screen doesn't show already: that they don't come now, or not all of them.
/// With [ask] the first download asks for the quality ([pickQuality]); with
/// [as] these songs come in that one, and the others as before.
Future<void> keepGrey(
  CompanionSyncManager? sync,
  List<Track> songs, {
  required void Function(String) say,
  bool quiet = false,
  BuildContext? ask,
  FormatProfile? as,
}) async {
  final missing = [
    for (final t in songs)
      if (!t.onPhone) t,
  ];
  if (missing.isEmpty) return;
  if (sync == null) {
    say('Pair with your computer to download songs from it.');
    return;
  }
  final can = [
    for (final t in missing)
      if (t.canGet && t.songUid != null) t,
  ];
  if (can.isEmpty) {
    say(
      missing.length == 1
          ? (cannotGet(missing.single) ?? 'It can not be downloaded now.')
          : 'None of these are on a computer that is connected.',
    );
    return;
  }
  if (as == null &&
      ask != null &&
      ask.mounted &&
      !sync.keepHere.qualityPicked &&
      qualityMatters(can) &&
      !await pickQuality(ask, sync, can)) {
    return;
  }
  final when = await sync.keepSongs([for (final t in can) t.songUid!], as: as);
  final left = missing.length - can.length;
  if (quiet && when == KeepWhen.now && left == 0) return;
  final what = can.length == 1
      ? "'${can.single.title}'"
      : songsLabel(can, as ?? sync.keepHere.format);
  say(
    'Downloading $what · ${keepWhenLabel(when)}'
    '${left > 0 ? ' · $left can not come now' : ''}',
  );
}

/// The room left on this phone, in bytes; null when it doesn't say.
@visibleForTesting
Future<int?> Function() freeRoom = () async {
  final v = (await MaianNative.deviceHealth())?['storage_free'];
  return v is num ? v.toInt() : null;
};

bool get _iphone => defaultTargetPlatform == TargetPlatform.iOS;

/// Whether [songs] take less room in a smaller quality: some are lossless.
bool qualityMatters(Iterable<Track> songs) =>
    bytesHere(songs, FormatProfile.original) >
    bytesHere(songs, FormatProfile.suggested(iphone: _iphone));

/// The qualities to choose from, each with a name and a line: [now] too, when
/// it was picked elsewhere.
List<(FormatProfile, String, String)> _qualities(FormatProfile? now) {
  final best = FormatProfile.suggested(iphone: _iphone);
  return [
    (best, 'Saves space', 'Sounds the same to nearly everyone'),
    if (!_iphone) (FormatProfile.opus256, 'Higher quality', 'A little larger'),
    (FormatProfile.original, 'Original files', 'Nothing left out'),
    if (now != null &&
        !{best, FormatProfile.opus256, FormatProfile.original}.contains(now))
      (now, now.shortLabel, 'Picked in Devices & Sync'),
  ];
}

/// Asks how [songs] are kept on this phone, each choice with what they weigh
/// in it. One tap picks. Asked by itself once, with the first download; the
/// download card opens it again. False when it was put away unanswered.
Future<bool> pickQuality(
  BuildContext context,
  CompanionSyncManager sync,
  List<Track> songs,
) async {
  final best = FormatProfile.suggested(iphone: _iphone);
  final keep = sync.keepHere;
  final now = keep.qualityPicked ? keep.format : null;
  final choices = _qualities(now);
  final free = await freeRoom();
  if (!context.mounted) return false;
  final picked = await showFrostedSheet<FormatProfile>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      final accent = sheet.palette.accent;
      final danger = sheet.danger;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Download quality',
                style: TextStyle(
                  color: sheet.tones.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                songs.length == 1
                    ? 'For this song and the next ones.'
                    : 'For these ${songs.length} songs and the next ones.'
                          '${free == null ? '' : ' ${sizeLabel(free)} free on this phone.'}',
                style: TextStyle(color: sheet.tones.dim, fontSize: 13),
              ),
              const SizedBox(height: 14),
              for (final (f, title, line) in choices)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Material(
                    color: f == (now ?? best)
                        ? accent.withValues(alpha: .12)
                        : sheet.tones.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(Tokens.radiusCard),
                      side: BorderSide(
                        color: f == (now ?? best)
                            ? accent
                            : sheet.tones.borderSubtle,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      title: Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        [
                          if (now == null && f == best) 'Suggested',
                          if (title != f.shortLabel &&
                              f != FormatProfile.original)
                            f.shortLabel,
                          free != null && bytesHere(songs, f) > free
                              ? 'More than this phone has room for'
                              : line,
                        ].join(' · '),
                        style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                      ),
                      trailing: Text(
                        sizeLabel(bytesHere(songs, f)),
                        style: TextStyle(
                          // More than there is room for.
                          color: free != null && bytesHere(songs, f) > free
                              ? danger
                              : sheet.tones.text,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      onTap: () => Navigator.pop(sheet, f),
                    ),
                  ),
                ),
              Text(
                'MP3 and AAC songs come as they are. Change it any time in '
                'Hub → Devices & Sync.',
                style: TextStyle(color: sheet.tones.dim, fontSize: 12),
              ),
            ],
          ),
        ),
      );
    },
  );
  if (picked == null) return false;
  if (picked != now) await sync.setKeepFormat(picked);
  return true;
}

/// Plays the grey song [t] from the device that has it (5.0 D2.5), now or
/// next ([next]). Says why when it can't: streaming off, mobile data on
/// Wi-Fi only, no device that has it reachable. Stream songs alone
/// decides whether it streams on mobile data (5.3): no second question.
Future<bool> streamGrey(
  CompanionSyncManager? sync,
  PlayerController? player,
  Track t, {
  bool next = false,
  required void Function(String) say,
}) async {
  final uid = t.songUid;
  if (player == null || uid == null || uid.isEmpty) {
    say('Pair with your computer to play songs this phone hasn\'t got.');
    return false;
  }
  // The Mac resolves the song itself. Only a request for playback on the
  // phone needs a streaming plan and data-cost approval here.
  if ((next || player.computer?.active != true) &&
      !await allowGreyStream(sync, uid, t.title, say: say)) {
    return false;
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
    return true;
  }
  player.playStreamed(t, next: next);
  if (next) say('Plays next');
  return true;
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
    final st = sync?.streamer, own = c.copy.path;
    final other = st?.playsOriginal(own) ?? false;
    st?.unpin();
    if (other) {
      st!
        ..askOwn(own)
        ..endOriginal(own);
    }
    player.playCurrentFrom(null, again: other);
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

/// An artist or a playlist: Edit, and with songs this phone lacks how many,
/// what they weigh, and Download. [songs] are the grey rows; each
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
                    : 'Download ${songsLabel(can)}',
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
