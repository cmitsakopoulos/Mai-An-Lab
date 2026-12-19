import 'dart:async';
import 'dart:io';

/// The Bonjour service a Mac Companion advertises. iPhones browse for it:
/// iOS drops the UDP beacon unless an app holds Apple's multicast
/// entitlement, but browsing Bonjour needs none.
const bonjourType = '_maian._tcp';

final int _selfPid = pid;

typedef Spawn =
    Future<Process> Function(String executable, List<String> arguments);

/// Advertises this computer as [bonjourType] on [port] for as long as the
/// beacon runs, with the beacon's fields (service, name, ip, port, role) in
/// the TXT record. macOS has `dns-sd`; Linux uses `avahi-publish-service`
/// when Avahi is installed, and otherwise goes without (Android phones
/// still hear the UDP beacon).
///
/// The tools keep the service registered while they run, so a change of
/// address or role restarts them with the new TXT record.
class BonjourAdvert {
  BonjourAdvert({
    required this.name,
    required this.port,
    Spawn? spawn,
    String? os,
    int? parent,
    this.log,
  }) : _spawn = spawn ?? Process.start,
       _os = os ?? Platform.operatingSystem,
       pid = parent ?? _selfPid;

  /// The process the advert lives with: this one.
  final int pid;

  final String name;
  final int port;
  final void Function(String)? log;
  final Spawn _spawn;
  final String _os;

  Process? _proc;
  Map<String, String>? _txt;
  bool _stopped = false;
  bool _warned = false;

  /// The tool is missing: not tried again until the next start.
  bool _unavailable = false;

  /// A start in flight: the next beacon tick checks again.
  bool _busy = false;

  /// The TXT record now advertised (tests).
  Map<String, String>? get txt => _txt;
  bool get running => _proc != null;

  /// The command that advertises [txt] on this OS, or null when there is
  /// none.
  static List<String>? command(
    String os,
    String name,
    int port,
    Map<String, String> txt,
  ) {
    final record = [for (final e in txt.entries) '${e.key}=${e.value}'];
    return switch (os) {
      'macos' => [
        'dns-sd',
        '-R',
        name,
        bonjourType,
        'local',
        '$port',
        ...record,
      ],
      'linux' => [
        'avahi-publish-service',
        name,
        bonjourType,
        '$port',
        ...record,
      ],
      _ => null,
    };
  }

  /// `sh` arguments that run [cmd] for as long as process [parent] lives,
  /// so the service goes away with a Companion that was killed rather than
  /// quit, and stops [cmd] when the shell itself is stopped.
  static List<String> guarded(int parent, List<String> cmd) => [
    '-c',
    r'p=$1; shift; "$@" & c=$!; trap "kill $c 2>/dev/null; exit 0" TERM INT; '
        r'while kill -0 "$p" 2>/dev/null && kill -0 "$c" 2>/dev/null; '
        r'do sleep 1; done; kill "$c" 2>/dev/null; wait "$c"',
    'sh',
    '$parent',
    ...cmd,
  ];

  /// Advertise [txt], or keep advertising it when nothing changed.
  Future<void> update(Map<String, String> txt) async {
    if (_stopped || _unavailable || _busy) return;
    if (_proc != null && _sameAs(txt)) return;
    _txt = Map.of(txt);
    _kill();
    final cmd = command(_os, name, port, txt);
    if (cmd == null) return;
    _busy = true;
    try {
      final p = await _spawn('/bin/sh', guarded(pid, cmd));
      if (_stopped || !_sameAs(txt)) {
        p.kill();
        return;
      }
      _proc = p;
      // The tools print a line per event; nothing here needs them.
      p.stdout.drain<void>().ignore();
      p.stderr.drain<void>().ignore();
      unawaited(
        p.exitCode.then((code) {
          if (identical(_proc, p)) {
            _proc = null;
            // 127: the shell found no such tool (Linux without Avahi).
            if (code == 127) _unavailable = true;
            if (!_stopped) _warn('${cmd.first} exited with $code');
          }
        }),
      );
    } catch (e) {
      _unavailable = true;
      _warn('${cmd.first} is not available ($e)');
    } finally {
      _busy = false;
    }
  }

  void stop() {
    _stopped = true;
    _kill();
  }

  bool _sameAs(Map<String, String> txt) {
    final t = _txt;
    if (t == null || t.length != txt.length) return false;
    return txt.entries.every((e) => t[e.key] == e.value);
  }

  void _kill() {
    final p = _proc;
    _proc = null;
    p?.kill();
  }

  void _warn(String why) {
    if (_warned) return;
    _warned = true;
    log?.call(
      'Bonjour advertising is off: $why. iPhones can still connect '
      'with Find Mac, the pairing code or the address.',
    );
  }
}
