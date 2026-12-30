import 'dart:convert';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.2 C7: per-device storage format, additive migration & sync, conversion
/// policy contract, NetworkGraph propagation, and last-lossless-copy rules.
void main() {
  group('per-device keep_format persistence and sync', () {
    test('defaults to original for existing installs and unknown devices', () {
      final a = Dev('a'), b = Dev('b');
      addTearDown(() {
        a.close();
        b.close();
      });

      expect(keepFormatFor(a.cat, a.uid), FormatProfile.original);
      expect(keepFormatFor(a.cat, 'unknown-uid'), FormatProfile.original);
      expect(parseDeviceKeepFormat(null), FormatProfile.original);
      expect(parseDeviceKeepFormat(''), FormatProfile.original);
      expect(parseDeviceKeepFormat('hires'), FormatProfile.original);
      expect(parseDeviceKeepFormat('aac_vbr_max'), FormatProfile.original);
      expect(parseDeviceKeepFormat('flac_16'), FormatProfile.cd);
      expect(parseDeviceKeepFormat('cd'), FormatProfile.cd);
      expect(parseDeviceKeepFormat('aac_320k'), FormatProfile.high);
      expect(parseDeviceKeepFormat('mp3'), FormatProfile.high);
      expect(parseDeviceKeepFormat('aac_256k'), FormatProfile.aac256);
      expect(parseDeviceKeepFormat('aac_192k'), FormatProfile.aac192);

      // Existing install upgrade: a schema-2 DB without keep_format upgrades
      // idempotently alongside O2's download_jobs table.
      final db = sqlite3.openInMemory();
      addTearDown(db.close);
      final cat = Catalogue(db);
      expect(
        db
            .select('PRAGMA table_info(devices)')
            .any((c) => c['name'] == 'keep_format'),
        isTrue,
      );
      expect(
        db
            .select(
              "SELECT 1 FROM sqlite_master WHERE type = 'table' "
              "AND name = 'download_jobs'",
            )
            .isNotEmpty,
        isTrue,
      );
      // Re-running upgradeSchema is a safe no-op.
      expect(upgradeSchema(db), isTrue);
      // Both O2 download jobs and C7 keep_format coexist in one catalogue.
      final engine = SyncEngine.attach(
        cat,
        deviceUid: 'dev-1',
        deviceName: 'Server',
        deviceKind: 'mac',
      );
      sayWhoIAm(
        cat,
        uid: engine.deviceUid,
        name: 'Server',
        kind: 'mac',
        role: DeviceRole.server,
        keepFormat: FormatProfile.cd,
      );
      final jobs = DownloadJobs(cat);
      final job = jobs.enqueue(
        targetDevice: engine.deviceUid,
        source: 'soulseek',
        tier: 'cd',
        items: const [
          SearchResult(
            source: 'soulseek',
            kind: SearchKind.track,
            id: r'bob|Music\01 Track.flac',
            filename: r'Music\01 Track.flac',
            peer: PeerOffer(username: 'bob'),
            size: 300,
            title: 'Track',
          ),
        ],
      );
      expect(keepFormatFor(cat, engine.deviceUid), FormatProfile.cd);
      expect(jobs.get(job.uid), isNotNull);
    });

    test(
      'each device syncs its own keep_format independently across household',
      () {
        final phone = Dev('a'), mac = Dev('b'), server = Dev('c');
        addTearDown(() {
          phone.close();
          mac.close();
          server.close();
        });

        final t = DateTime(2026, 12, 14, 1, 0);
        sayWhoIAm(
          phone.cat,
          uid: phone.uid,
          name: 'Pixel',
          kind: 'phone',
          role: DeviceRole.phone,
          keepFormat: FormatProfile.aac256,
          now: t,
        );
        sayWhoIAm(
          mac.cat,
          uid: mac.uid,
          name: 'MacBook',
          kind: 'mac',
          role: DeviceRole.companion,
          keepFormat: FormatProfile.cd,
          now: t,
        );
        sayWhoIAm(
          server.cat,
          uid: server.uid,
          name: 'Server',
          kind: 'mac',
          role: DeviceRole.server,
          keepFormat: FormatProfile.original,
          now: t,
        );

        settle([phone, mac, server]);

        for (final d in [phone, mac, server]) {
          expect(keepFormatFor(d.cat, phone.uid), FormatProfile.aac256);
          expect(keepFormatFor(d.cat, mac.uid), FormatProfile.cd);
          expect(keepFormatFor(d.cat, server.uid), FormatProfile.original);
        }

        // Phone changes its format back to original; other devices stay intact.
        phone.setNow(2000);
        expect(
          setDeviceKeepFormat(
            phone.cat,
            uid: phone.uid,
            format: FormatProfile.original,
            now: t.add(const Duration(minutes: 1)),
          ),
          isTrue,
        );
        // Writing the same format again is a no-op.
        expect(
          setDeviceKeepFormat(
            phone.cat,
            uid: phone.uid,
            format: FormatProfile.original,
            now: t.add(const Duration(minutes: 2)),
          ),
          isFalse,
        );

        settle([phone, mac, server]);
        for (final d in [phone, mac, server]) {
          expect(keepFormatFor(d.cat, phone.uid), FormatProfile.original);
          expect(keepFormatFor(d.cat, mac.uid), FormatProfile.cd);
          expect(keepFormatFor(d.cat, server.uid), FormatProfile.original);
        }

        // NetworkGraph carries each device's keepFormat into JSON.
        final g = buildGraph(here: mac.uid, devices: householdDevices(mac.cat));
        final byUid = {for (final n in g.nodes) n.uid: n};
        expect(byUid[phone.uid]!.keepFormat, FormatProfile.original);
        expect(byUid[mac.uid]!.keepFormat, FormatProfile.cd);
        expect(byUid[mac.uid]!.toJson()['keep_format'], 'flac_16');
        expect(byUid[server.uid]!.toJson()['keep_format'], 'original');
      },
    );

    test('older peers omitting keep_format cannot erase a saved choice', () {
      final phone = Dev('a'), mac = Dev('b');
      addTearDown(() {
        phone.close();
        mac.close();
      });

      final t = DateTime(2026, 12, 14, 1, 0);
      sayWhoIAm(
        phone.cat,
        uid: phone.uid,
        name: 'Pixel',
        kind: 'phone',
        role: DeviceRole.phone,
        keepFormat: FormatProfile.high,
        now: t,
      );
      settle([phone, mac]);
      expect(keepFormatFor(mac.cat, phone.uid), FormatProfile.high);

      // 1. Calling sayWhoIAm without keepFormat preserves the saved choice.
      sayWhoIAm(
        phone.cat,
        uid: phone.uid,
        name: 'Pixel 9',
        kind: 'phone',
        role: DeviceRole.phone,
        now: t.add(const Duration(hours: 2)),
      );
      expect(keepFormatFor(phone.cat, phone.uid), FormatProfile.high);
      settle([phone, mac]);
      expect(keepFormatFor(mac.cat, phone.uid), FormatProfile.high);
      expect(deviceRecord(mac.cat, phone.uid)!.name, 'Pixel 9');

      // 2. An older peer replays a device creation/update row that omits
      // keep_format entirely (and even has a newer clock on `''` or `seen`).
      final legacyCreate = SyncRow(
        origin: 'legacy-peer',
        seq: 1,
        entity: 'device',
        key: phone.uid,
        field: '',
        value: jsonEncode({
          'name': 'Pixel 9',
          'kind': 'phone',
          'created': 1000,
          'role': 'phone',
          'addrs': '[]',
          'remote': null,
          'seen': 9999999999,
          'can': '["play","send"]',
        }),
        clock: '9999999999999-0001-legacy-peer',
      );
      mac.engine.apply([legacyCreate]);
      expect(
        keepFormatFor(mac.cat, phone.uid),
        FormatProfile.high,
        reason:
            'omitted keep_format from older peer must not clear saved value',
      );

      // 3. Even if no per-field keep_format cell exists on a receiver that
      // already has keep_format saved in devices, applying an older peer's
      // record without keep_format preserves the saved column via COALESCE.
      mac.db.execute(
        "DELETE FROM sync_log WHERE entity = 'device' AND key = ? "
        "AND field = 'keep_format'",
        [phone.uid],
      );
      final legacySeen = SyncRow(
        origin: 'legacy-peer',
        seq: 2,
        entity: 'device',
        key: phone.uid,
        field: 'seen',
        value: '9999999999',
        clock: '9999999999999-0002-legacy-peer',
      );
      mac.engine.apply([legacySeen]);
      expect(keepFormatFor(mac.cat, phone.uid), FormatProfile.high);
    });

    test(
      'an older catalogue that relayed keep_format cells catches up on upgrade',
      () {
        final db = sqlite3.openInMemory();
        addTearDown(db.close);
        final cat = Catalogue(db);
        final engine = SyncEngine.attach(
          cat,
          deviceUid: 'dev-up',
          deviceName: 'Mac',
          deviceKind: 'mac',
        );

        // Simulate a relayed device record + keep_format cell stored in sync_log
        // before this device had materialized keep_format.
        db.execute(
          "DELETE FROM sync_state WHERE k = 'device_keep_format_read'",
        );
        db.execute(
          "INSERT OR REPLACE INTO sync_log "
          "(origin, seq, entity, key, field, value, clock) VALUES "
          "('dev-peer', 1, 'device', 'dev-peer', '', ?, '0000000001000-0001-dev-peer'),"
          "('dev-peer', 2, 'device', 'dev-peer', 'keep_format', '\"aac_192k\"', '0000000001000-0002-dev-peer')",
          [
            jsonEncode({
              'name': 'Peer Phone',
              'kind': 'phone',
              'created': 1000,
              'role': 'phone',
              'addrs': '[]',
              'remote': null,
              'seen': 1000,
              'can': '["play","send"]',
            }),
          ],
        );
        final seqBefore = engine.vector()[engine.deviceUid] ?? 0;

        // Re-attaching runs the one-shot device_keep_format_read catch-up quietly.
        SyncEngine.attach(cat, deviceUid: 'dev-up');
        expect(keepFormatFor(cat, 'dev-peer'), FormatProfile.aac192);
        expect(
          engine.vector()[engine.deviceUid] ?? 0,
          seqBefore,
          reason: 'catch-up must not re-publish relayed cells as our own',
        );
      },
    );
  });

  group('C7 conversion policy contract', () {
    final flac24 = AudioQuality.fromExtension(
      'flac',
      bitDepth: 24,
      sampleRate: 96000,
    );
    final flac16 = AudioQuality.fromExtension(
      'flac',
      bitDepth: 16,
      sampleRate: 44100,
    );
    final mp3_320 = AudioQuality.fromExtension('mp3', bitRate: 320);
    final mp3_256 = AudioQuality.fromExtension('mp3', bitRate: 256);

    test(
      'effectiveDownloadFormat picks lower of tier and device rule, never better than source',
      () {
        // Original means no limit.
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.original,
            requestedTier: FormatProfile.high,
          ),
          FormatProfile.high,
        );
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.original,
            requestedTier: FormatProfile.hiRes,
          ),
          FormatProfile.hiRes,
        );

        // Lower of requested tier and device rule wins.
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.high,
            requestedTier: FormatProfile.hiRes,
          ),
          FormatProfile.high,
        );
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.aac256,
            requestedTier: FormatProfile.cd,
          ),
          FormatProfile.aac256,
        );
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.cd,
            requestedTier: FormatProfile.high,
          ),
          FormatProfile.high,
        );
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.cd,
            requestedTier: FormatProfile.hiRes,
          ),
          FormatProfile.cd,
        );

        // Never better than source (rule 5 / D1).
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.high,
            requestedTier: FormatProfile.hiRes,
            source: mp3_256,
          ),
          FormatProfile.original,
        );
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.cd,
            requestedTier: FormatProfile.cd,
            source: flac16,
          ),
          FormatProfile.original,
        );
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.original,
            requestedTier: FormatProfile.hiRes,
            source: mp3_320,
          ),
          FormatProfile.original,
        );
        expect(
          effectiveDownloadFormat(
            deviceFormat: FormatProfile.aac192,
            requestedTier: FormatProfile.high,
            source: mp3_320,
          ),
          FormatProfile.original,
          reason: 'an MP3 stays as it is',
        );
      },
    );

    test(
      'planTransferConversion picks sender with ffmpeg else receiving phone',
      () {
        // Sender has ffmpeg -> sender converts for both AAC and 16-bit FLAC.
        final senderAac = planTransferConversion(
          source: flac24,
          targetFormat: FormatProfile.high,
          senderHasFfmpeg: true,
        );
        expect(senderAac.site, ConversionSite.sender);
        expect(senderAac.target, FormatProfile.high);
        expect(senderAac.convertOnSender, isTrue);

        final senderCd = planTransferConversion(
          source: flac24,
          targetFormat: FormatProfile.cd,
          senderHasFfmpeg: true,
        );
        expect(senderCd.site, ConversionSite.sender);
        expect(senderCd.target, FormatProfile.cd);

        // Sender has no ffmpeg -> receiving phone converts AAC via MediaCodec.
        final recvAac = planTransferConversion(
          source: flac24,
          targetFormat: FormatProfile.aac256,
          senderHasFfmpeg: false,
          receiverIsPhone: true,
        );
        expect(recvAac.site, ConversionSite.receiver);
        expect(recvAac.target, FormatProfile.aac256);
        expect(recvAac.convertOnReceiver, isTrue);

        // Sender has no ffmpeg + phone receiver + CD target -> keep 24-bit and say why.
        final recvCdPhone = planTransferConversion(
          source: flac24,
          targetFormat: FormatProfile.cd,
          senderHasFfmpeg: false,
          receiverIsPhone: true,
        );
        expect(recvCdPhone.site, ConversionSite.none);
        expect(recvCdPhone.shouldConvert, isFalse);
        expect(recvCdPhone.reason, contains('resampler'));

        // Sender has no ffmpeg + receiver host has ffmpeg -> receiver converts CD FLAC.
        final recvCdHost = planTransferConversion(
          source: flac24,
          targetFormat: FormatProfile.cd,
          senderHasFfmpeg: false,
          receiverIsPhone: false,
          receiverHasFfmpeg: true,
        );
        expect(recvCdHost.site, ConversionSite.receiver);
        expect(recvCdHost.target, FormatProfile.cd);

        // Rule 5: 256 kbps MP3 under High needs no conversion anywhere.
        final skipMp3 = planTransferConversion(
          source: mp3_256,
          targetFormat: FormatProfile.high,
          senderHasFfmpeg: true,
        );
        expect(skipMp3.site, ConversionSite.none);
        expect(skipMp3.target, FormatProfile.original);
      },
    );

    test(
      'planLocalDownloadConversion handles host ffmpeg and phone MediaCodec/no-resampler',
      () {
        // Phone: AAC target runs locally (MediaCodec, C3).
        final phoneAac = planLocalDownloadConversion(
          source: flac24,
          deviceFormat: FormatProfile.high,
          requestedTier: FormatProfile.hiRes,
          hasFfmpeg: false,
          isPhone: true,
        );
        expect(phoneAac.site, ConversionSite.local);
        expect(phoneAac.target, FormatProfile.high);
        expect(phoneAac.convertLocally, isTrue);

        // Phone: 16-bit FLAC target keeps 24-bit file and explains why.
        final phoneCd = planLocalDownloadConversion(
          source: flac24,
          deviceFormat: FormatProfile.cd,
          requestedTier: FormatProfile.hiRes,
          hasFfmpeg: false,
          isPhone: true,
        );
        expect(phoneCd.site, ConversionSite.none);
        expect(phoneCd.shouldConvert, isFalse);
        expect(phoneCd.target, FormatProfile.cd);
        expect(phoneCd.reason, contains('resampler'));

        // Host with ffmpeg: converts 24-bit FLAC to 16-bit FLAC locally.
        final hostCd = planLocalDownloadConversion(
          source: flac24,
          deviceFormat: FormatProfile.cd,
          requestedTier: FormatProfile.hiRes,
          hasFfmpeg: true,
          isPhone: false,
        );
        expect(hostCd.site, ConversionSite.local);
        expect(hostCd.target, FormatProfile.cd);

        // Rule 5: 16-bit 44.1 kHz FLAC under CD needs no conversion.
        final alreadyCd = planLocalDownloadConversion(
          source: flac16,
          deviceFormat: FormatProfile.cd,
          hasFfmpeg: true,
        );
        expect(alreadyCd.site, ConversionSite.none);
        expect(alreadyCd.target, FormatProfile.original);
      },
    );
  });

  group('C7 last-lossless-copy protection', () {
    late Dev server, phone, laptop;
    setUp(() {
      server = Dev('b', seed: 1);
      phone = Dev('a', seed: 2);
      laptop = Dev('c', seed: 3);
    });
    tearDown(() {
      server.close();
      phone.close();
      laptop.close();
    });

    const tags = {
      'title': 'Lossless Track',
      'artist': 'Artist',
      'album': 'Alb',
    };

    test(
      'lossy copy on phone never satisfies last-copy protection for lossless file',
      () {
        final sId = server.cat
            .addFile(
              server.loc,
              '/srv/track.flac',
              tags: tags,
              facts: const FileFacts(
                codec: 'FLAC',
                bitDepth: 24,
                sampleRate: 96000,
                size: 50000000,
                duration: 200,
              ),
            )
            .songId;
        final serverFileId =
            server.db.select('SELECT id FROM files WHERE path = ?', [
                  '/srv/track.flac',
                ]).single['id']
                as int;
        const losslessSha =
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
        server.cat.setFileHash(serverFileId, losslessSha);

        settle([server, phone]);

        // Phone holds an AAC 320 transcode of the same song.
        final pId = phone.cat
            .addFile(
              phone.loc,
              '/phone/track.m4a',
              tags: tags,
              facts: const FileFacts(
                codec: 'AAC',
                bitrate: 320,
                sampleRate: 48000,
                size: 8000000,
                duration: 200,
              ),
            )
            .songId;
        expect(pId, phone.songId(server.uidOf(sId)));
        settle([server, phone]);

        // Lossless protection helpers: phone's AAC never counts.
        expect(
          losslessCopiesElsewhere(server.cat, sId, here: server.uid),
          isEmpty,
        );
        expect(
          hasLosslessCopyElsewhere(server.cat, sId, here: server.uid),
          isFalse,
        );
        expect(isOnlyLosslessCopy(server.cat, sId, here: server.uid), isTrue);
        // On the phone (lossy only), isOnlyLosslessCopy is false.
        expect(isOnlyLosslessCopy(phone.cat, pId, here: phone.uid), isFalse);

        // copiesElsewhere: phone's AAC lands strictly in `other`, never `same`
        // or `unchecked`, even if `known` erroneously passes the lossless sha.
        final check = copiesElsewhere(
          server.cat,
          sId,
          losslessSha,
          device: server.uid,
          known: {
            phone.uid: {losslessSha},
          },
        );
        expect(check.safe, isFalse);
        expect(check.same, isEmpty);
        expect(check.unchecked, isEmpty);
        expect(check.other, ['Device a']);

        // freeUpOrder must not propose removing server's FLAC when phone only has AAC.
        expect(freeUpOrder(server.cat, device: server.uid), isEmpty);

        // copySatisfiesLastCopy rejects lossy candidate even with matching sha.
        final copies = copiesOf(server.cat, sId, here: server.uid);
        final srcCopy = copies.firstWhere((c) => c.here);
        final phoneCopy = copies.firstWhere((c) => !c.here);
        expect(
          copySatisfiesLastCopy(
            source: srcCopy,
            candidate: SongCopy(
              fileId: phoneCopy.fileId,
              songId: phoneCopy.songId,
              device: phoneCopy.device,
              deviceName: phoneCopy.deviceName,
              path: phoneCopy.path,
              location: phoneCopy.location,
              locationKind: phoneCopy.locationKind,
              codec: 'AAC',
              sha: losslessSha,
            ),
          ),
          isFalse,
        );

        // Once laptop holds a real lossless FLAC copy with matching bytes, it IS protected.
        settle([server, phone, laptop]);
        laptop.cat.addFile(
          laptop.loc,
          '/lap/track.flac',
          tags: tags,
          facts: const FileFacts(
            codec: 'FLAC',
            bitDepth: 24,
            sampleRate: 96000,
            size: 50000000,
            duration: 200,
          ),
        );
        final lapFileId =
            laptop.db.select('SELECT id FROM files WHERE path = ?', [
                  '/lap/track.flac',
                ]).single['id']
                as int;
        laptop.cat.setFileHash(lapFileId, losslessSha);
        settle([server, phone, laptop]);

        expect(isOnlyLosslessCopy(server.cat, sId, here: server.uid), isFalse);
        expect(
          hasLosslessCopyElsewhere(server.cat, sId, here: server.uid),
          isTrue,
        );
        final check2 = copiesElsewhere(
          server.cat,
          sId,
          losslessSha,
          device: server.uid,
        );
        expect(check2.safe, isTrue);
        expect(check2.same, ['Device c']);
        expect(check2.other, ['Device a']);
        expect(freeUpOrder(server.cat, device: server.uid).map((f) => f.path), [
          '/srv/track.flac',
        ]);
      },
    );
  });
}
