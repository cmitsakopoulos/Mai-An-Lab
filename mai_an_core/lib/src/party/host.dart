import 'room.dart';
import 'web.dart';

/// A device's party (PLAN_FRIENDS F5), for the phone and the Companion
/// alike: starts and ends it, serves its page through [web], and answers
/// the host page's actions. Only a device that plays hosts one; the server
/// never does.
class PartyHost {
  PartyHost(this.lib, {required this.name, int Function()? nowMs})
    : _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final PartyLibrary lib;

  /// This device's name, on the guest page.
  String name;
  final int Function() _now;

  PartyRoom? _room;
  late final web = PartyWeb(() => _room, nowMs: _now);

  /// The guest page's address and its QR code, once known.
  String? url;
  String? svg;

  /// Called when something the host shows changed.
  void Function()? onChange;

  /// The party on now; null when there is none or it ran out.
  PartyRoom? get room {
    final r = _room;
    return r == null || r.ended ? null : r;
  }

  bool get on => room != null;

  /// Starts a party lasting [hours] (1–12), in place of any before it.
  PartyRoom start({int hours = 4, PartyRules rules = const PartyRules()}) {
    _room?.end();
    final r = _room = PartyRoom(
      token: newPartyToken(),
      lib: lib,
      host: name,
      rules: rules,
      endsAt: _now() + hours.clamp(1, 12) * 3600 * 1000,
      nowMs: _now,
    )..onChange = () => onChange?.call();
    url = null;
    svg = null;
    onChange?.call();
    return r;
  }

  /// Ends the party: its link stops working at once.
  void stop() {
    if (_room == null) return;
    _room!.end();
    _room = null;
    url = null;
    svg = null;
    onChange?.call();
  }

  /// True once, when a party has just run out (the host then says so).
  bool expired() {
    final r = _room;
    if (r == null || !r.ended) return false;
    stop();
    return true;
  }

  /// A host page's action: `start {hours, add, skip, per_guest}`, `stop`,
  /// `rules {add, skip, per_guest}`, `remove {guest}`, `longer {hours}`.
  /// Returns the new [toJson].
  Map<String, Object?> action(String action, Map<String, Object?> a) {
    int hours() => ((a['hours'] as num?)?.toInt() ?? 4).clamp(1, 12);
    switch (action) {
      case 'start':
        start(hours: hours(), rules: PartyRules.fromJson(a));
      case 'stop':
        stop();
      case 'rules':
        _need().setRules(PartyRules.fromJson(a));
      case 'remove':
        final g = a['guest'];
        if (g is String) _need().remove(g);
      case 'longer':
        final r = _need();
        r.endsAt = r.endsAt + hours() * 3600 * 1000;
        onChange?.call();
      default:
        throw PartyRefused('Unknown party action: $action', 404);
    }
    return toJson();
  }

  PartyRoom _need() =>
      room ?? (throw const PartyRefused('There is no party on', 409));

  Map<String, Object?> toJson() {
    final r = room;
    if (r == null) return {'on': false};
    return {'on': true, 'url': url, 'svg': svg, 'rev': r.rev, ...r.hostJson()};
  }
}
