import 'dart:async';

import 'package:flutter/foundation.dart';

import '../player/queue_store.dart';
import '../sources/source_config.dart';
import '../soulseek/soulseek_session.dart';
import '../settings/config_controller.dart';

const kMissingCredsHint = <String, String>{
  'qobuz': 'Qobuz credentials not set. Add your User ID and token in Settings.',
  'deezer': 'Deezer ARL cookie not set. Add it in Settings.',
  'soulseek': 'Soulseek is off. Turn it on in Settings → Account.',
};

/// Every source the search switch knows, in pill order.
const kSearchSources = ['qobuz', 'deezer', 'soulseek'];

/// Display name for a source key.
String sourceDisplayName(String source) => switch (source) {
  'qobuz' => 'Qobuz',
  'deezer' => 'Deezer',
  'soulseek' => 'Soulseek',
  _ =>
    source.isEmpty
        ? 'Source'
        : '${source[0].toUpperCase()}${source.substring(1)}',
};

/// `search.py` `_configured_sources`: sources with usable credentials, in
/// pill order.
List<String> configuredSourcesFor(SourceConfig cfg) {
  final out = <String>[];
  if (cfg.qobuz.emailOrUserid.trim().isNotEmpty &&
      cfg.qobuz.passwordOrToken.trim().isNotEmpty) {
    out.add('qobuz');
  }
  if (cfg.deezer.arl.trim().isNotEmpty) {
    out.add('deezer');
  }
  return out;
}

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

  String _selected = 'qobuz';
  String get selected => _selected;
  String get label => sourceDisplayName(_selected);
  bool get isSoulseek => _selected == 'soulseek';

  SourceConfig get sourceConfig =>
      config?.config.sources ?? const SourceConfig();

  /// Soulseek is turned on in Settings and the app has a session for it.
  bool get soulseekAvailable => soulseek?.isIPhone == true
      ? soulseek!.iphoneMode != null
      : soulseek != null && sourceConfig.soulseek.usable;

  List<String> get configured => [
    ...configuredSourcesFor(sourceConfig),
    if (soulseekAvailable) 'soulseek',
  ];

  /// The pills the switch shows: Qobuz and Deezer always, Soulseek only
  /// once it is turned on.
  List<String> get switchable => [
    'qobuz',
    'deezer',
    if (soulseekAvailable || soulseek?.isIPhone == true) 'soulseek',
  ];

  /// One line on whether [source] can search right now (the source menu).
  ({String text, bool ready}) status(String source) {
    if (source == 'soulseek') {
      final s = soulseek;
      if (s == null) return (text: 'Unavailable', ready: false);
      if (s.isIPhone && s.phase == SoulseekPhase.offline) {
        // A submitted search starts the selected route, except after a
        // second login elsewhere: that takes Start session.
        return s.iphoneMode == null || s.kicked
            ? (text: 'Start session', ready: false)
            : (text: 'Connects when you search', ready: true);
      }
      return switch (s.phase) {
        SoulseekPhase.online => (text: 'Online', ready: true),
        SoulseekPhase.connecting => (text: 'Connecting…', ready: true),
        SoulseekPhase.draining => (text: 'Finishing downloads', ready: true),
        // Offline is the normal resting state; say it like the others.
        SoulseekPhase.offline => (text: 'Ready', ready: true),
      };
    }
    return configuredSourcesFor(sourceConfig).contains(source)
        ? (text: 'Ready', ready: true)
        : (text: 'Not set up · add your account in Settings', ready: false);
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
    final configured = this.configured;
    if (configured.isNotEmpty && !configured.contains(_selected)) {
      _set(configured.first);
      return true;
    }
    if (!switchable.contains(_selected)) {
      // Soulseek was turned off and nothing else is set up: back to the
      // default pill rather than a source that is no longer shown.
      _set('qobuz');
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
