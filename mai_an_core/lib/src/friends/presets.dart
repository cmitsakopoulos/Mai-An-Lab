import 'protocol.dart';
import 'store.dart';

/// Sharing your own work (PLAN_FRIENDS F7): EQ and Punch presets, sent to a
/// friend like a song card and saved or used on their side. Only names and
/// numbers: never a file, a path or a device name. Smart rules and seed walks
/// go as shared playlists (F3), notes as song cards (F2).

/// Kinds of preset.
abstract final class PresetKind {
  static const eq = 'eq';
  static const punch = 'punch';
  static const all = {eq, punch};
}

/// Longest preset name, the phone's limit.
const kPresetNameMax = 80;

/// Longest note on a preset, like a song card's.
const kPresetNoteMax = 500;

/// EQ bands and their gain limit (dB), as the phone's EQ has them.
const kPresetEqBands = 10;
const kPresetEqMaxDb = 12.0;

/// Each Punch number's range, the phone's sliders'.
const kPresetPunchRanges = <String, (double, double)>{
  'attack_ms': (0.5, 50),
  'release_ms': (5, 500),
  'memory_ms': (50, 5000),
  'smooth_ms': (0.5, 30),
  'max_boost_db': (0, 15),
  'floor_db': (-80, -20),
  'output_db': (-12, 3),
  'ceiling_db': (-6, 0),
  'limiter_release_ms': (10, 500),
};

/// Newer Punch numbers: kept when a preset has them, and a preset from an
/// older app that has none is still a preset.
const kPresetPunchOptional = <String, (double, double)>{
  'headroom_db': (0, 6),
  'ease': (0, 1),
};
const kPresetPunchAmounts = (-1.0, 1.5);
const kPresetPunchCrossovers = (30.0, 12000.0);

/// One preset: an EQ curve ([gains]) or Punch settings ([punch]).
class SoundPreset {
  const SoundPreset._(
    this.kind,
    this.name, {
    this.note,
    this.gains,
    this.punch,
  });

  final String kind;
  final String name;
  final String? note;

  /// EQ: [kPresetEqBands] gains in dB.
  final List<double>? gains;

  /// Punch: the `[punch]` numbers, crossovers and amounts.
  final Map<String, Object>? punch;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'name': name,
    if (note != null) 'note': note,
    if (gains != null) 'gains': gains,
    if (punch != null) 'punch': punch,
  };

  static double? _num(Object? v, double lo, double hi) =>
      v is num && v.isFinite ? v.toDouble().clamp(lo, hi) : null;

  /// Strict: unknown fields dropped, numbers forced into range, names and
  /// notes trimmed and capped. Null when it isn't a preset.
  static SoundPreset? fromJson(Object? v) {
    if (v is! Map) return null;
    final kind = v['kind'];
    if (kind is! String || !PresetKind.all.contains(kind)) return null;
    final n = v['name'];
    var name = n is String ? n.trim() : '';
    if (name.isEmpty) return null;
    if (name.length > kPresetNameMax) name = name.substring(0, kPresetNameMax);
    final t = v['note'];
    var note = t is String ? t.trim() : null;
    if (note != null && note.isEmpty) note = null;
    if (note != null && note.length > kPresetNoteMax) {
      note = note.substring(0, kPresetNoteMax);
    }
    if (kind == PresetKind.eq) {
      final g = v['gains'];
      if (g is! List || g.length != kPresetEqBands) return null;
      final gains = <double>[];
      for (final x in g) {
        final d = _num(x, -kPresetEqMaxDb, kPresetEqMaxDb);
        if (d == null) return null;
        gains.add(d);
      }
      return SoundPreset._(kind, name, note: note, gains: gains);
    }
    final p = v['punch'];
    if (p is! Map) return null;
    final out = <String, Object>{};
    for (final e in kPresetPunchRanges.entries) {
      final d = _num(p[e.key], e.value.$1, e.value.$2);
      if (d == null) return null;
      out[e.key] = d;
    }
    for (final e in kPresetPunchOptional.entries) {
      final d = _num(p[e.key], e.value.$1, e.value.$2);
      if (d != null) out[e.key] = d;
    }
    final c = p['crossovers_hz'], a = p['amounts'];
    if (c is! List || c.isEmpty || c.length > 7) return null;
    if (a is! List || a.length != c.length + 1) return null;
    final cross = <double>[], amounts = <double>[];
    for (final x in c) {
      final d = _num(x, kPresetPunchCrossovers.$1, kPresetPunchCrossovers.$2);
      if (d == null) return null;
      cross.add(d);
    }
    cross.sort();
    for (var i = 1; i < cross.length; i++) {
      if (cross[i] < cross[i - 1] * 1.25 * (1 - 1e-6)) return null;
    }
    for (final x in a) {
      final d = _num(x, kPresetPunchAmounts.$1, kPresetPunchAmounts.$2);
      if (d == null) return null;
      amounts.add(d);
    }
    out['crossovers_hz'] = cross;
    out['amounts'] = amounts;
    return SoundPreset._(kind, name, note: note, punch: out);
  }
}

