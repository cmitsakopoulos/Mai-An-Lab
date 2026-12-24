// Two Companions on one Mac — real-iroh Friends end-to-end verification
// (PLAN_FRIENDS §12.2 / STUDY.md Test Strategy #4).
//
// Runs two isolated CompanionServer + UiServer instances with fresh generated
// identities and temp homes using the real `maian_p2p` library (`relay_only` on
// by default, over n0 relays or an optional `--relay=<url>` loopback relay).
//
// Usage (from mai_an_mac/):
//   dart run tool/two_companions_friends.dart [--relay=http://127.0.0.1:38453]
//                                             [--lib=../maian_p2p/target/release/libmaian_p2p.dylib]
//                                             [--serve]
//
// Default mode runs the automated end-to-end P1+P2 verification:
//   1. Persistent 7-day labeled invite (4-field link, relay-only iroh endpoint)
//   2. Offline-then-online `add_request` (saved as `waiting_peer`, never dropped,
//      retried when inviter returns from persisted catalogue cells -> `pendingIn`
//      with matching safety code)
//   3. Offline-then-online `add_accept` (queued in outbox while requester is
//      offline, delivered over real iroh when requester returns -> both `friend`)
//   4. Persistent invite auto-done on accept + revoke of a second invite
//   5. Listening along: join, the song and place that come, pause, the next
//      song, leaving
//   6. Chat both ways with nobody ticking, how long each step takes, and a
//      message to a friend who is away and comes back
//
// With `--serve`, keeps both Companions alive with their UI URLs printed until
// Ctrl-C so you can inspect the Friends pages in a browser.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show FileFacts;
import 'package:mai_an_core/friends.dart'
    show FriendInvite, ListenOrder, ListenOrderKind, PlayerNow;

import '../src/home.dart';
import '../src/os/os.dart';
import '../src/server.dart';
import '../src/ui_server.dart';

class _Companion {
  _Companion(this.label, this.srv, this.ui);
  final String label;
  final CompanionServer srv;
  final UiServer ui;

  String get uiUrl => 'http://127.0.0.1:${ui.port}';

