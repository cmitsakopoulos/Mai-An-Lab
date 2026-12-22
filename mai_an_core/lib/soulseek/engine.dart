import 'dart:async';
import 'dart:convert';

import '../sources/source_config.dart' show kSoulseekDefaultClientVersion;
import 'models.dart';

/// What Mai-An needs from a Soulseek engine. The real one is the separate
/// engine APK (Soulseek.NET behind AIDL, docs/SOULSEEK_INVESTIGATION.md §6).
/// Tests use a simulated one (test/support/simulated_soulseek_engine.dart).
///
/// SoulseekSession owns the policy (VPN gate, visibility, no linger) and
/// only calls in here once every gate has passed. But Mai-An can be frozen
/// or killed by Android while the engine runs in its own process, and the
/// engine is a different app (its own UID, so a VPN's per-app split
/// tunnelling can treat it differently). So the engine must also hold the
/// line on its own, whatever Mai-An does:
///
/// 1. [connect] gets the `networkId` Mai-An checked. The engine refuses
///    unless its own default network is a VPN with that handle, then binds
///    its process to that Network (`bindProcessToNetwork`) so a dropped VPN
///    fails its sockets instead of falling back to Wi-Fi or mobile data.
/// 2. It watches its own default network and disconnects at once when it
///    stops being that VPN, reporting [EngineEndReason.network] on [ended].
/// 3. It links to the death of Mai-An's binder and disconnects the moment
///    Mai-An's process dies (no Mai-An, no session).
/// 4. While [setDraining] is on it disconnects by itself as soon as no
///    transfer is moving, because a frozen Mai-An cannot tell it to.
/// 5. It only answers callers signed with Mai-An's key, and Mai-An only
///    binds to an engine signed with its own key (SoulseekBridge
///    `engineIdentity`).
/// 6. Remote filenames are attacker-controlled: it writes only under its
///    own download folder, using [SoulseekFile.safeRelativePath].
abstract class SoulseekEngine {
  /// Log in through the VPN network [networkId] and nothing else. Throws
  /// [SoulseekEngineException] on failure, including when the engine's own
  /// default network is not that VPN.
  ///
  /// [setup] is sent before the login (API version 2): what this session
  /// shares and its upload limits.
  Future<void> connect({
    required String username,
    required String password,
    required int listenPort,
    required String networkId,
    EngineSetup setup = const EngineSetup(),
  });

  /// Log out and drop every peer connection. Must be safe to call twice and
  /// must end every open search and download stream.
  Future<void> disconnect();

  /// Fires once when the session ends from the engine's side: its process
  /// died (the binder's death notice), it saw the VPN go, the server
  /// dropped it, or it drained. Not fired for [disconnect].
  Stream<EngineEnd> get ended;

  /// On: disconnect without being asked once no transfer is moving.
  Future<void> setDraining(bool on);

  /// Peer responses as they arrive; the stream closes when the search
  /// window ends (Soulseek.NET's default search timeout is 15 s).
  Stream<SoulseekResponse> search(String query);

  /// One download. Cancel the subscription to cancel it.
  Stream<TransferUpdate> download(String username, SoulseekFile file);

  /// API version 2: one feature by name, with a JSON object of arguments
  /// (docs/SOULSEEK_ENGINE_CONTRACT.md §6). Returns the engine's result
  /// object. Throws [SoulseekEngineException] with the engine's reason.
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]);

  /// API version 2: the engine's events by type, during a session only.
  Stream<EngineEvent> get events;
}

/// Only the embedded iPhone engine supports cancelling work while the
/// caller still drains previously queued replies for this exact search.
abstract interface class DirectSearchEngine {
  Stream<SoulseekResponse> searchControlled(
    String query,
    DirectSearchControl control,
  );
}

enum SearchStop { stop, cap }

class DirectSearchControl {
  void Function(SearchStop)? send;
  SearchStop? requested;
  bool truncated = false;
  bool stopped = false;
  int locked = 0;
  bool incomplete = false;

  void request(SearchStop reason) {
    if (requested != null) return;
    requested = reason;
    send?.call(reason);
  }
}

/// Account scope supplied only after an authenticated Companion advertises
/// its community protocol. Older and fixture-only helpers leave this null.
abstract interface class CompanionCommunity {
  String? get communityScope;
}

/// What the engine gets before each login (M3, M4). The share list is in
/// `setShares` parts (soulseek_shares.dart `shareParts`); an empty list
/// shares nothing.
class EngineSetup {
  const EngineSetup({
    this.shareParts = const [],
    this.uploadSlotsWifi = 3,
    this.uploadSlotsCellular = 1,
    this.wishlist = const [],
    this.clientVersion = kSoulseekDefaultClientVersion,
  });

  final List<Map<String, Object?>> shareParts;

  /// Uploads at once (Q2): no speed cap, so few slots at full speed.
  final int uploadSlotsWifi;
  final int uploadSlotsCellular;

  /// M4: the saved searches the engine runs while online, one per server
  /// interval.
  final List<String> wishlist;

  /// Step 8: the client minor version sent at login.
  final int clientVersion;
}

/// One API version 2 event: its type (`upload`, `message`, …) and its JSON
/// object.
class EngineEvent {
  const EngineEvent(this.type, this.data);
  final String type;
  final Map<String, Object?> data;
  @override
  String toString() => '$type $data';
}

