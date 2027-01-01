import 'dart:async';

import 'package:toml/toml.dart';

import '../core/provider_config_vault.dart';
import '../library/library_controller.dart';
import '../settings/config_controller.dart';
import '../settings/maintenance_jobs.dart';
import 'backup_upload.dart';
import 'dsp_offload.dart';
import 'link_cost.dart' show HeavyVerdict;
import 'rpc.dart';
import 'state_bundles.dart';
import 'sync_manager.dart';

/// Phone maintenance started from the Mac (Pack 4): the Library State
/// Backup and the DSP offload from Settings → Companion & Sync, the
/// Database Management and Cache jobs, and the raw config.toml editor.
/// Confirmations are the phone's own ([kRemoteConfirms]) and the Mac asks
/// them; nothing here asks on the phone.
class RemoteMaintenanceService {
  RemoteMaintenanceService({
    required this.sync,
    required this.library,
    required this.config,
    this.jobs,
    this.allowRawConfig = true,
    this.bundles,
    DspOffload? Function()? offload,
  }) : _offload = offload ?? (() => sync.offload);

  final CompanionSyncManager sync;
  final LibraryController library;
  final ConfigController config;
  final MaintenanceJobs? jobs;
  final bool allowRawConfig;
  final StateBundles? bundles;
  final DspOffload? Function() _offload;

  /// config.toml is a few KB; this only stops a runaway paste.
  static const maxConfigBytes = 256 * 1024;

