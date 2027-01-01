// Fakes shared by the Companion tests: the Mac as the fake clients see
// it, a beacon listener that only logs, the download queue's transfer side
// and a notification bridge that records.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:maian_native/maian_native.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/discovery.dart';
import 'package:mai_an_lab/sync/server_setup.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

/// The Mac, as the fake clients see it.
class FakeMac {
  String name = 'Test Mac';
  String token = 'tok';
  String pin = '4321';
  bool up = true;
  String host = '192.168.1.7';
  int port = 8945;

  /// What its ping says it is (5.0 D2.1); null like a computer before 5.0.
  String? role;

  /// What a new server asks (H2), and the answers it got; null: set up.
  ServerSetup? setup;
  final setupAnswers = <Map<String, Object?>>[];
  Object? setupError;
  List<Map<String, Object?>> pending = [];
  final acked = <String>[];
  final pushed = <String>[];

  /// What each upload said about its file (path → meta).
  final pushedMeta = <String, Map<String, Object?>>{};
  final pushErrors = <String, Object>{};
  final duplicates = <String>{};
  Map<String, Object?>? networkInfo;

  /// Its page is open to other devices.
  bool pageIsOpen = false;

  /// Answers for its drives, and what was asked of them.
  Map<String, Object?> Function(Map<String, Object?> body)? drives;
  final driveAsks = <Map<String, Object?>>[];
  int pings = 0;

  /// The addresses pinged, in order; how long each takes to answer; and
  /// the ones where nothing ever does (a computer that is off).
  final pinged = <String>[];
  final slow = <String, Duration>{};
  final silent = <String>{};

  /// Wake tickets given (5.1 N3): (ticket, gateway).
  final wakeTickets = <(String?, String?)>[];

  /// Bundles received ("Send Backup to Mac"), and an error to answer with.
  final uploads = <String>[];
  Object? uploadError;

  /// The DSP offload: each track takes [offloadDelay]; [offloadError] is
  /// thrown when track [offloadErrorAt] comes up.
  final offloaded = <String>[];
  Duration offloadDelay = const Duration(seconds: 1);
  Object? offloadError;
  int offloadErrorAt = 0;

  /// Tracks the Mac can't analyse (counted as failed).
  final offloadFails = <String>{};

  /// Other addresses the same Mac answers on (the cable while on Wi-Fi).
  final also = <(String, int)>{};

  /// Its LAN addresses, as its ping names them over the tunnel.
  List<String>? lan;

  /// Keys it let in without its PIN (5.3 H2).
  final letIn = <String>{};

  /// Its catalogue uid and remote-link offer, as its ping says them.
  String? uid;
  Map<String, Object?>? p2p;

  /// Logins the phone sent it (5.2 F4), by source.
  /// What phones sent to `POST /api/v1/household-key`, and its answer.
  final householdKeys = <String?>[];
  String? householdKey;

  /// The stream parts it sent, as "host:start" (5.3 C2).
  final ranges = <String>[];

  /// What it keeps, as its ping says (5.3 H4: mirror, lower, independent),
  /// and the songs phones marked on it with Keep on (computer).
  String? keeps;
  final kept = <String>[];

  /// The phones that unpaired themselves: whether each left the household.
  final unpaired = <bool>[];
  final syncOps = <String>[];

  bool reachable(String h, int p) =>
      up && ((h == host && p == port) || also.contains((h, p)));
}

class FakeCompanionClient extends CompanionClient {
  FakeCompanionClient(this.mac, super.host, int port, String? token)
    : super(port: port, authToken: token, deviceName: 'Pixel');
  final FakeMac mac;

  @override
  Future<Map<String, Object?>?> network() async => mac.networkInfo;
  @override
  Future<bool> pageOpen() async => mac.pageIsOpen;

  @override
  Future<Map<String, Object?>> drives(Map<String, Object?> body) async {
    mac.driveAsks.add(body);
    return mac.drives!(body);
  }

  void _reach() {
    if (!mac.reachable(host, port)) {
      throw const SocketException(
        'refused',
        osError: OSError('Connection refused', 61),
      );
    }
  }

