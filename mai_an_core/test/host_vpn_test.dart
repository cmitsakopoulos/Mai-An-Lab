import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/src/host_vpn.dart';
import 'package:mai_an_core/src/host_vpn_platform.dart';
import 'package:test/test.dart';

void main() {
  group(
    'real IPv4 sockets on loopback with fixture route verdict',
    () {
      late VpnPath path;
      late Directory temp;
      late String helper;
      Future<Process> monitor() =>
          Process.start('/bin/sh', ['-c', 'echo READY; read line']);
      setUpAll(() async {
        temp = await Directory.systemTemp.createTemp('vpn-helper-test-');
        helper = '${temp.path}/maian-vpn';
        final result = await Process.run('sh', [
          '../mai_an_mac/tool/vpn/build.sh',
          helper,
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      });
      tearDownAll(() => temp.delete(recursive: true));
      setUp(() async {
        final ifaces = await NetworkInterface.list(
          includeLoopback: true,
          type: InternetAddressType.IPv4,
        );
        final iface = ifaces.firstWhere(
          (i) => i.addresses.any((a) => a.isLoopback),
        );
        path = (
          name: iface.name,
          index: iface.index,
          address: '127.0.0.1',
          dns: '127.0.0.1',
          verifiedDns: '',
          endpoint: '',
        );
      });
      test(
        'bound DNS + HTTP complete, invalidation aborts a streaming response',
        () async {
          final dns = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(dns.close);
          final questions = <String>[];
          dns.listen((client) async {
            final query = await client.first;
            questions.add(ascii.decode(query.sublist(15, 22)));
            final answer = [...query.sublist(2)];
            answer[2] = 0x81;
            answer[3] = 0x80;
            answer[7] = 1;
            answer.addAll([
              0xc0,
              12,
              0,
              1,
              0,
              1,
              0,
              0,
              0,
              30,
              0,
              4,
              127,
              0,
              0,
              1,
            ]);
            client.add([answer.length >> 8, answer.length & 255, ...answer]);
            await client.close();
          });
          final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => http.close(force: true));
          final started = Completer<void>();
          http.listen((req) async {
            if (req.uri.path == '/ok') {
              req.response.write('fixture');
              await req.response.close();
            } else {
              req.response.contentLength = 10000;
              req.response.add(List.filled(16, 1));
              await req.response.flush();
              started.complete();
            }
          });
          var valid = true;
          final guard = testHostVpnGuard(
            () async {
              if (!valid) throw StateError('fixture route removed');
              return path;
            },
            helper: helper,
            startMonitor: monitor,
            dnsPort: dns.port,
            interval: const Duration(milliseconds: 100),
          );
          addTearDown(guard.close);
          expect(guard.createBoundClient, throwsStateError);
          expect((await guard.check()).ok, isTrue);
          expect(
            (await guard.resolveIPv4('fixture.invalid')).address,
            '127.0.0.1',
          );
          final client = guard.createBoundClient();
          final uri = Uri.parse('http://fixture.invalid:${http.port}/ok');
          final req = await client.getUrl(uri);
          expect(await utf8.decodeStream(await req.close()), 'fixture');
          expect(questions, ['fixture', 'fixture']);
          final req2 = await client.getUrl(uri.replace(path: '/stream'));
          final transfer = req2.close().then((r) => r.drain<void>());
          final abort = expectLater(transfer, throwsA(anything));
          await started.future;
          final lost = guard.verdicts.firstWhere((v) => !v.ok);
          valid = false;
          expect((await lost).reason, contains('fixture route removed'));
          await abort;
          expect(guard.createBoundClient, throwsStateError);
        },
      );
      test(
        'HTTPS validates the destination across the private relay and HTTP redirects',
        () async {
          final dir = await Directory.systemTemp.createTemp('vpn-test-tls');
          addTearDown(() => dir.delete(recursive: true));
          final crt = '${dir.path}/cert.pem', key = '${dir.path}/key.pem';
          Future<void> openssl(List<String> args) async {
            final result = await Process.run(
              'openssl',
              args,
              workingDirectory: dir.path,
            );
            expect(result.exitCode, 0, reason: result.stderr.toString());
          }

          await openssl([
            'req',
            '-x509',
            '-newkey',
            'rsa:2048',
            '-nodes',
            '-days',
            '1',
            '-subj',
            '/CN=Fixture CA',
            '-addext',
            'basicConstraints=critical,CA:TRUE',
            '-keyout',
            'ca.key',
            '-out',
            'ca.pem',
          ]);
          await openssl([
            'req',
            '-newkey',
            'rsa:2048',
            '-nodes',
            '-subj',
            '/CN=127.0.0.1',
            '-keyout',
            key,
            '-out',
            'leaf.csr',
          ]);
          await File('${dir.path}/ext').writeAsString(
            'subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n',
          );
          await openssl([
            'x509',
            '-req',
            '-days',
            '1',
            '-in',
            'leaf.csr',
            '-CA',
            'ca.pem',
            '-CAkey',
            'ca.key',
            '-CAcreateserial',
            '-extfile',
            'ext',
            '-out',
            crt,
          ]);
          final context = SecurityContext()
            ..useCertificateChain(crt)
            ..usePrivateKey(key);
          final server = await HttpServer.bindSecure(
            InternetAddress.loopbackIPv4,
            0,
            context,
          );
          addTearDown(() => server.close(force: true));
          server.listen((r) {
            r.response.write('download');
            r.response.close();
          });
          final url = Uri.parse('https://127.0.0.1:${server.port}/file');
          final redirect = await HttpServer.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          addTearDown(() => redirect.close(force: true));
          redirect.listen((r) => r.response.redirect(url));
          final guard = testHostVpnGuard(
            () async => path,
            helper: helper,
            startMonitor: monitor,
          );
          addTearDown(guard.close);
          expect((await guard.check()).ok, isTrue);
          final client = guard.createBoundClient();
          await expectLater(
            client.getUrl(url),
            throwsA(isA<HandshakeException>()),
          );
          // This ephemeral trust anchor exists only in the Dart test isolate.
          SecurityContext.defaultContext.setTrustedCertificates(
            '${dir.path}/ca.pem',
          );
          final req = await client.getUrl(
            Uri.parse('http://127.0.0.1:${redirect.port}/start'),
          );
          expect(await utf8.decodeStream(await req.close()), 'download');
        },
      );
      test('a missing packaged helper refuses every VPN entry point', () async {
        final guard = testHostVpnGuard(
          () async => path,
          helper: '${temp.path}/missing',
        );
        addTearDown(guard.close);
        expect((await guard.check()).reason, contains('helper is missing'));
        expect(guard.createBoundClient, throwsStateError);
        await expectLater(
          guard.resolveIPv4('fixture.invalid'),
          throwsStateError,
        );
      });
      test('losing the helper revokes an already verified job', () async {
        final copy = await File(helper).copy('${temp.path}/job-helper');
        final guard = testHostVpnGuard(
          () async => path,
          helper: copy.path,
          startMonitor: monitor,
        );
        addTearDown(guard.close);
        expect((await guard.check()).ok, isTrue);
        final lost = guard.verdicts.firstWhere((v) => !v.ok);
        await copy.delete();
        await expectLater(
          guard.resolveIPv4('fixture.invalid'),
          throwsStateError,
        );
        expect((await lost).reason, contains('could not start'));
        expect(guard.createBoundClient, throwsStateError);
      });
      test('kernel interface mismatch prevents client creation', () async {
        final wrong = (
          name: path.name,
          index: path.index + 1,
          address: path.address,
          dns: path.dns,
          verifiedDns: '',
          endpoint: '',
        );
        final guard = testHostVpnGuard(
          () async => wrong,
          helper: helper,
          startMonitor: monitor,
        );
        addTearDown(guard.close);
        final verdict = await guard.check();
        expect(verdict.ok, isFalse);
        expect(verdict.reason, contains('interface changed'));
        expect(guard.createBoundClient, throwsStateError);
      });
      test(
        'the VPN server routed around the VPN is never a destination',
        () async {
          final withServer = (
            name: path.name,
            index: path.index,
            address: path.address,
            dns: path.dns,
            verifiedDns: '',
            endpoint: '127.0.0.1',
          );
          final guard = testHostVpnGuard(
            () async => withServer,
            helper: helper,
            startMonitor: monitor,
          );
          addTearDown(guard.close);
          expect((await guard.check()).ok, isTrue);
          // A literal answer needs no DNS; the helper hands it straight back.
          await expectLater(
            guard.resolveIPv4('127.0.0.1'),
            throwsA(predicate((e) => '$e'.contains('routed around the VPN'))),
          );
          expect(guard.createBoundClient, throwsStateError);
        },
      );
      test(
        'a reconnect to another VPN server or losing the tunnel revokes',
        () async {
          for (final next in <Future<VpnPath> Function()>[
            () async => (
              name: path.name,
              index: path.index,
              address: path.address,
              dns: path.dns,
              verifiedDns: '',
              endpoint: '127.0.0.3',
            ),
            () async => (
              name: path.name,
              index: path.index,
              address: path.address,
              dns: path.dns,
              verifiedDns: '',
              endpoint: '',
            ),
            () async => throw StateError('No active IPv4 VPN interface.'),
          ]) {
            var calls = 0;
            final guard = testHostVpnGuard(
              () async => ++calls == 1
                  ? (
                      name: path.name,
                      index: path.index,
                      address: path.address,
                      dns: path.dns,
                      verifiedDns: '',
                      endpoint: '127.0.0.2',
                    )
                  : next(),
              helper: helper,
              startMonitor: monitor,
            );
            expect((await guard.check()).ok, isTrue);
            final again = await guard.check();
            expect(again.ok, isFalse);
            expect(guard.createBoundClient, throwsStateError);
            expect((await guard.check()).ok, isFalse, reason: 'stays revoked');
            await guard.close();
          }
        },
      );
      test(
        'network event during the initial snapshot revokes the job',
        () async {
          final guard = testHostVpnGuard(
            () async {
              await Future<void>.delayed(const Duration(milliseconds: 80));
              return path;
            },
            helper: helper,
            startMonitor: () =>
                Process.start('/bin/sh', ['-c', 'echo READY; echo CHANGED']),
          );
          addTearDown(guard.close);
          expect((await guard.check()).ok, isFalse);
          expect(guard.createBoundClient, throwsStateError);
        },
      );
    },
    skip: Platform.isLinux || Platform.isMacOS ? false : 'Host-only transport',
  );
}
