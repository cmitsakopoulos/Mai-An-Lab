import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:mai_an_core/sources/source_config.dart';

import '../data/library_repository.dart';
import '../settings/config_controller.dart';
import 'companion_client.dart';
import 'remote_link.dart' show SecretVault;

/// The phone's half of the household's logins (5.2 F11, D26).
///
/// The phone keeps its Qobuz, Deezer and Soulseek logins in its own
/// settings, as before. This brings them together with the household's
/// entries in the catalogue ([HouseholdLogins]): a login changed here goes
/// out to every device, one changed elsewhere replaces the one here
/// ([householdLoginStep]). The household key is kept in prefs, sealed by
/// the phone's Keystore, and traded with each Companion it connects to.
class HouseholdLoginBridge {
  HouseholdLoginBridge({
    required this.repository,
    required this.settings,
    required Object? Function(String) pref,
    required Future<void> Function(String, Object?) savePref,
    this.vault,
  }) : _pref = pref,
       _savePref = savePref;

  final LibraryRepository? Function() repository;
  final ConfigController settings;
  final Object? Function(String) _pref;
  final Future<void> Function(String, Object?) _savePref;

  /// Seals the key in prefs; null keeps it plain (tests, desktop).
  final SecretVault? vault;

  static const keyPref = 'household_key';
  static const markPref = 'household_login_marks';

  HouseholdKey? _key;
  bool _keyLoaded = false;

  /// The household key this phone holds, if any.
  Future<HouseholdKey?> key() async {
    if (_keyLoaded) return _key;
    final stored = _pref(keyPref);
    String? text;
    if (stored is String && stored.isNotEmpty) {
      try {
        text = vault == null ? stored : await vault!.open(stored);
      } catch (e) {
        debugPrint('household key: could not open (${e.runtimeType})');
      }
    }
    _key = HouseholdKey.decode(text);
    _keyLoaded = true;
    return _key;
  }

  /// The household key, made now if this phone never had one (naming the
  /// household for friends seals its identity under it).
  Future<HouseholdKey>? _creating;
  Future<HouseholdKey> ensureKey() =>
      _creating ??= _ensureKey().whenComplete(() => _creating = null);

  Future<HouseholdKey> _ensureKey() async {
    final k = await key();
    if (k != null) return k;
    if (_pref(keyPref) case final String handle when handle.isNotEmpty) {
      _keyLoaded = false;
      throw StateError('Stored household key unavailable');
    }
    final made = HouseholdKey.generate();
    await _keep(made);
    return made;
  }

  /// The key was traded for an older one: what else is sealed under the
  /// old one (the friend identity) follows.
  Future<void> Function(HouseholdKey from, HouseholdKey to)? onReseal;

  Future<void> _keep(HouseholdKey k) async {
    final text = k.encode();
    await _savePref(keyPref, vault == null ? text : await vault!.seal(text));
    _key = k;
    _keyLoaded = true;
  }

  /// This phone's own login for [source], from its settings (Soulseek's
  /// whether or not it is turned on). Null when incomplete.
  Map<String, Object?>? localLogin(String source) {
    final s = settings.config.sources;
    final raw = switch (source) {
      'qobuz' => <String, Object?>{
        'use_auth_token': s.qobuz.useAuthToken,
        'email_or_userid': s.qobuz.emailOrUserid,
        'password_or_token': s.qobuz.passwordOrToken,
        'app_id': s.qobuz.appId,
        'secrets': s.qobuz.secrets,
      },
      'deezer' => <String, Object?>{'arl': s.deezer.arl},
      'soulseek' => <String, Object?>{
        'username': s.soulseek.username,
        'password': s.soulseek.password,
        'listen_port': s.soulseek.listenPort,
        'upload_slots_wifi': s.soulseek.uploadSlotsWifi,
        'upload_slots_cellular': s.soulseek.uploadSlotsCellular,
      },
      _ => null,
    };
    return loginHash(source, raw) == null ? null : raw;
  }

