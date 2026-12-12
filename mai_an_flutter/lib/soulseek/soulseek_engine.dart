import 'dart:async';

import '../sources/source_config.dart' show kSoulseekDefaultClientVersion;
import 'soulseek_models.dart';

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

  /// The server or the engine ended the login (kicked, banned, error).
  kicked,

  /// Draining and nothing was moving any more.
  drained,
}

class EngineEnd {
  const EngineEnd(this.reason, [this.message]);
  final EngineEndReason reason;
  final String? message;
  @override
  String toString() => message ?? reason.name;
}

class SoulseekEngineException implements Exception {
  SoulseekEngineException(this.message);
  final String message;
  @override
  String toString() => message;
}
