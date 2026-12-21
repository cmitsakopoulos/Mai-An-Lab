/// Plain data the Soulseek engine hands Mai-An. The shapes follow
/// Soulseek.NET's `SearchResponse` / `File` / `Transfer` (the engine is
/// built on it, docs/SOULSEEK_INVESTIGATION.md D2) so the real bridge can
/// map them one to one.
library;

import 'package:mai_an_core/formats.dart' show FormatProfile;

/// One shared file in a peer's search response.
class SoulseekFile {
  const SoulseekFile({
    required this.filename,
    required this.size,
    this.latin1Filename = false,
    this.bitRate,
    this.bitDepth,
    this.sampleRate,
    this.lengthSeconds,
    this.isVbr = false,
  });

  /// The peer's full virtual path, backslash-separated as on the wire
  /// (`@@music\Artist\Album\01 - Title.flac`).
  final String filename;

  /// The peer advertised this path using ISO-8859-1.
  final bool latin1Filename;
  final int size;
  final int? bitRate;
  final int? bitDepth;
  final int? sampleRate;
  final int? lengthSeconds;
  final bool isVbr;

  List<String> get segments => [
    for (final s in filename.split(RegExp(r'[\\/]')))
      if (s.isNotEmpty) s,
  ];

  String get basename => segments.isEmpty ? filename : segments.last;

  /// The containing folder's full path (the unit a "folder download" takes).
  String get folder {
    final i = filename.lastIndexOf(RegExp(r'[\\/]'));
    return i < 0 ? '' : filename.substring(0, i);
  }

  String get extension {
    final b = basename;
    final i = b.lastIndexOf('.');
    return i < 0 ? '' : b.substring(i + 1).toLowerCase();
  }

  bool get isLossless => const {
    'flac',
    'alac',
    'wav',
    'aiff',
    'aif',
    'ape',
    'wv',
  }.contains(extension);

  /// Where this file may land under the Soulseek download folder:
  /// `Album folder/Track.flac`, built only from the last two path segments.
  /// The peer chooses [filename], so it is treated as hostile: `..`,
  /// separators, drive letters, control and reserved characters are
  /// removed, so are invisible format characters (a right-to-left override
  /// disguises a name), and each segment is length-capped without
  /// splitting a character, so a name like
  /// `..\..\..\data\app\x.so` cannot climb out of the folder. Null when
  /// nothing usable is left.
  String? get safeRelativePath {
    final segs = segments;
    if (segs.isEmpty) return null;
    final name = _safeSegment(segs.last);
    if (name == null) return null;
    final dir = segs.length >= 2 ? _safeSegment(segs[segs.length - 2]) : null;
    return dir == null ? name : '$dir/$name';
  }

  static String? _safeSegment(String s) {
    var out = s
        .replaceAll(RegExp(r'[\x00-\x1F\x7F<>:"/\\|?*]'), '_')
        .replaceAll(RegExp(r'\p{Cf}', unicode: true), '')
        .trim()
        .replaceAll(RegExp(r'^\.+'), '')
        .replaceAll(RegExp(r'[. ]+$'), '');
    if (out.length > 120) {
      final dot = out.lastIndexOf('.');
      final ext = dot > 0 && out.length - dot <= 8 ? out.substring(dot) : '';
      var keep = 120 - ext.length;
      final unit = out.codeUnitAt(keep - 1);
      if (unit >= 0xD800 && unit <= 0xDBFF) keep--; // not half a character
      out = out.substring(0, keep) + ext;
    }
    return out.isEmpty ? null : out;
  }
}

/// One peer's answer to a search.
class SoulseekResponse {
  const SoulseekResponse({
    required this.username,
    required this.files,
    required this.hasFreeUploadSlot,
    required this.uploadSpeed,
    required this.queueLength,
  });

  final String username;
  final List<SoulseekFile> files;
  final bool hasFreeUploadSlot;

  /// Bytes per second, as the peer reports it.
  final int uploadSpeed;
  final int queueLength;
}

enum TransferState {
  /// Asked the peer; no answer yet.
  requested,

  /// The peer queued us; nothing is moving. Not worth staying online for
  /// (D5): going offline pauses these.
  queuedRemotely,

