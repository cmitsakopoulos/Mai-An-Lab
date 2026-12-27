import 'dart:math' as math;

import 'package:flutter/foundation.dart' show Listenable;

import '../computer_remote.dart';
import '../player_controller.dart';
import '../queue_entry.dart';

/// The transport controls follow the selected output. During a handover the
/// phone's paused queue and clock are kept for the return to this phone.
class PlayerTransport {
  const PlayerTransport(this.player);

  final PlayerController player;

  ComputerRemote? get remote {
    final computer = player.computer;
    return computer != null && computer.active ? computer : null;
  }

  int? get currentIndex {
    final computer = remote;
    return computer == null
        ? player.queue.currentIndex
        : computer.currentQueueIndex;
  }

  Iterable<(int, QueueEntry)> get upcoming {
    final computer = remote;
    if (computer == null) return player.queue.upcoming(player.shuffleIndices);
    final index = computer.currentQueueIndex;
    // The computer plays a song of its own choice: this queue isn't what
    // comes next there.
    if (index == null && computer.now != null) return const [];
    return player.queue.entries.indexed.skip(index ?? 0);
  }

  QueueEntry? get _row {
    final computer = remote;
    if (computer == null) return player.nowPlaying;
    // Until the computer is heard from, the song this phone kept.
    if (computer.now == null) return player.nowPlaying;
    final index = computer.currentQueueIndex;
    return index == null ? null : player.queue.entries[index];
  }

  /// The song as this phone can look it up, in its queue or not.
  QueueEntry? get _known => _row ?? remote?.reportedRow;

  String? get path {
    final computer = remote;
    if (computer == null) return player.currentPath;
    return computer.now?['path']?.toString() ?? _row?.path;
  }

  /// The song to look things up by: this phone's own path for it when the
  /// queue holds it, else what the computer calls it.
  String get songPath {
    final computer = remote;
    if (computer == null) return player.currentPath;
    return _known?.path ?? '';
  }

  String? get title => remote?.now?['title']?.toString() ?? _row?.title;
  String? get artist => remote?.now?['artist']?.toString() ?? _row?.artist;
  String? get album => remote?.now?['album']?.toString() ?? _row?.album;

  String? get art {
    if (remote == null) return player.art;
    final row = _known;
    return row == null ? null : player.backend.artFor(row.src);
  }

  /// The cover of the song after this one, when it is known already.
  String? get nextArt {
    final next = upcoming.skip(currentIndex == null ? 0 : 1).firstOrNull;
    return next == null ? null : player.backend.artFor(next.$2.src);
  }

  bool get playing {
    final computer = remote;
    return computer == null ? player.playing : computer.now?['playing'] == true;
  }

  Duration _time(String field, Duration local) {
    final computer = remote;
    if (computer == null) return local;
    final ms = computer.now?[field] as num?;
    return Duration(milliseconds: ms?.round() ?? 0);
  }

  /// The exact time in the song, unlike [position], which moves once a
  /// second.
  Duration get livePosition => remote?.livePosition ?? player.livePosition;

  /// Whether the song's time is moving: not while paused or buffering.
  bool get advancing => remote?.advancing ?? player.advancing;

  /// Tells when [position] moved.
  Listenable get ticks => remote?.time ?? player.position;

  Duration get position => _time('pos', player.position.value);
  Duration get duration => _time('dur', player.duration);

  void toggle() => _command('toggle', player.toggle);
  void next() => _command('next', player.next);
  void previous() => _command('previous', player.previous);

  void _command(String op, void Function() local) {
    final computer = remote;
    if (computer == null) {
      local();
    } else {
      computer.cmd(op);
    }
  }

  void seek(Duration target) {
    final computer = remote;
    if (computer == null) {
      player.seek(target);
    } else {
      final ms = math.max(0, target.inMilliseconds);
      final end = duration.inMilliseconds;
      computer.cmd('seek', {'ms': end > 0 ? math.min(ms, end) : ms});
    }
  }
}