  /// Writes the household's [login] for [source] into the settings; null
  /// clears it. Soulseek keeps this phone's port and slots, and stays on or
  /// off as it was.
  Future<bool> _apply(String source, Map<String, Object?>? login) =>
      settings.update(switch (source) {
        'qobuz' => {
          'qobuz': {
            'use_auth_token': ?login?['use_auth_token'],
            'email_or_userid': login?['email_or_userid'] ?? '',
            'password_or_token': login?['password_or_token'] ?? '',
            if (login != null) ...{
              'app_id': switch (login['app_id']) {
                final String id when id.trim().isNotEmpty => id,
                _ => kQobuzDefaultAppId,
              },
              'secrets': switch (login['secrets']) {
                final List<Object?> l when l.isNotEmpty => l,
                _ => [kQobuzDefaultSecret],
              },
            },
          },
        },
        'deezer' => {
          'deezer': {'arl': login?['arl'] ?? ''},
        },
        _ => {
          'soulseek': {
            'username': login?['username'] ?? '',
            'password': login?['password'] ?? '',
          },
        },
      });

  Map<String, LoginMark> _marks() {
    final v = _pref(markPref);
    return {
      if (v is Map)
        for (final e in v.entries) '${e.key}': ?LoginMark.fromJson(e.value),
    };
  }

  bool _running = false;
  bool _again = false;

  /// One pass over the three sources. Runs at start, after each sync round
  /// and when the settings change; one at a time.
  Future<void> reconcile() async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        await _reconcileOnce();
      } while (_again);
    } catch (e) {
      debugPrint('household logins: ${e.runtimeType}');
    } finally {
      _running = false;
    }
  }

  Future<void> _reconcileOnce() async {
    final repo = repository();
    if (repo == null || !repo.writable) return;
    var k = await key();
    final cells = await repo.householdLoginCells(k?.encode());
    final marks = _marks();
    var changed = false;
    for (final source in HouseholdLogins.sources) {
      final local = localLogin(source);
      final localHash = loginHash(source, local);
      final c = cells[source];
      final cell = c is Map
          ? HouseholdLoginCell(
              source: source,
              clock: '${c['clock']}',
              origin: '${c['origin']}',
              keyId: c['removed'] == true ? null : '',
              sealed: c['removed'] == true ? null : '',
            )
          : null;
      final opened = c is Map && c['login'] is Map
          ? (c['login'] as Map).cast<String, Object?>()
          : null;
      final step = householdLoginStep(
        localHash: localHash,
        last: marks[source],
        cell: cell,
        cellHash: loginHash(source, opened),
      );
      switch (step) {
        case LoginStep.wait:
          continue;
        case LoginStep.nothing:
          if (marks[source]?.hash == localHash &&
              marks[source]?.clock == cell?.clock) {
            continue;
          }
          marks[source] = LoginMark(hash: localHash, clock: cell?.clock);
        case LoginStep.publish:
          k ??= await ensureKey();
          final clock = await repo.householdLoginWrite(
            source,
            local,
            k.encode(),
          );
          marks[source] = LoginMark(hash: localHash, clock: clock);
        case LoginStep.apply:
        case LoginStep.remove:
          if (!await _apply(source, step == LoginStep.apply ? opened : null)) {
            continue;
          }
          marks[source] = LoginMark(
            hash: loginHash(source, localLogin(source)),
            clock: cell?.clock,
          );
      }
      changed = true;
    }
    if (changed) {
      await _savePref(markPref, {
        for (final e in marks.entries) e.key: e.value.toJson(),
      });
    }
  }

  /// Trades household keys with the Companion behind [c] (`POST
  /// /api/v1/household-key`): both keep the older one, and what this
  /// phone could open with the one it gives up is sealed again. A server,
  /// or an older Companion, answers no; nothing changes then.
  Future<void> meet(CompanionClient c) async {
    final token = c.authToken;
    if (token == null || token.isEmpty) return;
    final mine = await key();
    final answer = await c.householdKey(mine?.wrapFor(token));
    if (answer == null) return;
    final theirs = HouseholdKey.unwrap(answer, token);
    if (theirs == null) return;
    if (mine == null) {
      await _keep(theirs);
    } else if (theirs.id != mine.id) {
      final kept = HouseholdKey.keep(mine, theirs);
      if (kept.id != mine.id) {
        final repo = repository();
        if (repo != null && repo.writable) {
          await repo.householdLoginReseal(mine.encode(), kept.encode());
        }
        await _keep(kept);
        await onReseal?.call(mine, kept);
      }
    }
    await reconcile();
  }
}