  /// Bytes are moving. The only state that keeps a session draining.
  transferring,
  completed,
  failed,
  cancelled,

  /// Was waiting when the session ended; asked for again next session.
  paused;

  bool get isActive => this == transferring;
  bool get isWaiting => this == requested || this == queuedRemotely;
  bool get isFinished =>
      this == completed || this == failed || this == cancelled;
}

/// What the engine reports while a download runs.
class TransferUpdate {
  const TransferUpdate(
    this.state, {
    this.bytes = 0,
    this.queuePosition,
    this.message,
    this.localPath,
  });

  final TransferState state;
  final int bytes;
  final int? queuePosition;
  final String? message;

  /// Where a completed file landed (null if the engine didn't say).
  final String? localPath;
}

typedef SoulseekPeerFile = ({String username, SoulseekFile file});

/// A download as the session tracks it.
class SoulseekTransfer {
  SoulseekTransfer({
    required this.username,
    required this.file,
    this.state = TransferState.requested,
  });

  final String username;
  final SoulseekFile file;
  FormatProfile? requestedTier;
  String? searchId;
  String? groupId;
  List<SoulseekPeerFile> alternatives = const [];
  Set<String> triedPeers = const {};
  TransferState state;
  int bytes = 0;
  int? queuePosition;
  String? message;
  String? localPath;

  /// When bytes last moved (or the transfer started moving): a minute
  /// without any is "Stalled" (5.2 M1).
  DateTime? lastBytesAt;

  /// iPhone album queue only: the engine's receipt key and the item's
  /// queue state (pending, active, completed, refused, failed, cancelled).
  String? queueKey;
  int? queueBatch;
  String? queueState;

  /// Replaying a durable receipt (including a pending library import) is
  /// not a new save. An explicit retry or a resumed run clears this flag.
  bool restored = false;

  /// Peer bytes have arrived but local publication is still in progress.
  bool get filing => state == TransferState.transferring && localPath != null;

  /// Inline feedback survives queue progress updates. A Direct replacement
  /// temporarily holds the original receipt until it succeeds.
  String? sourceNote;
  bool switchingPeer = false;
  bool hasOriginal = false;

  /// The peer declined this file. Never retried by Resume album.
  bool get refused => queueState == 'refused';

  String get id => '$username|${file.filename}';

  double get progress =>
      file.size <= 0 ? 0 : (bytes / file.size).clamp(0.0, 1.0);
}

enum UploadState {
  queued,
  transferring,
  completed,
  failed,
  cancelled;

  bool get isFinished =>
      this == completed || this == failed || this == cancelled;
}

/// Another user downloading one of our shared files (the engine's `upload`
/// event, contract §6).
class SoulseekUpload {
  SoulseekUpload({
    required this.id,
    required this.username,
    required this.filename,
    required this.size,
    required this.state,
    this.bytes = 0,
    this.message,
    this.reason,
  });

  final int id;
  final String username;

  /// The shared name the peer asked for (`@@maian\…`).
  final String filename;
  final int size;
  UploadState state;
  int bytes;
  String? message;

  /// `revoked`: the file left the share while it was queued or moving.
  String? reason;

  /// The last part of [filename].
  String get basename => filename.substring(filename.lastIndexOf('\\') + 1);

  double get progress => size <= 0 ? 0 : (bytes / size).clamp(0.0, 1.0);

  static SoulseekUpload? fromEvent(Map<String, Object?> m) {
    final id = m['id'];
    final user = m['username'];
    final file = m['filename'];
    final state = UploadState.values.asNameMap()[m['state']];
    if (id is! num || user is! String || file is! String || state == null) {
      return null;
    }
    if (user.isEmpty || user.length > 64 || file.length > 1024) return null;
    return SoulseekUpload(
      id: id.toInt(),
      username: user,
      filename: file,
      size: (m['size'] as num?)?.toInt() ?? 0,
      bytes: (m['bytes'] as num?)?.toInt() ?? 0,
      state: state,
      message: m['message'] as String?,
      reason: m['reason'] == 'revoked' ? 'revoked' : null,
    );
  }
}
