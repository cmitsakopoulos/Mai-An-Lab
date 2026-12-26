// The helper's DNS lookup against loopback resolvers. Real sockets and the
// real native helper; only the route verdict is a fixture.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/src/host_vpn.dart';
import 'package:mai_an_core/src/host_vpn_platform.dart';
import 'package:test/test.dart';

const good = '127.0.0.1', forged = '127.0.0.66';
const flagsOk = 0x8180, flagsCut = 0x8380;

/// A reply to [query]: one A record with [ip], or none.
Uint8List reply(
  List<int> query, {
  String? ip = good,
  int flags = flagsOk,
  int? id,
  List<int>? question,
  int questions = 1,
}) {
  final out = BytesBuilder()
    ..add(id == null ? query.sublist(0, 2) : [id >> 8, id & 255])
    ..add([flags >> 8, flags & 255])
    ..add([0, questions, 0, ip == null ? 0 : 1, 0, 0, 0, 0])
    ..add(question ?? query.sublist(12));
  if (ip != null) {
    out
      ..add([0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4])
      ..add(InternetAddress(ip).rawAddress);
  }
  return out.toBytes();
}

/// One loopback resolver on the same UDP and TCP port. A handler gets the
/// query and how many came before it; null means it stays silent.
class Resolver {
  Resolver._(this._udp);
  final RawDatagramSocket _udp;
  int get port => _udp.port;
  final udp = <List<int>>[], tcp = <List<int>>[];
  final firstQuery = Completer<void>();

  static Future<Resolver> start({
    List<int>? Function(List<int> query, int nth)? onUdp,
    List<int>? Function(List<int> query, int nth)? onTcp,
    void Function(RawDatagramSocket from, Datagram query)? beforeUdp,
    Duration delay = Duration.zero,
  }) async {
    final loop = InternetAddress.loopbackIPv4;
    late RawDatagramSocket u;
    late ServerSocket t;
    for (var tries = 0; ; tries++) {
      u = await RawDatagramSocket.bind(loop, 0);
      try {
        t = await ServerSocket.bind(loop, u.port);
        break;
      } on SocketException {
        u.close();
        if (tries == 20) rethrow;
      }
    }
    final r = Resolver._(u);
    u.listen((event) async {
      final d = event == RawSocketEvent.read ? u.receive() : null;
      if (d == null) return;
      final nth = r.udp.length;
      r.udp.add(d.data);
      if (!r.firstQuery.isCompleted) r.firstQuery.complete();
      beforeUdp?.call(u, d);
      await Future<void>.delayed(delay);
      if (onUdp?.call(d.data, nth) case final answer?) {
        u.send(answer, d.address, d.port);
      }
    });
    t.listen((client) {
      final got = <int>[];
      client.listen((bytes) {
        got.addAll(bytes);
        if (got.length < 2 || got.length < 2 + (got[0] << 8 | got[1])) return;
        final query = got.sublist(2);
        final nth = r.tcp.length;
        r.tcp.add(query);
        if (onTcp?.call(query, nth) case final answer?) {
          client.add([answer.length >> 8, answer.length & 255, ...answer]);
        }
      }, onError: (Object _) {});
      unawaited(client.done.then<void>((_) {}, onError: (Object _) {}));
    });
    addTearDown(() async {
      u.close();
      await t.close();
    });
    return r;
  }
}

