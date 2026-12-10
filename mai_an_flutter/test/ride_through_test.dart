import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';
import 'package:mai_an_lab/network/ride_through.dart';

void main() {
  group('rideThrough (5.1 N2)', () {
    test(
      'a link lost mid-transfer waits, moves to the new path, resumes',
      () async {
        final tried = <String>[];
        final said = <String>[];
        var base = 'http://192.168.1.7:8945';
        var waits = 0;
        final r = await rideThrough(
          'http://192.168.1.7:8945/api/v1/tracks/stream?path=a&token=t',
          (u) async {
            tried.add(u);
            if (tried.length == 1) {
              throw const SocketException('Connection reset by peer');
            }
            if (tried.length == 2) {
              throw const DownloadError(
                'OSError',
                'Transfer incomplete (10 of 20 bytes)',
              );
            }
            return 'done';
          },
          rebase: (u) => rebaseCompanionUrl(u, base, 't'),
          linkBack: (max) async {
            waits++;
            // The session came back over the remote tunnel.
            base = 'http://127.0.0.1:45555';
            return true;
          },
          say: said.add,
          sleep: (_) async {},
        );
        expect(r, 'done');
        expect(waits, 2);
        expect(tried, [
          'http://192.168.1.7:8945/api/v1/tracks/stream?path=a&token=t',
          'http://127.0.0.1:45555/api/v1/tracks/stream?path=a&token=t',
          'http://127.0.0.1:45555/api/v1/tracks/stream?path=a&token=t',
        ]);
        expect(said.first, contains('Carrying on in 2 s'));
        expect(said, contains('Waiting for the computer…'));
      },
    );

    test('back on a path the job may not use: it stops, held', () async {
      var n = 0, asked = 0;
      await expectLater(
        rideThrough(
          'u',
          (_) async {
            n++;
            throw const SocketException('reset');
          },
          linkBack: (_) async => true,
          stillOk: () async {
            asked++;
            return false;
          },
          sleep: (_) async {},
        ),
        throwsA(isA<HeldForPath>()),
      );
      expect((n, asked), (1, 1));
    });

    test('a refusal fails at once; so does a link gone too long', () async {
      var n = 0;
      await expectLater(
        rideThrough('u', (_) async {
          n++;
          throw const DownloadError(
            'FileNotFoundError',
            'Track is no longer queued on the computer',
          );
        }, sleep: (_) async {}),
        throwsA(isA<DownloadError>()),
      );
      expect(n, 1);

      var t = DateTime(2026, 12, 10);
      n = 0;
      await expectLater(
        rideThrough(
          'u',
          (_) async {
            n++;
            throw const SocketException('Network is unreachable');
          },
          sleep: (d) async => t = t.add(d),
          clock: () => t,
          giveUpAfter: const Duration(minutes: 2),
        ),
        throwsA(isA<SocketException>()),
      );
      // 2 + 5 + 15 + 60 + 60 s: past two minutes on the sixth.
      expect(n, 6);

      n = 0;
      await expectLater(
        rideThrough(
          'u',
          (_) async {
            n++;
            throw TimeoutException('stalled');
          },
          linkBack: (_) async => false,
          sleep: (_) async {},
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(n, 1, reason: 'the link never came back');
    });

    test('cancelled while waiting', () async {
      var cancel = false;
      await expectLater(
        rideThrough(
          'u',
          (_) async => throw const SocketException('reset'),
          cancelled: () => cancel,
          sleep: (_) async => cancel = true,
        ),
        throwsA(isA<JobCancelled>()),
      );
    });

    test('rebase: only a computer URL, only the same computer', () {
      const u = 'http://192.168.1.7:8945/api/v1/tracks/stream?path=a&token=t';
      expect(
        rebaseCompanionUrl(u, 'http://127.0.0.1:8945', 't'),
        'http://127.0.0.1:8945/api/v1/tracks/stream?path=a&token=t',
      );
      expect(rebaseCompanionUrl(u, 'http://192.168.1.7:8945', 't'), isNull);
      expect(rebaseCompanionUrl(u, 'http://127.0.0.1:8945', 'other'), isNull);
      expect(
        rebaseCompanionUrl('https://qobuz.com/x', 'http://1.2.3.4:1', 't'),
        isNull,
      );
    });
  });
}