  @override
  Future<({Uint8List bytes, int total})> fileRange({
    String? sha,
    String? loc,
    String? path,
    required int start,
    required int length,
    String? as,
    String? holder,
    bool fill = false,
    void Function(int got, int of)? onBytes,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    _reach();
    mac.ranges.add(['$host:$start', ?as].join(':'));
    return (bytes: Uint8List(length), total: 1000);
  }

  @override
  Future<Map<String, Object?>> ping({Duration? timeout}) async {
    mac.pings++;
    mac.pinged.add(host);
    if (mac.silent.contains(host)) {
      await Future<void>.delayed(timeout ?? const Duration(milliseconds: 1500));
      throw TimeoutException('no answer');
    }
    if (mac.slow[host] case final d?) await Future<void>.delayed(d);
    _reach();
    return {
      'status': 'ok',
      'name': mac.name,
      'device': 'macOS',
      'role': ?mac.role,
      'features_version': 5,
      'authorized': authToken == mac.token || mac.letIn.contains(authToken),
      'lan': ?mac.lan,
      'uid': ?mac.uid,
      'p2p': ?mac.p2p,
      'keeps': ?mac.keeps,
      if (mac.setup != null) 'setup': true,
    };
  }

  @override
  Future<ServerSetup> serverSetup() async {
    _reach();
    return mac.setup ?? ServerSetup(name: mac.name, due: false);
  }

  @override
  Future<void> setUpServer(Map<String, Object?> answer) async {
    _reach();
    mac.setupAnswers.add(answer);
    if (mac.setupError case final e?) throw e;
    mac.setup = null;
  }

  @override
  Future<Map<String, Object?>> keepSongs(
    List<String> uids, {
    bool on = true,
  }) async {
    _reach();
    mac.kept.addAll(uids);
    return {
      'status': 'ok',
      'changed': uids.length,
      'unknown': const [],
      'choice': mac.keeps ?? 'independent',
    };
  }

  /// No library behind the fake: a sync round fails at once, off the wire.
  @override
  Future<Map<String, Object?>> syncCall(
    String op,
    Map<String, Object?> body,
  ) async {
    mac.syncOps.add(op);
    throw const CompanionHttpError('no library sync here');
  }

  @override
  Future<void> unpair({required bool leave, String? device}) async {
    _reach();
    mac.unpaired.add(leave);
  }

  @override
  Future<String?> householdKey(String? wrapped) async {
    _reach();
    mac.householdKeys.add(wrapped);
    return mac.householdKey;
  }

  @override
  Future<String?> pair(String pin, {String? deviceName, String? device}) async {
    _reach();
    if (pin != mac.pin) throw const CompanionAuthError('Incorrect PIN');
    return authToken = mac.token;
  }

  @override
  Future<List<Map<String, Object?>>> getPendingTransfers() async {
    _reach();
    if (authToken != mac.token) {
      throw const CompanionAuthError('Pending transfers: not paired');
    }
    return [for (final t in mac.pending) Map.of(t)];
  }

  @override
  Future<bool> ackTransfers(List<String> ids) async {
    _reach();
    mac.acked.addAll(ids);
    mac.pending.removeWhere((t) => ids.contains(t['id']));
    return true;
  }

  @override
  Future<Map<String, Object?>> uploadStateBundle(String bundlePath) async {
    _reach();
    if (mac.uploadError case final e?) throw e;
    if (!File(bundlePath).existsSync()) throw StateError('no bundle');
    mac.uploads.add(bundlePath);
    return {
      'status': 'ok',
      'saved_path': '/Users/me/backups/${bundlePath.split('/').last}',
    };
  }

  /// client.py's offload in outline (the real one is tested against Flet's
  /// server): one track at a time, cancel between tracks, whatever was
  /// computed stored on the way out.
  @override
  Future<OffloadResult> offloadDsp(
    List<String> missingPaths, {
    required Future<void> Function(List<FeatureRow> rows) persist,
    void Function(int done, int total, String current, double rate)? progress,
    bool Function()? cancelled,
    int featuresVersion = 5,
  }) async {
    _reach();
    var analysed = 0, failed = 0;
    final chunk = <FeatureRow>[];
    try {
      for (final (i, path) in missingPaths.indexed) {
        if (cancelled?.call() ?? false) break;
        if (mac.offloadError case final e? when i == mac.offloadErrorAt) {
          throw e;
        }
        await Future<void>.delayed(mac.offloadDelay);
        if (mac.offloadFails.contains(path)) {
          failed++;
          continue;
        }
        chunk.add(
          FeatureRow(
            path: path,
            bpm: 120,
            energy: 0.5,
            brightness: 0.5,
            rolloff: 0.5,
            beatStrength: 0.5,
            spectralFlatness: 0.5,
            spectralContrast: 0.5,
            keyIndex: 3,
            timbre: Uint8List(272),
            featuresVersion: featuresVersion,
          ),
        );
        analysed++;
        mac.offloaded.add(path);
        progress?.call(
          analysed,
          missingPaths.length,
          path.split('/').last,
          1.25,
        );
      }
    } finally {
      if (chunk.isNotEmpty) await persist(List.of(chunk));
    }
    return (analysed: analysed, failed: failed, total: missingPaths.length);
  }

  @override
  Future<bool> postWake(String? ticket, String? gateway) async {
    _reach();
    mac.wakeTickets.add((ticket, gateway));
    return true;
  }

  @override
  Future<Map<String, Object?>> pushTrack(
    String path,
    Map<String, Object?> meta,
  ) async {
    _reach();
    if (mac.pushErrors[path] case final e?) throw e;
    mac.pushed.add('$path|${meta['remaining']}|${meta['dsp_features']}');
    mac.pushedMeta[path] = meta;
    return {'status': 'ok', 'duplicate': mac.duplicates.contains(path)};
  }
}

class FakeListener extends BeaconListener {
  FakeListener(DeviceFound f, this.log) : super(onDeviceFound: f);
  final List<String> log;
  @override
  Future<void> start() async => log.add('start');
  @override
  void stop() => log.add('stop');
}

class FakeTransferQueue implements TransferQueue {
  final items = <Map<String, Object?>>[];
  @override
  void enqueueMany(
    List<Map<String, Object?>> items, {
    String qualityTier = 'mp3',
  }) {
    // Mac transfers are queued at their original quality.
    if (qualityTier != 'original') throw StateError('tier $qualityTier');
    this.items.addAll(items);
  }
}

class RecordingBridge implements NotificationBridge {
  final calls = <Map<String, Object?>>[];
  @override
  Stream<NotificationAction> get actions => const Stream.empty();
  @override
  Future<void> showProgress({
    required String job,
    required String title,
    required String content,
    required int progress,
    required int total,
    required bool done,
    required bool cancellable,
    String? actionLabel,
    String? actionTarget,
    Map<String, Object?> look = const {},
  }) async =>
      calls.add({'job': job, 'title': title, 'content': content, 'done': done});
  @override
  Future<void> showAlert({
    required String key,
    required String title,
    required String content,
    String navigateTo = '',
    String? actionLabel,
    String? actionTarget,
    bool urgent = false,
    String icon = '',
    String channel = '',
    int timeoutMs = 0,
    String? replyTo,
  }) async =>
      calls.add({'alert': key, 'title': title, 'navigate_to': navigateTo});
  @override
  Future<void> cancelAlert(String key) async => calls.add({'cancel': key});
}