enum EngineEndReason {
  /// The engine process or its binder died.
  died,

  /// The engine saw its network stop being the bound VPN.
  network,

  /// The server connection closed without an explicit kick.
  disconnected,

  /// The verified VPN changed while the engine was bound to it.
  vpnChanged,

  /// The app left the foreground and could not keep this session.
  background,

  /// Explicit server kick only.
  kicked,

  /// Draining and nothing was moving any more.
  drained,
}

class EngineEnd {
  const EngineEnd(this.reason, [this.message, this.code, this.check]);

  /// Shared by the phone transports and the desktop host. A legacy or
  /// malformed end must never set the account takeover latch.
  factory EngineEnd.fromWire(
    Object? reason,
    Object? message, [
    String? code,
    Map<String, Object?>? check,
  ]) => EngineEnd(
    switch (reason) {
      // Older Android and desktop engines used "kicked" for *every*
      // disconnect. Only their non-kick branch emitted this exact prefix.
      'kicked'
          when message is String &&
              message.startsWith('The Soulseek server disconnected: ') =>
        EngineEndReason.disconnected,
      'kicked' => EngineEndReason.kicked,
      'network' => EngineEndReason.network,
      'vpnChanged' => EngineEndReason.vpnChanged,
      'background' => EngineEndReason.background,
      'disconnected' => EngineEndReason.disconnected,
      'drained' => EngineEndReason.drained,
      _ => EngineEndReason.died,
    },
    message is String ? message : null,
    code,
    check,
  );

  final EngineEndReason reason;
  final String? message;

  /// Quiet diagnostics of the route check that ended it (cause, samples,
  /// ms), for the journal only.
  final Map<String, Object?>? check;

  /// The engine's own reason code, when it gives one (iPhone: the route
  /// guard's vpnLost, vpnChanged or vpnUnverified).
  final String? code;
  @override
  String toString() => message ?? reason.name;
}

class SoulseekEngineException implements Exception {
  SoulseekEngineException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A search that ended while this device turned peer connections away (its
/// connections were full): its replies are incomplete. With no answer at
/// all that is not "nobody shares it"; with [answered] the answers stand
/// and more may come with another search.
class SoulseekSearchIncomplete extends SoulseekEngineException {
  SoulseekSearchIncomplete(this.turnedAway, {this.answered = false})
    : super(
        'Replies were incomplete: this iPhone was still busy with earlier '
        'searches and turned some connections away. Search again in a few '
        'seconds.',
      );

  /// Connections refused during the search (not people: one peer may try
  /// more than once). For the journal, never shown as a count of people.
  final int turnedAway;

  /// Some peers answered before or between the refusals.
  final bool answered;
}

// ── the contract's JSON (docs/SOULSEEK_ENGINE_CONTRACT.md), shared by
// the Android binder transport and the Companion's socket transport ──

Map<String, Object?>? _jsonObject(Object? json) {
  try {
    final v = json is String ? jsonDecode(json) : json;
    return v is Map ? v.cast<String, Object?>() : null;
  } catch (_) {
    return null;
  }
}

int? _jsonInt(Object? v) => v is num ? v.toInt() : null;

/// One peer's answer, or null when it isn't one.
SoulseekResponse? parseSoulseekResponse(Object? json) {
  final m = _jsonObject(json);
  final user = m?['username'];
  final files = m?['files'];
  if (m == null || user is! String || user.isEmpty || files is! List) {
    return null;
  }
  return SoulseekResponse(
    username: user,
    files: [
      for (final f in files)
        if (f is Map && f['filename'] is String && f['size'] is num)
          SoulseekFile(
            filename: f['filename'] as String,
            latin1Filename: f['latin1Filename'] == true,
            size: (f['size'] as num).toInt(),
            bitRate: _jsonInt(f['bitRate']),
            bitDepth: _jsonInt(f['bitDepth']),
            sampleRate: _jsonInt(f['sampleRate']),
            lengthSeconds: _jsonInt(f['length']),
            isVbr: f['isVbr'] == true,
          ),
    ],
    hasFreeUploadSlot: m['hasFreeUploadSlot'] == true,
    uploadSpeed: _jsonInt(m['uploadSpeed']) ?? 0,
    queueLength: _jsonInt(m['queueLength']) ?? 0,
  );
}

/// One download update, or null when it isn't one. `paused` is
/// Mai-An's own state; the iPhone's Direct engine reports a recoverable
/// interruption (`interrupted`) that resumes from the saved partial.
TransferUpdate? parseSoulseekTransfer(Object? json) {
  final m = _jsonObject(json);
  if (m == null) return null;
  final state = switch (m['state']) {
    'requested' => TransferState.requested,
    'queuedRemotely' => TransferState.queuedRemotely,
    'transferring' => TransferState.transferring,
    'completed' => TransferState.completed,
    'interrupted' => TransferState.paused,
    'failed' => TransferState.failed,
    'cancelled' => TransferState.cancelled,
    _ => null,
  };
  if (state == null) return null;
  return TransferUpdate(
    state,
    bytes: _jsonInt(m['bytes']) ?? 0,
    queuePosition: _jsonInt(m['queuePosition']),
    message: m['message'] as String?,
    localPath: m['localPath'] as String?,
  );
}