  static const rpcMethodNames = [
    'phone.maintenance_state',
    'phone.backup_to_mac',
    'phone.offload_start',
    'phone.offload_cancel',
    'phone.offload_auto',
    'maintenance.run',
    'config.raw_read',
    'config.raw_save',
  ];

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(
        name: 'phone.maintenance_state',
        version: 1,
        mutates: false,
        handler: (_, _) => state(),
      ),
      if (bundles != null)
        RpcMethod(
          name: 'phone.backup_to_mac',
          version: 1,
          mutates: false,
          summarize: (_) => 'backup',
          handler: (_, ctx) => backup(ctx),
        ),
      RpcMethod(
        name: 'phone.offload_start',
        version: 1,
        mutates: true,
        summarize: (p) => 'confirmed=${p['confirmed'] == true}',
        handler: (p, _) => offloadStart(p),
      ),
      RpcMethod(
        name: 'phone.offload_cancel',
        version: 1,
        mutates: true,
        summarize: (_) => 'cancel',
        handler: (_, _) => offloadCancel(),
      ),
      RpcMethod(
        name: 'phone.offload_auto',
        version: 1,
        mutates: true,
        summarize: (p) => 'on=${p['on']}',
        handler: (p, _) => offloadAuto(p),
      ),
      if (jobs != null)
        RpcMethod(
          name: 'maintenance.run',
          version: 1,
          mutates: true,
          summarize: (p) => 'kind=${p['kind']}',
          handler: (p, _) => runJob(p),
        ),
      if (allowRawConfig)
        RpcMethod(
          name: 'config.raw_read',
          version: 1,
          mutates: false,
          handler: (_, _) => rawRead(),
        ),
      if (allowRawConfig)
        RpcMethod(
          name: 'config.raw_save',
          version: 1,
          mutates: true,
          summarize: (p) => 'bytes=${'${p['text'] ?? ''}'.length}',
          handler: (p, _) => rawSave(p),
        ),
    ]);
  }

  DspOffload _needOffload() {
    final o = _offload();
    if (o == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Analysis on the computer is not available on this phone',
      );
    }
    return o;
  }

  Future<Map<String, Object?>> state() async {
    final o = _offload();
    int? missing;
    if (o != null) {
      try {
        missing = (await o.library.tracksMissingFeatures())?.length;
      } catch (_) {
        // Unknown: the card says so.
      }
    }
    final analysis = library.analysis;
    return {
      'offload': o == null
          ? {'available': false}
          : {
              'available': true,
              'running': o.running,
              'automatic': o.automatic,
              'cancelling': o.cancelling,
              'progress': o.progress,
              'detail': o.detail,
              'autoEnabled': o.autoEnabled,
              'missing': missing,
            },
      'backup': {'available': bundles != null, 'running': BackupUpload.running},
      'database': {
        'available': jobs != null,
        'writable': jobs?.databaseWritable ?? false,
        'busy': analysis.running || library.scanning,
      },
    };
  }

  /// Settings → Send Backup to Mac. The stages stream as events.
  Future<Map<String, Object?>> backup(RpcContext ctx) async {
    final b = bundles;
    if (b == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Backups are not available on this phone',
      );
    }
    try {
      final saved = await BackupUpload.run(
        manager: sync,
        bundles: b,
        stage: (text) => ctx.emit({'stage': text}),
      );
      return {'saved': saved};
    } on BackupRefused catch (e) {
      throw RpcException(
        e.busy ? RpcException.conflict : RpcException.unavailable,
        e.message,
      );
    } on RpcException {
      rethrow;
    } catch (e) {
      throw RpcException(RpcException.internal, 'Backup upload failed: $e');
    }
  }

  /// Settings → Offload to Mac. Away from home over a relay or mobile
  /// data the phone would say what it moves and ask: the Mac gets that
  /// question back (`needsConfirm`) and asks it, then calls again with
  /// `confirmed`. Returns once the run starts; the Mac's own offload card
  /// shows its progress.
  Future<Map<String, Object?>> offloadStart(Map<String, Object?> p) async {
    final o = _needOffload();
    if (o.running) {
      throw const RpcException(
        RpcException.conflict,
        'Analysis on the computer is already running',
      );
    }
    if (sync.client == null || !sync.isConnected) {
      throw const RpcException(
        RpcException.unavailable,
        'Connect and pair with your computer first',
      );
    }
    final missing = await o.library.tracksMissingFeatures() ?? const [];
    if (missing.isEmpty) {
      return {'started': false, 'message': 'All tracks already analysed!'};
    }
    final confirmed = p['confirmed'] == true;
    if (!confirmed) {
      await sync.refreshLinkCost();
      final cost = sync.linkCost;
      if (cost != null && sync.heavy(automatic: false) != HeavyVerdict.go) {
        return {
          'started': false,
          'needsConfirm': true,
          'title': 'Analyse ${missing.length} tracks on the computer?',
          'message': cost.notice(offloadSizeOf(missing)),
          'confirm': 'Start',
          'cancel': 'Not now',
        };
      }
    }
    unawaited(o.run(paths: missing, costConfirmed: true));
    return {'started': true, 'total': missing.length};
  }

  Map<String, Object?> offloadCancel() {
    final o = _needOffload();
    if (!o.running) return {'cancelled': false};
    o.cancel();
    return {'cancelled': true};
  }

  Future<Map<String, Object?>> offloadAuto(Map<String, Object?> p) async {
    final on = p['on'];
    if (on is! bool) {
      throw const RpcException(
        RpcException.badArgs,
        'on must be true or false',
      );
    }
    final o = _needOffload();
    await o.setAuto(on);
    return {'autoEnabled': o.autoEnabled};
  }

  /// Settings → Database Management (the Mac asked the phone's
  /// confirmation) and Advanced → Cache (no confirmation on the phone).
  Future<Map<String, Object?>> runJob(Map<String, Object?> p) async {
    final j = jobs;
    final kind = p['kind'];
    if (j == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Maintenance is not available on this phone',
      );
    }
    if (kind is! String || !MaintenanceJobs.kinds.contains(kind)) {
      throw RpcException(RpcException.badArgs, 'Unknown maintenance job $kind');
    }
    if (MaintenanceJobs.databaseKinds.contains(kind)) {
      if (!j.databaseWritable) {
        throw const RpcException(
          RpcException.unavailable,
          'Library is not writable on the phone',
        );
      }
      if (library.analysis.running || library.scanning) {
        throw const RpcException(
          RpcException.conflict,
          'Wait for the scan or analysis on the phone to finish',
        );
      }
    }
    final r = await j.run(kind);
    if (!r.ok) throw RpcException(RpcException.internal, r.text);
    return {'message': r.text, 'totalTracks': library.total};
  }

  Future<Map<String, Object?>> rawRead() async {
    try {
      return {'text': splitProviderConfig(await config.readText()).config};
    } catch (_) {
      throw const RpcException(
        RpcException.internal,
        'Could not read portable TOML',
      );
    }
  }

  /// Edits the portable configuration. Provider credentials are entered
  /// through the dedicated settings and are never part of the raw RPC.
  Future<Map<String, Object?>> rawSave(Map<String, Object?> p) async {
    final text = p['text'];
    if (text is! String) {
      throw const RpcException(RpcException.badArgs, 'Missing text');
    }
    if (text.length > maxConfigBytes) {
      throw const RpcException(
        RpcException.badArgs,
        'config.toml is too large (256 KB at most)',
      );
    }
    try {
      final portable = splitProviderConfig(text);
      if (portable.credentials.isNotEmpty) {
        throw const RpcException(
          RpcException.badArgs,
          'Logins and keys are changed in their own settings, not here',
        );
      }
      await config.saveText(portable.config);
    } on TomlException {
      if (config.store.providerVault != null) {
        throw const RpcException(RpcException.badArgs, 'Invalid TOML');
      }
      await config.saveText(text);
      return {'saved': true, 'warning': 'Saved, but it is not valid TOML.'};
    }
    return {'saved': true};
  }
}
