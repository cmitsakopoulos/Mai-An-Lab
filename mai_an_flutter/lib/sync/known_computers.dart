import 'dart:convert';

/// One computer this phone is paired with (5.0 C.4).
class KnownComputer {
  KnownComputer({
    required this.token,
    required this.name,
    this.uid = '',
    this.host = '',
    this.port = 8945,
    this.p2pMac = '',
    this.p2pRelay = '',
    this.last = 0,
    this.paired = 0,
    this.role = '',
  });

  factory KnownComputer.fromJson(Map<String, Object?> j) => KnownComputer(
    token: '${j['token'] ?? ''}',
    name: '${j['name'] ?? ''}',
    uid: '${j['uid'] ?? ''}',
    host: '${j['host'] ?? ''}',
    port: (j['port'] as num?)?.toInt() ?? 8945,
    p2pMac: '${j['p2p_mac'] ?? ''}',
    p2pRelay: '${j['p2p_relay'] ?? ''}',
    last: (j['last'] as num?)?.toInt() ?? 0,
    paired: (j['paired'] as num?)?.toInt() ?? 0,
    role: '${j['role'] ?? ''}',
  );

  /// Its key for this phone: it names the computer here.
  final String token;
  final String name;

  /// Its catalogue id, when pairing said it (5.0 computers do).
  final String uid;
  final String host;
  final int port;

  /// The remote link's id for it, and its own relay ('' for n0's).
  final String p2pMac, p2pRelay;

  /// When the phone last connected to it (ms since the epoch).
  final int last;

  /// When the phone was paired with it (ms), 0 when that was before 5.3: a
  /// computer forgotten before this is back, one forgotten after it is not.
  final int paired;

  /// `companion` or `server` as it last said (5.0 D2.2); '' before then.
  final String role;

  bool get isServer => role == 'server';

  KnownComputer copyWith({
    String? name,
    String? uid,
    String? host,
    int? port,
    String? p2pMac,
    String? p2pRelay,
    int? last,
    int? paired,
    String? role,
  }) => KnownComputer(
    token: token,
    name: name ?? this.name,
    uid: uid ?? this.uid,
    host: host ?? this.host,
    port: port ?? this.port,
    p2pMac: p2pMac ?? this.p2pMac,
    p2pRelay: p2pRelay ?? this.p2pRelay,
    last: last ?? this.last,
    paired: paired ?? this.paired,
    role: role ?? this.role,
  );

  Map<String, Object?> toJson() => {
    'token': token,
    'name': name,
    'uid': uid,
    'host': host,
    'port': port,
    'p2p_mac': p2pMac,
    'p2p_relay': p2pRelay,
    'last': last,
    if (paired > 0) 'paired': paired,
    if (role.isNotEmpty) 'role': role,
  };
}

/// The computers this phone is paired with, kept as JSON in one pref
/// (`companion_known`), last used first.
///
/// The one in use stays where it always was (`companion_paired_*`,
/// `companion_p2p_mac`), so the rest of the link does not change: this
/// list remembers it whenever it connects, and puts another in its place
/// when the phone moves to that one.
class KnownComputers {
  KnownComputers(this._read, this._write);

  final Object? Function() _read;
  final Future<void> Function(String) _write;

  static const pref = 'companion_known';

  List<KnownComputer> get all {
    final v = _read();
    if (v is! String || v.isEmpty) return const [];
    try {
      final list = jsonDecode(v);
      if (list is! List) return const [];
      final out = [
        for (final e in list)
          if (e is Map) KnownComputer.fromJson(e.cast<String, Object?>()),
      ]..removeWhere((c) => c.token.isEmpty);
      out.sort((a, b) => b.last.compareTo(a.last));
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save(List<KnownComputer> list) =>
      _write(jsonEncode([for (final c in list) c.toJson()]));

  KnownComputer? byToken(String token) {
    for (final c in all) {
      if (c.token == token) return c;
    }
    return null;
  }

  /// Remembers [c]: the same computer (same key, or same catalogue id: it
  /// was paired again) is replaced, keeping what [c] doesn't say.
  Future<void> remember(KnownComputer c) async {
    final list = all.toList();
    final i = list.indexWhere(
      (k) => k.token == c.token || (c.uid.isNotEmpty && k.uid == c.uid),
    );
    if (i >= 0) {
      final old = list.removeAt(i);
      c = KnownComputer(
        token: c.token,
        name: c.name.isEmpty ? old.name : c.name,
        uid: c.uid.isEmpty ? old.uid : c.uid,
        host: c.host.isEmpty ? old.host : c.host,
        port: c.port,
        p2pMac: c.p2pMac.isEmpty ? old.p2pMac : c.p2pMac,
        p2pRelay: c.p2pMac.isEmpty ? old.p2pRelay : c.p2pRelay,
        last: c.last == 0 ? old.last : c.last,
        paired: c.paired == 0 ? old.paired : c.paired,
        role: c.role.isEmpty ? old.role : c.role,
      );
    }
    list.add(c);
    await _save(list);
  }

  /// Forgets the computer with [token]; whether it was known.
  Future<bool> forget(String token) async {
    final list = all.toList();
    final n = list.length;
    list.removeWhere((c) => c.token == token);
    if (list.length == n) return false;
    await _save(list);
    return true;
  }

  /// Every known computer but the one with [token], last used first.
  List<KnownComputer> others(String? token) => [
    for (final c in all)
      if (c.token != token) c,
  ];
}

/// The order the phone tries its computers in (5.0 D2.2): the one the user
/// pinned, then servers, then the one in use, then the rest, last used
/// first. Any of them will do for syncing; the server is simply the one
/// that is always on.
List<KnownComputer> rankComputers(
  List<KnownComputer> all, {
  String? pinned,
  String? inUse,
}) {
  int rank(KnownComputer c) {
    if (pinned != null && pinned.isNotEmpty && c.token == pinned) return 0;
    if (c.isServer) return 1;
    if (c.token == inUse) return 2;
    return 3;
  }

  return all.toList()..sort((a, b) {
    final r = rank(a).compareTo(rank(b));
    return r != 0 ? r : b.last.compareTo(a.last);
  });
}