  Future<Map<String, Object?>> api(
    String action, [
    Map<String, Object?>? body,
  ]) async {
    final c = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final path = '/api/friends${action.isEmpty ? '' : '/$action'}';
      final uri = Uri.parse('$uiUrl$path');
      final req = body == null ? await c.getUrl(uri) : await c.postUrl(uri);
      req.headers.set('x-maian', '1');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      final text = await utf8.decodeStream(res);
      if (res.statusCode != 200) {
        throw StateError('$label $path -> HTTP ${res.statusCode}: $text');
      }
      return (jsonDecode(text) as Map).cast<String, Object?>();
    } finally {
      c.close(force: true);
    }
  }

  Future<Map<String, Object?>> waitOnline({
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final deadline = DateTime.now().add(timeout);
    Map<String, Object?> last = const {};
    while (DateTime.now().isBefore(deadline)) {
      await srv.friends.tick();
      last = await api('');
      final ep = (last['endpoint'] as Map?) ?? const {};
      if (last['running'] == true && ep['online'] == true) {
        return last;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    throw StateError(
      '$label friend endpoint did not come online within '
      '${timeout.inSeconds}s (last=${jsonEncode(last['endpoint'])})',
    );
  }

  Future<void> stop() async {
    await ui.stop();
    await srv.stop();
  }
}

void _expect(bool condition, String message) {
  if (!condition) throw StateError('FAIL: $message');
}

String _resolveLib(String? explicit) {
  if (explicit != null && explicit.isNotEmpty) {
    final f = File(explicit);
    if (!f.existsSync()) {
      throw StateError('maian_p2p library not found at ${f.absolute.path}');
    }
    return f.absolute.path;
  }
  final name = HostOs.current.sharedLib('maian_p2p');
  final scriptDir = File(Platform.script.toFilePath()).parent;
  final candidates = [
    File('${scriptDir.parent.parent.path}/maian_p2p/target/release/$name'),
    File('maian_p2p/target/release/$name'),
    File('../maian_p2p/target/release/$name'),
  ];
  for (final c in candidates) {
    if (c.existsSync()) return c.absolute.path;
  }
  throw StateError(
    '$name not found. Build maian_p2p (`cargo build --release`) or pass --lib=<path>.',
  );
}

Future<_Companion> _startCompanion(
  Directory root,
  String name, {
  required String libPath,
  String? relayUrl,
}) async {
  final home = MaiAnHome('${root.path}/$name');
  final settings = Settings.load(home);
  if (relayUrl != null && relayUrl.isNotEmpty) {
    settings.set('p2p_relay', relayUrl);
  }
  final srv = CompanionServer(
    home: home,
    settings: settings,
    port: 0,
    pin: '4821',
    deviceName: '$name Mac',
    trustLoopback: false,
    beaconUdpPort: 0,
    beaconTargets: const [],
    p2pLibraries: [libPath],
  )..notifier = (_, _) {};
  await srv.start();
  final ui = UiServer(srv, port: 0);
  await ui.start();
  srv.home.catalogue; // Open SQLite catalogue so FriendsHost activates.
  await srv.friends.tick();
  return _Companion(name, srv, ui);
}

Future<void> main(List<String> args) async {
  String? relayUrl;
  String? libArg;
  var serve = false;
  for (final a in args) {
    if (a.startsWith('--relay=')) {
      relayUrl = a.substring('--relay='.length).trim();
    } else if (a.startsWith('--lib=')) {
      libArg = a.substring('--lib='.length).trim();
    } else if (a == '--serve') {
      serve = true;
    } else if (a == '--help' || a == '-h') {
      stdout.writeln(
        'Usage: dart run tool/two_companions_friends.dart '
        '[--relay=URL] [--lib=PATH] [--serve]',
      );
      exit(0);
    }
  }

  final libPath = _resolveLib(libArg);
  final tmp = Directory.systemTemp.createTempSync('maian_two_companions_');
  _Companion? alice;
  _Companion? bob;

  try {
    stdout.writeln('Library: $libPath');
    stdout.writeln(
      'Relay:   ${relayUrl ?? 'n0 public relays (relay-only default)'}',
    );
    stdout.writeln('Temp:    ${tmp.path}');

    alice = await _startCompanion(
      tmp,
      'alice',
      libPath: libPath,
      relayUrl: relayUrl,
    );
    bob = await _startCompanion(
      tmp,
      'bob',
      libPath: libPath,
      relayUrl: relayUrl,
    );

    // 1. Name both households with fresh identities.
    final aNamed = await alice.api('name', {'name': 'Alice House'});
    final bNamed = await bob.api('name', {'name': 'Bob House'});
    final aliceId = aNamed['identity'] as String?;
    final bobId = bNamed['identity'] as String?;
    _expect(
      aliceId != null && bobId != null && aliceId != bobId,
      'expected distinct fresh household identities',
    );
    _expect(aNamed['relay_only'] == true, 'Alice relay_only should be true');
    _expect(bNamed['relay_only'] == true, 'Bob relay_only should be true');
    stdout.writeln(
      'Step 1 OK: named Alice (${aliceId!.substring(0, 12)}…) and '
      'Bob (${bobId!.substring(0, 12)}…), relay_only=true',
    );

    // 2. Alice creates a persistent 7-day labeled invite and comes online.
    final invRes = await alice.api('invite', {
      'ttl_days': 7,
      'label': 'For Bob',
    });
    final link = invRes['link'] as String?;
    _expect(link != null && link.startsWith('maian://friend?'), 'valid link');
    final parsed = FriendInvite.parse(link!);
    _expect(parsed != null, 'link parses with FriendInvite.parse');
    _expect(parsed!.token.length == 32, 'persistent invite uses 32-hex token');
    final uri = Uri.parse(link);
    _expect(
      uri.queryParameters.length == 4,
      'link preserves 4-field b44-compatible shape',
    );

    final aOnline = await alice.waitOnline();
    final aRelay = (aOnline['endpoint'] as Map)['home_relay'];
    stdout.writeln(
      'Step 2 OK: persistent invite created (4-field, 32-hex); '
      'Alice online via $aRelay',
    );

    // 3. Offline-then-online add_request: take Alice offline first.
    await alice.srv.friends.stop();
    stdout.writeln(
      'Step 3a: Alice friend endpoint stopped (offline); Bob adding link…',
    );
    final addRes = await bob.api('add', {'link': link});
    _expect(addRes['added'] == 'Alice House', 'Bob saved Alice House');
    _expect(addRes['mutual'] == false, 'not mutual yet');

    final bobWaiting = (await bob.api(''))['friends']! as List;
    _expect(bobWaiting.length == 1, 'Bob kept pendingOut record');
    final bobRow = (bobWaiting.single as Map).cast<String, Object?>();
    _expect(bobRow['state'] == 'pendingOut', 'Bob state is pendingOut');
    // Alice's own server brings her link back by itself after a few seconds,
    // so another try may already have reached her.
    _expect(
      const {
        'waiting_peer',
        'waiting_accept',
      }.contains(bobRow['pending_status']),
      'Bob is waiting (status=${bobRow['pending_status']})',
    );
    _expect(
      addRes['delivered'] == (bobRow['pending_status'] == 'waiting_accept'),
      'what the page was told is how it stands',
    );
    stdout.writeln(
      'Step 3b OK: Bob queued pendingOut (${bobRow['pending_status']}, '
      'last_error=${(bobRow['ask'] as Map?)?['last_error']})',
    );

    // Alice restarts from her SQLite catalogue — persistent invite is still active!
    final aBack = await alice.waitOnline();
    _expect(
      ((aBack['invites'] as List?) ?? const []).any(
        (i) => (i as Map)['active'] == true,
      ),
      'Alice restored persistent invite after restart',
    );
    // Ensure Bob's own endpoint is online on the relay before dialing.
    await bob.waitOnline();
    await bob.api('retry', {'identity': aliceId});

    final bobAfterRetry =
        ((await bob.api(''))['friends']! as List).single as Map;
    _expect(
      bobAfterRetry['pending_status'] == 'waiting_accept',
      'Bob delivered add_request over real iroh (${jsonEncode(bobAfterRetry)})',
    );
    _expect(
      (bobAfterRetry['ask'] as Map?)?['delivered'] == true,
      'Bob ask.delivered is true',
    );

    final aliceFriends = (await alice.api(''))['friends']! as List;
    _expect(
      aliceFriends.length == 1,
      'Alice received pendingIn over real iroh',
    );
    final aliceRow = (aliceFriends.single as Map).cast<String, Object?>();
    _expect(aliceRow['state'] == 'pendingIn', 'Alice state is pendingIn');
    _expect(aliceRow['via_label'] == 'For Bob', 'Alice sees invite label');
    _expect(
      aliceRow['safety_code'] != null &&
          aliceRow['safety_code'] == bobAfterRetry['safety_code'],
      'matching safety code on both sides',
    );
    stdout.writeln(
      'Step 3c OK: real-iroh add_request delivered after Alice returned; '
      'safety_code="${aliceRow['safety_code']}"',
    );

    // 4. Offline-then-online add_accept: take Bob offline before Alice accepts.
    await bob.srv.friends.stop();
    stdout.writeln(
      'Step 4a: Bob friend endpoint stopped (offline); Alice accepting…',
    );
    final accRes = await alice.api('accept', {'identity': bobId});
    _expect(accRes['accepted'] == true, 'Alice accepted Bob');
    final aliceStateAfterAcc = await alice.api('');
    final aliceBob = (aliceStateAfterAcc['friends']! as List).single as Map;
    _expect(aliceBob['state'] == 'friend', 'Alice marked Bob as friend');
    _expect(
      ((aliceStateAfterAcc['invites'] as List?) ?? const []).every(
        (i) => (i as Map)['active'] != true,
      ),
      'one-person invite automatically marked done on accept',
    );

    // Bob comes back online; Alice retries outbox -> real iroh delivers add_accept!
    await bob.waitOnline();
    await alice.api('retry', {'identity': bobId});

    final bobFinal = ((await bob.api(''))['friends']! as List).single as Map;
    _expect(
      bobFinal['state'] == 'friend',
      'Bob promoted to friend via real-iroh add_accept (state=${bobFinal['state']})',
    );
    stdout.writeln(
      'Step 4b OK: real-iroh add_accept delivered after Bob returned; '
      'both households are friends!',
    );

    // 5. Revoke verification on a fresh second invite.
    final inv2 = await alice.api('invite', {
      'ttl_days': 1,
      'label': 'Temp link',
    });
    final inv2Id = (inv2['invite'] as Map)['id'] as String;
    await alice.api('invite/revoke', {'id': inv2Id});
    final afterRevoke = await alice.api('');
    _expect(
      ((afterRevoke['invites'] as List?) ?? const []).every(
        (i) => (i as Map)['active'] != true,
      ),
      'revoked second invite is no longer active',
    );
    stdout.writeln('Step 5 OK: invite revoke verified cleanly');

    // 6. The chat. Nothing here ticks: what the pages see has to come from
    // the message itself.
    Future<Map<String, Object?>> chat(_Companion c, String who) =>
        c.api('chat', {'identity': who});
    Map<String, Object?>? find(Map<String, Object?> r, String text) {
      for (final x in (r['thread'] as List?) ?? const []) {
        if (x is Map && x['text'] == text) return x.cast<String, Object?>();
      }
      return null;
    }

    Future<int> until(
      String what,
      Future<bool> Function() ok, {
      int seconds = 20,
    }) async {
      final w = Stopwatch()..start();
      while (!await ok()) {
        _expect(w.elapsed.inSeconds < seconds, what);
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      return w.elapsedMilliseconds;
    }

    for (final (n, from, to, me, them) in [
      (1, alice, bob, aliceId, bobId),
      (2, bob, alice, bobId, aliceId),
      (3, alice, bob, aliceId, bobId),
    ]) {
      final text = 'message $n';
      final w = Stopwatch()..start();
      final r = await from.api('chat/send', {
        'identity': them,
        'text': text,
        'wait': false,
      });
      final answered = w.elapsedMilliseconds;
      _expect(find(r, text) != null, 'the answer holds the message');
      final came = await until('$text arrives', () async {
        return find(await chat(to, me), text) != null;
      });
      final said = await until('$text says delivered', () async {
        return find(await chat(from, them), text)?['state'] == 'delivered';
      });
      stdout.writeln(
        'Step 6.$n OK: page answered in $answered ms, there after '
        '${answered + came} ms, "delivered" after ${answered + came + said} ms',
      );
    }

    // 8. Listening along. Both players are made up: Alice's plays by the
    // clock, Bob's does what it is told.
    String songUid(_Companion c, String title) {
      final db = c.srv.home.catalogue.db;
      return db.select('SELECT uid FROM songs WHERE title = ?', [
            title,
          ]).single['uid']!
          as String;
    }

    for (final c in [alice, bob]) {
      final cat = c.srv.home.catalogue;
      for (final t in ['Isobel', 'Hyperballad']) {
        cat.addFile(
          cat.selfLocation(kind: 'folder', name: 'Music'),
          '/none/$t.flac',
          tags: {'title': t, 'artist': 'Björk'},
          facts: const FileFacts(codec: 'flac', bitrate: 900, duration: 200),
        );
      }
    }
    await alice.api('grants', {
      'identity': bobId,
      'now_playing': true,
      'listen_along': true,
    });
    var title = 'Isobel';
    var playing = true;
    final clock = Stopwatch()..start();
    void alicePlays() => alice!.srv.friends.runtime!.listen.report(
      PlayerNow(
        songUid: songUid(alice, title),
        posMs: clock.elapsedMilliseconds,
        playing: playing,
      ),
    );
    alicePlays();
    final told = await until('Bob sees what Alice plays', () async {
      final now = ((await bob!.api(''))['now'] as List?) ?? const [];
      return now.any((x) => (x as Map)['can_listen'] == true);
    });
    final joined = Stopwatch()..start();
    await bob.api('listen/join', {'friend': aliceId});
    final answeredIn = joined.elapsedMilliseconds;
    String? bobSong;
    var bobAt = 0, bobPlays = false;
    final bobClock = Stopwatch()..start();
    int bobPos() => bobAt + (bobPlays ? bobClock.elapsedMilliseconds : 0);
    Future<ListenOrder> order(ListenOrderKind kind) async {
      late ListenOrder got;
      await until('Bob is told to ${kind.name}', () async {
        final o = bob!.srv.friends.runtime!.listen
            .report(
              PlayerNow(songUid: bobSong, posMs: bobPos(), playing: bobPlays),
            )
            .order;
        if (o == null) return false;
        bobSong = o.songUid ?? bobSong;
        bobAt = o.posMs;
        bobPlays = o.playing;
        bobClock.reset();
        got = o;
        return o.kind == kind;
      });
      return got;
    }

    await order(ListenOrderKind.load);
    _expect(bobSong == songUid(bob, 'Isobel'), "Bob plays his own copy");
    final off = bobPos() - clock.elapsedMilliseconds;
    _expect(off.abs() < 400, 'Bob is where Alice is ($off ms off)');
    stdout.writeln(
      'Step 8a OK: what plays seen after $told ms; join answered in '
      '$answeredIn ms, song there after ${joined.elapsedMilliseconds} ms, '
      '$off ms off',
    );
    playing = false;
    clock.stop();
    final paused = Stopwatch()..start();
    alicePlays();
    await order(ListenOrderKind.pause);
    stdout.writeln(
      'Step 8b OK: paused with her after ${paused.elapsedMilliseconds} ms',
    );
    title = 'Hyperballad';
    playing = true;
    clock
      ..reset()
      ..start();
    final next = Stopwatch()..start();
    alicePlays();
    await order(ListenOrderKind.load);
    _expect(bobSong == songUid(bob, title), 'Bob goes on to the next song');
    stdout.writeln(
      'Step 8c OK: next song after ${next.elapsedMilliseconds} ms',
    );
    await bob.api('listen/leave', const {});
    await until('Alice sees that he left', () async {
      final l = (await alice!.api(''))['listen'] as Map?;
      return ((l?['leading'] as List?) ?? const []).isEmpty;
    });
    stdout.writeln('Step 8d OK: left, on both sides');

    await bob.srv.friends.stop();
    final w = Stopwatch()..start();
    await alice.api('chat/send', {
      'identity': bobId,
      'text': 'while away',
      'wait': false,
    });
    final answered = w.elapsedMilliseconds;
    final pending = await until('says pending', () async {
      return find(await chat(alice!, bobId), 'while away')?['state'] ==
          'waiting';
    });
    stdout.writeln(
      'Step 7a OK: friend away: page answered in $answered ms, '
      '"pending" after ${answered + pending} ms',
    );
    await bob.waitOnline();
    final there = await until('goes once they are back', () async {
      return find(await chat(alice!, bobId), 'while away')?['state'] ==
          'delivered';
    }, seconds: 40);
    stdout.writeln('Step 7b OK: delivered $there ms after they were back');

    if (serve) {
      stdout.writeln('');
      stdout.writeln('Serving two Companions (Ctrl-C to stop):');
      stdout.writeln('  Alice UI: ${alice.uiUrl}');
      stdout.writeln('  Bob UI:   ${bob.uiUrl}');
      final done = Completer<void>();
      ProcessSignal.sigint.watch().listen((_) {
        if (!done.isCompleted) done.complete();
      });
      await done.future;
    }

    stdout.writeln('ALL TWO-COMPANION REAL-IROH CHECKS PASSED.');
  } finally {
    await bob?.stop();
    await alice?.stop();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }
}