/// What this household can send, from the phone's `dsp.state` ([state]):
/// its own EQ and Punch presets, the EQ as it is when it was moved by hand,
/// and the Punch settings. Built-in EQ presets are left out: friends have
/// them.
List<Map<String, Object?>> sendablePresets(Map<String, Object?> state) {
  final out = <Map<String, Object?>>[];
  final eq = state['eq'];
  if (eq is Map) {
    final custom = eq['customPresets'];
    if (custom is Map) {
      for (final e in custom.entries) {
        final p = SoundPreset.fromJson({
          'kind': PresetKind.eq,
          'name': '${e.key}',
          'gains': e.value,
        });
        if (p != null) out.add(p.toJson());
      }
    }
    if (eq['activePreset'] == 'Custom') {
      final p = SoundPreset.fromJson({
        'kind': PresetKind.eq,
        'name': 'My EQ',
        'gains': eq['gains'],
      });
      if (p != null) out.add(p.toJson());
    }
  }
  final punch = state['punch'];
  if (punch is Map) {
    final name = punch['preset'];
    final own = punch['customPresets'];
    if (own is Map) {
      for (final e in own.entries) {
        if (e.key == name) continue; // Sent below, as it is now.
        final p = SoundPreset.fromJson({
          'kind': PresetKind.punch,
          'name': '${e.key}',
          'punch': e.value,
        });
        if (p != null) out.add(p.toJson());
      }
    }
    final p = SoundPreset.fromJson({
      'kind': PresetKind.punch,
      'name': name is String && name != 'Custom' ? name : 'My Punch',
      'punch': punch,
    });
    if (p != null) out.add(p.toJson());
  }
  return out;
}

/// The presets side of the friends store: received and sent, as the
/// Presets sheet shows them.
class FriendPresets {
  FriendPresets(this.store);
  final FriendStore store;

  static SoundPreset? of(FriendMessageRecord m) =>
      m.type == FriendType.preset ? SoundPreset.fromJson(m.body) : null;

  /// Keeps a preset that came from [f]. Returns false for a repeat.
  bool receive(FriendRecord f, String id, SoundPreset p) =>
      store.receive(f.identity, FriendType.preset, id, p.toJson());

  /// Queues [preset] (its JSON, checked here) for each of [friends].
  /// Throws [StateError] when it isn't a preset or a friend isn't there.
  List<FriendMessageRecord> queue(
    List<String> friends,
    Map<String, Object?> preset,
  ) {
    final p = SoundPreset.fromJson(preset);
    if (p == null) throw StateError("That preset can't be sent");
    final who = <FriendRecord>[];
    for (final id in friends.toSet()) {
      final f = store.friend(id);
      if (f == null || !f.isFriend) throw StateError('Not a friend');
      who.add(f);
    }
    if (who.isEmpty) throw StateError('Pick a friend');
    return [
      for (final f in who)
        store.queue(f.identity, FriendType.preset, p.toJson()),
    ];
  }

  List<FriendMessageRecord> get _incoming => [
    for (final m in store.messages(outgoing: false))
      if (m.type == FriendType.preset) m,
  ];

  int get unread => _incoming.where((m) => !m.read).length;

  /// Received presets, newest first.
  List<Map<String, Object?>> inbox({int limit = 100}) {
    final names = {for (final f in store.friends) f.identity: f.name};
    return [
      for (final m in _incoming.take(limit))
        if (of(m) case final p?)
          {
            'key': m.key,
            'friend': m.friend,
            'from': names[m.friend] ?? 'A former friend',
            'at': m.at,
            'read': m.read,
            ...p.toJson(),
          },
    ];
  }

  /// Presets this household sent, newest first, with how they went.
  List<Map<String, Object?>> sent({int limit = 50}) {
    final names = {for (final f in store.friends) f.identity: f.name};
    return [
      for (final m in store.messages(outgoing: true))
        if (m.type == FriendType.preset)
          if (of(m) case final p?)
            {
              'key': m.key,
              'friend': m.friend,
              'to': names[m.friend] ?? 'A former friend',
              'at': m.at,
              'kind': p.kind,
              'name': p.name,
              'state': m.delivered
                  ? 'delivered'
                  : m.refused != null
                  ? 'refused'
                  : 'waiting',
            },
    ].take(limit).toList();
  }

  FriendMessageRecord? _find(String key) {
    for (final m in store.messages()) {
      if (m.key == key && m.type == FriendType.preset) return m;
    }
    return null;
  }

  void markRead(String key) {
    final m = _find(key);
    if (m != null && !m.outgoing && !m.read) store.markRead(m);
  }

  void markAllRead() {
    for (final m in _incoming.where((m) => !m.read)) {
      store.markRead(m);
    }
  }

  void delete(String key) {
    final m = _find(key);
    if (m != null) store.deleteMessage(m);
  }
}
