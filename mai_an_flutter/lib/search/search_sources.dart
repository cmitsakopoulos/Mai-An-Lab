import 'dart:async';

import 'package:flutter/foundation.dart';

import '../player/queue_store.dart';
import '../sources/source_config.dart';
import '../soulseek/soulseek_session.dart';
import '../settings/config_controller.dart';

const kMissingCredsHint = <String, String>{
  'soulseek': 'Soulseek is off. Turn it on in Settings → Account.',
};

/// Every online source Search knows. Qobuz and Deezer were removed in 5.3.
const kSearchSources = ['soulseek'];

/// Display name for a source key.
String sourceDisplayName(String source) => switch (source) {
  'soulseek' => 'Soulseek',
  _ =>
    source.isEmpty
        ? 'Source'
        : '${source[0].toUpperCase()}${source.substring(1)}',
};

/// Sources with usable settings: Soulseek once it is turned on and has a
/// login.
List<String> configuredSourcesFor(SourceConfig cfg) => [
  if (cfg.soulseek.usable) 'soulseek',
];

/// Human-readable reason [source] can't be searched yet, or null when ready.
String? missingCredentialsFor(String source, SourceConfig cfg) {
  final src = source.toLowerCase();
  if (configuredSourcesFor(cfg).contains(src)) return null;
  return kMissingCredsHint[src] ??
      '${src.isEmpty ? 'Source' : '${src[0].toUpperCase()}${src.substring(1)}'} is not configured.';
}

/// Which source Search uses, which ones it can offer and whether each is
/// ready (5.2 R2). The choice is kept in prefs (`search_source`).
class SearchSources extends ChangeNotifier {
  SearchSources({this.config, this.prefs, this.soulseek}) {
    final saved = prefs?['search_source'];
    if (saved is String && kSearchSources.contains(saved)) _selected = saved;
  }

  final ConfigController? config;
  final Prefs? prefs;

  /// The Soulseek session; null leaves Soulseek out of the switch.
  final SoulseekSession? soulseek;

  String _selected = 'soulseek';
  String get selected => _selected;
  String get label => sourceDisplayName(_selected);
  bool get isSoulseek => _selected == 'soulseek';

  SourceConfig get sourceConfig =>
      config?.config.sources ?? const SourceConfig();

  /// Soulseek is turned on in Settings and the app has a session for it.
  bool get soulseekAvailable => soulseek?.isIPhone == true
      ? soulseek!.iphoneMode != null
      : soulseek != null && sourceConfig.soulseek.usable;

  List<String> get configured => [if (soulseekAvailable) 'soulseek'];

  /// The sources the switch shows: Soulseek, once it is turned on.
  List<String> get switchable => [
    if (soulseekAvailable || soulseek?.isIPhone == true) 'soulseek',
  ];

  /// One line on whether [source] can search right now (the source menu).
  ({String text, bool ready}) status(String source) {
    if (source == 'soulseek') {
      final s = soulseek;
      if (s == null) return (text: 'Unavailable', ready: false);
      if (s.isIPhone && s.phase == SoulseekPhase.offline) {
        return s.iphoneMode == IPhoneSoulseekMode.direct && !s.kicked
            ? (text: 'Connects when you search', ready: true)
            : (text: 'Start session', ready: false);
      }
      return switch (s.phase) {
        SoulseekPhase.online => (text: 'Online', ready: true),
        SoulseekPhase.connecting => (text: 'Connecting…', ready: true),
        SoulseekPhase.draining => (text: 'Finishing downloads', ready: true),
        // Offline is the normal resting state; say it like the others.
        SoulseekPhase.offline => (text: 'Ready', ready: true),
      };
    }
    return (text: 'Unavailable', ready: false);
  }

  /// Switches to [source] when the switch offers it. Returns whether it
  /// changed.
  bool select(String source) {
    final src = source.toLowerCase();
    if (!switchable.contains(src) || src == _selected) return false;
    _set(src);
    return true;
  }

  /// After a settings change: moves off a source that can no longer be
  /// used. Returns whether it moved.
  bool syncToConfig() {
    // Soulseek is the only online source; a choice saved by an older
    // version (Qobuz or Deezer) moves to it.
    if (_selected != 'soulseek') {
      _set('soulseek');
      return true;
    }
    return false;
  }

  void _set(String src) {
    _selected = src;
    unawaited(prefs?.set('search_source', src));
    notifyListeners();
  }
}
