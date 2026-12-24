// BeaconListener's datagram handling (discovery.py `_listen_loop`), fed by a
// local UDP socket: what it accepts, ignores and re-reports.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/discovery.dart';

void main() {
  test(
    'accepts beacons, ignores the rest, re-reports after 10 s only',
    () async {
      final found = <Map<String, Object?>>[];
      final queries = <String>[];
      // Stands in for the Mac's responder: records queries, sends nothing.
      final mac = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      mac.listen((e) {
        final d = mac.receive();
        if (d != null) queries.add(utf8.decode(d.data));
      });
      final l = BeaconListener(
        port: 0,
        queryPort: mac.port,
        targets: const ['127.0.0.1'],
        holdMulticastLock: false,
        onDeviceFound: found.add,
      );
      await l.start();
      final to = InternetAddress.loopbackIPv4;
      void send(Object payload) => mac.send(
        payload is String
            ? utf8.encode(payload)
            : utf8.encode(jsonEncode(payload)),
        to,
        l.boundPort!,
      );

      send('not json');
      send([1, 2]);
      send({'service': 'other', 'type': 'beacon', 'port': 1});
      send({'service': beaconMagic, 'type': 'query'});
      send({'service': beaconMagic, 'type': 'beacon', 'port': null});
      send({'service': beaconMagic, 'type': 'beacon', 'port': 'x'});
      send({
        'service': beaconMagic,
        'type': 'beacon',
        'name': 'Mac',
        'ip': '10.9.9.9',
        'port': '8946',
      });
      send({
        'service': beaconMagic,
        'type': 'beacon',
        'name': 'Mac',
        'port': 8946,
      });
      send({'service': beaconMagic, 'type': 'beacon', 'name': 'Mac 2'});
      await Future<void>.delayed(const Duration(milliseconds: 300));
      l.stop();
      mac.close();

      // A string port is int()-ed; the sender's address replaces the
      // advertised one; the repeat within 10 s is recorded, not reported; no
      // port means 8945.
      expect(found, [
        {
          'service': beaconMagic,
          'type': 'beacon',
          'name': 'Mac',
          'ip': '127.0.0.1',
          'port': 8946,
        },
        {
          'service': beaconMagic,
          'type': 'beacon',
          'name': 'Mac 2',
          'ip': '127.0.0.1',
          'port': 8945,
        },
      ]);
      expect(l.discovered.keys, ['127.0.0.1:8946', '127.0.0.1:8945']);
      expect(queries, isNotEmpty);
      expect(jsonDecode(queries.first), {
        'service': beaconMagic,
        'version': 1,
        'type': 'query',
      });
    },
  );

  test('asks often at first, then rarely, and often again when something '
      'changed', () async {
    final mac = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    var asked = 0;
    mac.listen((_) {
      while (mac.receive() != null) {
        asked++;
      }
    });
    final l = BeaconListener(
      port: 0,
      queryPort: mac.port,
      targets: const ['127.0.0.1'],
      holdMulticastLock: false,
      askEvery: const Duration(milliseconds: 20),
      eagerFor: const Duration(milliseconds: 200),
      restEvery: const Duration(seconds: 30),
    );
    await l.start();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final eager = asked;
    expect(eager, greaterThan(2));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(asked, eager);
    l.afresh();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(asked, greaterThan(eager + 1));
    l.stop();
    l.afresh(); // stopped: nothing
    mac.close();
  });

  test('mobile data: only a hotspot is a network to ask on', () {
    const cell = ('rmnet_data1', ['10.20.30.40']);
    expect(hotspotIpOf([cell], 'rmnet_data1'), isNull);
    expect(
      hotspotIpOf([
        cell,
        ('tun0', const ['10.8.0.2']),
      ], 'x'),
      isNull,
    );
    expect(
      hotspotIpOf([
        cell,
        ('ap0', const ['192.168.43.1']),
      ], 'rmnet_data1'),
      '192.168.43.1',
    );
    expect(
      hotspotIpOf([
        ('en0', const ['192.168.1.9']),
      ], 'en0'),
      isNull,
      reason: 'the default network is not a second one',
    );
  });

  group('iPhone: Macs found by Bonjour', () {
    test('are reported like beacons, then again while still seen, and '
        'forgotten once lost', () async {
      final found = <Map<String, Object?>>[];
      final events = StreamController<Map<String, Object?>>();
      var browsing = 0;
      final l = BeaconListener(
        port: 0,
        targets: const [],
        holdMulticastLock: false,
        onDeviceFound: found.add,
        bonjour: () {
          browsing++;
          return events.stream;
        },
      );
      await l.start();
      expect(browsing, 1);
      events.add({
        'event': 'found',
        'bonjour': 'Studio Mac',
        'service': beaconMagic,
        'type': 'beacon',
        'name': 'Studio Mac',
        'ip': '192.168.1.60',
        'port': 8945,
        'role': 'companion',
      });
      // No usable address or port: ignored.
      events.add({'event': 'found', 'bonjour': 'x', 'ip': '', 'port': 1});
      events.add({'event': 'found', 'bonjour': 'y', 'ip': '1.2.3.4'});
      await Future<void>.delayed(Duration.zero);
      expect(found, [
        {
          'bonjour': 'Studio Mac',
          'service': beaconMagic,
          'type': 'beacon',
          'name': 'Studio Mac',
          'ip': '192.168.1.60',
          'port': 8945,
          'role': 'companion',
        },
      ]);
      expect(l.discovered.keys, ['192.168.1.60:8945']);

      events.add({'event': 'lost', 'bonjour': 'Studio Mac'});
      await Future<void>.delayed(Duration.zero);
      l.stop();
      expect(events.hasListener, isFalse, reason: 'browsing stops with it');
      await events.close();
    });

    test('off unless asked (Android hears the beacon)', () {
      expect(BeaconListener().bonjour, isNull);
    });
  });
}