void main() {
  late Directory temp;
  late String helper;
  late NetworkInterface loop;

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('vpn-dns-test-');
    helper = '${temp.path}/maian-vpn';
    final built = await Process.run('sh', [
      '../mai_an_mac/tool/vpn/build.sh',
      helper,
    ]);
    expect(built.exitCode, 0, reason: built.stderr.toString());
    loop = (await NetworkInterface.list(
      includeLoopback: true,
      type: InternetAddressType.IPv4,
    )).firstWhere((i) => i.addresses.any((a) => a.isLoopback));
  });
  tearDownAll(() => temp.delete(recursive: true));

  VpnPath path(String dns) => (
    name: loop.name,
    index: loop.index,
    address: '127.0.0.1',
    dns: dns,
    verifiedDns: '',
    endpoint: '',
  );

  Future<HostVpnGuard> guarded(
    int port, {
    String dns = '127.0.0.1',
    String? with_,
    Future<VpnPath> Function()? inspect,
  }) async {
    final guard = testHostVpnGuard(
      inspect ?? () async => path(dns),
      helper: with_ ?? helper,
      dnsPort: port,
      interval: const Duration(hours: 1),
      startMonitor: () =>
          Process.start('/bin/sh', ['-c', 'echo READY; read line']),
    );
    addTearDown(guard.close);
    expect((await guard.check()).ok, isTrue);
    return guard;
  }

  Future<String> lookup(HostVpnGuard guard) async =>
      (await guard.resolveIPv4('server.invalid')).address;

  /// The words of the failure. A lookup must never name a server or host.
  Future<String> failure(HostVpnGuard guard) async {
    try {
      return fail('Returned ${await lookup(guard)}');
    } on StateError catch (e) {
      expect(e.message, isNot(matches(r'\d+\.\d+\.\d+\.\d+')));
      expect(e.message, isNot(contains('server.invalid')));
      return e.message;
    }
  }

  group(
    'VPN DNS on loopback',
    () {
      test('a resolver that is silent on TCP answers over UDP', () async {
        final r = await Resolver.start(onUdp: (q, _) => reply(q));
        expect(await lookup(await guarded(r.port)), good);
        expect(r.udp, hasLength(1));
        expect(r.tcp, isEmpty);
      });

      test(
        'a resolver that is silent on UDP is still asked over TCP',
        () async {
          final r = await Resolver.start(onTcp: (q, _) => reply(q));
          expect(await lookup(await guarded(r.port)), good);
          expect(r.udp, hasLength(2));
          expect(r.tcp, hasLength(1));
        },
      );

      test('a truncated answer is asked again over TCP, never used', () async {
        final r = await Resolver.start(
          onUdp: (q, _) => reply(q, ip: forged, flags: flagsCut),
          onTcp: (q, _) => reply(q),
        );
        expect(await lookup(await guarded(r.port)), good);
        expect(r.udp, hasLength(1));
        expect(r.tcp, hasLength(1));
      });

      test('a truncated answer without TCP fails', () async {
        final r = await Resolver.start(
          onUdp: (q, _) => reply(q, ip: forged, flags: flagsCut),
          onTcp: (q, _) => reply(q, ip: forged, flags: flagsCut),
        );
        await failure(await guarded(r.port));
      });

      test('the next verified resolver is asked when one is dead', () async {
        final r = await Resolver.start(onUdp: (q, _) => reply(q));
        final guard = await guarded(r.port, dns: '127.0.0.2,127.0.0.1');
        expect(await lookup(guard), good);
        expect(r.udp, hasLength(1));
      });

      test('SERVFAIL and REFUSED move on, a name that does not exist '
          'is final', () async {
        for (final code in [2, 5]) {
          final r = await Resolver.start(
            onUdp: (q, n) =>
                n == 0 ? reply(q, ip: null, flags: flagsOk | code) : reply(q),
          );
          final guard = await guarded(r.port, dns: '127.0.0.1,127.0.0.1');
          expect(await lookup(guard), good);
        }
        for (final flags in [flagsOk | 3, flagsOk]) {
          final r = await Resolver.start(
            onUdp: (q, n) =>
                n == 0 ? reply(q, ip: null, flags: flags) : reply(q),
          );
          final guard = await guarded(r.port, dns: '127.0.0.1,127.0.0.1');
          expect(await failure(guard), isNot(contains('stopped')));
          expect(r.udp, hasLength(1));
          expect((await guard.check()).ok, isTrue);
        }
      });

      test('a UDP reply that does not match the question is ignored', () async {
        final other = await RawDatagramSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(other.close);
        List<int> swap(List<int> q, int at, int value) => [...q]..[at] = value;
        final forgeries = <String, List<int> Function(List<int> q)>{
          'transaction': (q) =>
              reply(q, ip: forged, id: (q[0] << 8 | q[1]) ^ 0x101),
          'name': (q) =>
              reply(q, ip: forged, question: swap(q, 13, 0x78).sublist(12)),
          'type': (q) => reply(
            q,
            ip: forged,
            question: swap(q, q.length - 3, 28).sublist(12),
          ),
          'class': (q) => reply(
            q,
            ip: forged,
            question: swap(q, q.length - 1, 3).sublist(12),
          ),
          'not a reply': (q) => reply(q, ip: forged, flags: 0x0100),
          'opcode': (q) => reply(q, ip: forged, flags: flagsOk | 0x2000),
          'question count': (q) => reply(q, ip: forged, questions: 2),
          'short': (q) => q.sublist(0, 11),
          'other port': (q) => reply(q, ip: forged),
        };
        await Future.wait([
          for (final MapEntry(key: what, value: make) in forgeries.entries)
            () async {
              final r = await Resolver.start(
                beforeUdp: (u, d) => (what == 'other port' ? other : u).send(
                  make(d.data),
                  d.address,
                  d.port,
                ),
                delay: const Duration(milliseconds: 200),
                onUdp: (q, _) => reply(q),
              );
              expect(await lookup(await guarded(r.port)), good, reason: what);
              expect(r.udp, hasLength(1), reason: '$what ended the attempt');
            }(),
        ]);
      });

      test('a TCP reply must match too', () async {
        final guards = <Future<String>>[];
        for (final make in [
          (List<int> q) => reply(q, ip: forged, id: (q[0] << 8 | q[1]) ^ 1),
          (List<int> q) =>
              reply(q, ip: forged, question: ([...q]..[13] = 0x78).sublist(12)),
          (List<int> q) => reply(q, ip: forged, flags: 0x0100),
        ]) {
          final r = await Resolver.start(
            onUdp: (q, _) => reply(q, ip: null, flags: flagsCut),
            onTcp: (q, _) => make(q),
          );
          guards.add(guarded(r.port).then(failure));
        }
        await Future.wait(guards);
      });

      test('retries regenerate the transaction ID', () async {
        final r = await Resolver.start(
          onUdp: (q, n) => n < 5 ? reply(q, ip: null, flags: 0x8182) : null,
          onTcp: (q, _) => reply(q),
        );
        final guard = await guarded(r.port, dns: '127.0.0.1,127.0.0.1');
        expect(await lookup(guard), good);
        final ids = {
          for (final q in [...r.udp, ...r.tcp]) q[0] << 8 | q[1],
        };
        // Random 16-bit IDs may legitimately collide across retries.
        expect(r.udp, hasLength(4));
        expect(r.tcp, hasLength(1));
        expect(ids.length, greaterThan(1));
      });

      test('no answer at all says so within the deadline, and a stopped '
          'helper says something else', () async {
        final silent = await Resolver.start();
        final guard = await guarded(silent.port);
        final time = Stopwatch()..start();
        expect(await failure(guard), contains("DNS didn't answer in time"));
        expect(time.elapsed, lessThan(const Duration(seconds: 18)));
        expect(silent.udp, hasLength(2));
        expect(silent.tcp, hasLength(1));
        // The path is still good: only the lookup failed.
        expect((await guard.check()).ok, isTrue);

        final dies = File('${temp.path}/dies');
        await dies.writeAsString(
          '#!/bin/sh\n[ "\$1" = resolve ] && kill -9 \$\$\nexit 0\n',
        );
        await Process.run('chmod', ['+x', dies.path]);
        final stopped = await failure(
          await guarded(silent.port, with_: dies.path),
        );
        expect(stopped, contains('helper stopped'));
      });

      test('closing the guard ends a waiting lookup and its queries', () async {
        final r = await Resolver.start();
        final guard = await guarded(r.port);
        final failed = failure(guard);
        await r.firstQuery.future;
        await guard.close();
        await failed.timeout(const Duration(seconds: 3));
        // The next query would come 4 s after the first.
        await Future<void>.delayed(const Duration(seconds: 5));
        expect(r.udp, hasLength(1));
        expect(r.tcp, isEmpty);
      });

      test('an answer is refused when the tunnel is gone by then', () async {
        final r = await Resolver.start(onUdp: (q, _) => reply(q));
        var up = true;
        final guard = await guarded(
          r.port,
          inspect: () async =>
              up ? path('127.0.0.1') : throw StateError('gone'),
        );
        up = false;
        expect(await failure(guard), 'gone');
        expect(r.udp, hasLength(1));
        expect(guard.createBoundClient, throwsStateError);
      });

      test('a change of any resolver revokes the job', () async {
        var dns = '127.0.0.1,127.0.0.2';
        final guard = await guarded(1, inspect: () async => path(dns));
        dns = '127.0.0.1,127.0.0.3';
        expect((await guard.check()).ok, isFalse);
      });
    },
    skip: Platform.isLinux || Platform.isMacOS ? false : 'Host-only transport',
  );

  test('only the default resolver group is used for lookups', () {
    const listing =
        'DNS configuration\n\n'
        'resolver #1\n  search domain[0] : lan\n'
        '  nameserver[0] : 10.0.0.1\n  nameserver[1] : 10.0.0.2\n'
        '  nameserver[2] : 10.0.0.1\n  if_index : 8 (utun1)\n\n'
        'resolver #2\n  domain   : corp.invalid\n'
        '  nameserver[0] : 10.9.9.9\n\n'
        'DNS configuration (for scoped queries)\n\n'
        'resolver #1\n  nameserver[0] : 192.168.0.1\n';
    expect(macLookupDns(listing), '10.0.0.1,10.0.0.2');
    // Every one of them is still verified against the routes.
    expect(macDns(listing, 'utun1'), ['10.0.0.1', '10.0.0.2', '10.9.9.9']);
  });
}
