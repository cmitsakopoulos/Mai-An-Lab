import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

const files = [
  SearchResult(
    source: 'soulseek',
    kind: SearchKind.track,
    id: r'ann|Share\Artist\Album\01 – Song.flac',
    title: 'Song',
    filename: r'Share\Artist\Album\01 – Song.flac',
    peer: PeerOffer(username: 'ann'),
    size: 4294967388,
    extra: {'slsk_file': Object()},
  ),
  SearchResult(
    source: 'soulseek',
    kind: SearchKind.track,
    id: r'bob|Music\02 – Next.flac',
    filename: r'Music\02 – Next.flac',
    peer: PeerOffer(username: 'bob'),
    size: 500,
  ),
];

const album = SearchResult(
  source: 'soulseek',
  kind: SearchKind.track,
  id: r'bob|Music\03 – Last.flac',
  filename: r'Music\03 – Last.flac',
  peer: PeerOffer(username: 'bob'),
  size: 700,
);

DownloadJob enqueue(Dev from, Dev host, {String? uid}) =>
    DownloadJobs(from.cat).enqueue(
      uid: uid,
      targetDevice: host.uid,
      source: 'soulseek',
      tier: 'mp3',
      items: files,
    );

void main() {
  Dev device(String name) {
    final dev = Dev(name, seed: name.codeUnitAt(0));
    addTearDown(dev.close);
    return dev;
  }

  test('destination defaults and job-specific login handover survive sync', () {
    final phone = device('a'), host = device('b');
    final here = DownloadJobs(phone.cat), there = DownloadJobs(host.cat);
    here.setDefault('soulseek', host.uid);
    final request = enqueue(phone, host);
    here.handover(request.uid, pause: true);
    settle([phone, host], page: 1);
    expect(there.defaults, {'soulseek': host.uid});
    expect(there.pauseRequested(request), isTrue);
    here.setDefault('soulseek', '');
    here.handover(request.uid, pause: false);
    pull(host, phone);
    expect(there.pauseRequested(request), isFalse);
    expect(there.defaults['soulseek'], '');
  });

  test('how far a job is goes by the bytes, not only by whole files', () {
    final phone = device('a'), host = device('b');
    final there = DownloadJobs(host.cat);
    final uid = there
        .enqueue(
          targetDevice: host.uid,
          source: 'soulseek',
          tier: 'mp3',
          items: [files[1], album],
        )
        .uid;
    expect(there.get(uid)!.fraction, isNull);
    expect(there.get(uid)!.howFar, '0 of 2');
    there.tryStart(uid);
    void say(DownloadItemProgress a, DownloadItemProgress b) {
      there.reportProgress(
        uid,
        DownloadJobProgress(
          phase: DownloadJobPhase.transferring,
          items: [a, b],
        ),
      );
      pull(phone, host);
    }

    say(
      const DownloadItemProgress(
        state: DownloadItemState.transferring,
        bytesReceived: 300,
        bytesTotal: 500,
      ),
      const DownloadItemProgress(),
    );
    // The other device sees the same: 300 of 500 + 700 bytes.
    expect(DownloadJobs(phone.cat).get(uid)!.howFar, '0 of 2 · 25%');
    const filed = DownloadItemProgress(
      state: DownloadItemState.done,
      bytesReceived: 500,
      bytesTotal: 500,
      resultFormat: 'FLAC',
      resultDevice: 'b',
    );
    say(
      filed,
      const DownloadItemProgress(
        state: DownloadItemState.transferring,
        bytesReceived: 700,
        bytesTotal: 700,
      ),
    );
    // All here, not yet filed: never 100 before it is.
    expect(DownloadJobs(phone.cat).get(uid)!.howFar, '1 of 2 · 99%');
  });

  test('addressing, stable submission and exact typed Soulseek files', () {
    final phone = device('a'), host = device('b'), relay = device('c');
    final job = enqueue(phone, host);
    final stamp = phone.engine.vector();
    expect(enqueue(phone, host, uid: job.uid).uid, job.uid);
    expect(phone.engine.vector(), stamp);
    expect(() => enqueue(phone, relay, uid: job.uid), throwsStateError);
    pull(relay, phone, page: 1, twice: true);
    pull(host, relay, page: 1, twice: true);
    final jobs = DownloadJobs(host.cat);
    final received = jobs.list(targetDevice: host.uid).single;
    expect(jobs.list(targetDevice: relay.uid), isEmpty);
    expect(received.uid, job.uid);
    expect(received.requestedBy, phone.uid);
    expect(received.targetDevice, host.uid);
    expect(received.source, 'soulseek');
    expect(received.tier, 'mp3');
    expect(received.items.map((i) => i.toJson()), files.map((i) => i.toJson()));
    expect(received.items.first.extra, isEmpty);
    expect(received.phase, DownloadJobPhase.queued);
    expect(DownloadJobs(relay.cat).tryStart(job.uid), isFalse);
    expect(
      DownloadJobs(relay.cat).reportProgress(
        job.uid,
        DownloadJobProgress(phase: DownloadJobPhase.failed, items: []),
      ),
      isFalse,
    );
    expect(
      jobs.tryStart(job.uid, phase: DownloadJobPhase.waitingForHandover),
      isTrue,
    );
    expect(jobs.tryStart(job.uid), isFalse);
    pull(phone, host);
    expect(
      DownloadJobs(phone.cat).get(job.uid)!.phase,
      DownloadJobPhase.waitingForHandover,
    );
  });

  test('out of order progress and Stop converge through replay', () {
    final phone = device('a'), host = device('b'), stop = device('c');
    final reverse = device('d');
    final request = enqueue(phone, host);
    final uid = request.uid;
    pull(host, phone);
    pull(stop, phone);
    final jobs = DownloadJobs(host.cat);
    expect(jobs.tryStart(uid), isTrue);
    final first = DownloadItemProgress(
      state: DownloadItemState.done,
      bytesReceived: files.first.size,
      bytesTotal: files.first.size,
      resultFormat: 'AAC 320',
      resultDevice: host.uid,
    );
    final paused = DownloadJobProgress(
      phase: DownloadJobPhase.pausedInUse,
      message: 'Soulseek is in use on your phone',
      items: [first, const DownloadItemProgress()],
    );
    expect(jobs.reportProgress(uid, paused), isTrue);
    expect(jobs.reportProgress(uid, paused), isFalse);
    final stopping = DownloadJobs(stop.cat);
    expect(stopping.requestCancel(uid), isTrue);
    expect(stopping.get(uid)!.phase, DownloadJobPhase.queued);
    expect(stopping.requestCancel(uid), isFalse);

    final rows = host.engine.pull({}).where((r) => r.key == uid).toList();
    final cancel = stop.engine
        .pull({})
        .singleWhere((r) => r.key == uid && r.field == 'cancel');
    reverse.engine.apply([cancel, rows.last]);
    expect(DownloadJobs(reverse.cat).get(uid), isNull);
    reverse.engine.apply(rows.reversed.toList());
    expect(DownloadJobs(reverse.cat).get(uid)!.cancelRequested, isTrue);
    expect(
      DownloadJobs(reverse.cat).get(uid)!.phase,
      DownloadJobPhase.pausedInUse,
    );
    pull(host, reverse);
    expect(jobs.get(uid)!.cancelRequested, isTrue);
    expect(jobs.reportProgress(uid, paused), isFalse);
    final cancelled = DownloadJobProgress(
      phase: DownloadJobPhase.cancelled,
      items: [first, const DownloadItemProgress()],
    );
    expect(jobs.reportProgress(uid, cancelled), isTrue);
    expect(jobs.reportProgress(uid, paused), isFalse);
    settle([phone, host, stop, reverse], page: 1);
    for (final dev in [phone, host, stop, reverse]) {
      dev.engine.apply([...rows, cancel, ...rows]);
      final job = DownloadJobs(dev.cat).get(uid)!;
      expect(job.phase, DownloadJobPhase.cancelled);
      expect(job.cancelRequested, isTrue);
      expect(job.progress.items.first.bytesReceived, files.first.size);
      expect(job.progress.items.first.resultFormat, 'AAC 320');
      expect(job.progress.items.first.resultDevice, host.uid);
      expect(job.progress.items.last.state, DownloadItemState.queued);
    }
  });

  test('a synced peer failure can retry its exact alternate file only', () {
    final phone = device('a'), host = device('b');
    final here = DownloadJobs(phone.cat), there = DownloadJobs(host.cat);
    final job = here.enqueue(
      targetDevice: host.uid,
      source: 'soulseek',
      tier: 'mp3',
      items: [
        files.first,
        files.last.copyWith(
          peerFiles: const [
            PeerFileOffer(
              'cara',
              r'Other\02 – Next.flac',
              505,
              AudioQuality.unknown,
            ),
          ],
        ),
      ],
    );
    pull(host, phone);
    expect(there.tryStart(job.uid), isTrue);
    expect(
      there.reportProgress(
        job.uid,
        DownloadJobProgress(
          phase: DownloadJobPhase.failed,
          items: const [
            DownloadItemProgress(
              state: DownloadItemState.done,
              resultFormat: 'AAC 320',
              resultDevice: 'Host',
            ),
            DownloadItemProgress(
              state: DownloadItemState.failed,
              failureCode: 'peer',
              message: 'The peer went offline.',
            ),
          ],
        ),
      ),
      isTrue,
    );
    pull(phone, host);
    final alternative = here.get(job.uid)!.otherPeerFiles().single;
    expect(alternative.peer?.username, 'cara');
    expect(alternative.filename, r'Other\02 – Next.flac');
    expect(alternative.size, 505);
    expect(alternative.tryAnotherPeer(), isNull);
  });

  test('Stop before claim skips the job and a concurrent finish stands', () {
    final phone = device('a'), host = device('b'), stop = device('c');
    final jobs = DownloadJobs(host.cat);
    final stopping = DownloadJobs(stop.cat);
    final preflight = enqueue(phone, host);
    pull(stop, phone);
    expect(stopping.requestCancel(preflight.uid), isTrue);
    pull(host, stop, page: 1);
    expect(jobs.tryStart(preflight.uid), isFalse);
    expect(jobs.get(preflight.uid)!.phase, DownloadJobPhase.cancelled);
    pull(stop, host);
    expect(stopping.get(preflight.uid)!.phase, DownloadJobPhase.cancelled);

    final finished = DownloadJobs(phone.cat).enqueue(
      targetDevice: host.uid,
      source: 'soulseek',
      tier: 'cd',
      items: [album],
    );
    pull(host, phone);
    pull(stop, phone);
    expect(jobs.tryStart(finished.uid), isTrue);
    expect(
      jobs.reportProgress(
        finished.uid,
        DownloadJobProgress(
          phase: DownloadJobPhase.done,
          items: [
            DownloadItemProgress(
              state: DownloadItemState.done,
              resultFormat: '16-bit FLAC',
              resultDevice: host.uid,
            ),
          ],
        ),
      ),
      isTrue,
    );
    expect(stopping.requestCancel(finished.uid), isTrue);
    settle([phone, host, stop]);
    for (final dev in [phone, host, stop]) {
      final job = DownloadJobs(dev.cat).get(finished.uid)!;
      expect(job.phase, DownloadJobPhase.done);
      expect(job.cancelRequested, isTrue);
    }
    expect(stopping.requestCancel(finished.uid), isFalse);
  });

  test('an older catalogue relays job cells and projects them on upgrade', () {
    final phone = device('a'), host = device('b'), legacy = device('c');
    final viewer = device('d');
    final job = enqueue(phone, host);
    pull(host, phone);
    final jobs = DownloadJobs(host.cat);
    expect(jobs.tryStart(job.uid), isTrue);
    expect(
      jobs.reportProgress(
        job.uid,
        DownloadJobProgress(
          phase: DownloadJobPhase.failed,
          items: const [
            DownloadItemProgress(
              state: DownloadItemState.failed,
              failureCode: 'peer_offline',
              message: 'The source went offline',
            ),
            DownloadItemProgress(),
          ],
        ),
      ),
      isTrue,
    );
    final song = legacy.uidOf(legacy.addSong('kept.flac', {'title': 'Kept'}));
    final db = legacy.db;
    db.execute('DROP TABLE download_jobs');
    db.execute("DELETE FROM sync_state WHERE k = 'download_jobs_read'");
    db.execute('PRAGMA user_version = 42');
    // A pre-O2 SyncEngine stores unknown cells and vectors but has no
    // materializer. Reproduce its stored data before opening with 5.2.
    for (final row in host.engine.pull({}).where((r) => r.key == job.uid)) {
      db.execute(
        'INSERT INTO sync_log (origin, seq, entity, key, field, value, clock) '
        'VALUES (?, ?, ?, ?, ?, ?, ?)',
        [
          row.origin,
          row.seq,
          row.entity,
          row.key,
          row.field,
          row.value,
          row.clock,
        ],
      );
    }
    legacy.engine.mergeVector(host.engine.vector());
    pull(viewer, legacy, page: 1);
    final fromOldPeer = DownloadJobs(viewer.cat).get(job.uid)!;
    expect(fromOldPeer.phase, DownloadJobPhase.failed);
    expect(fromOldPeer.progress.items.first.failureCode, 'peer_offline');
    final oldVector = legacy.engine.vector();

    final cat = Catalogue(db);
    final upgraded = SyncEngine.attach(cat);
    final restored = DownloadJobs(cat).get(job.uid)!;
    expect(upgraded.vector(), oldVector);
    expect(schemaVersionOf(db), kSchemaVersion);
    expect(db.select('PRAGMA user_version').single.values.single, 42);
    expect(cat.songIdByUid(song), isNotNull);
    expect(restored.requestedBy, phone.uid);
    expect(restored.phase, DownloadJobPhase.failed);
    expect(restored.progress.items.first.message, 'The source went offline');
    SyncEngine.attach(Catalogue(db));
    expect(upgraded.vector(), oldVector);
    expect(DownloadJobs(cat).list().single.uid, job.uid);
  });

  test('rejects Soulseek folders and incomplete file coordinates', () {
    final phone = device('a'), host = device('b');
    final jobs = DownloadJobs(phone.cat);
    final vector = phone.engine.vector();
    for (final item in const [
      SearchResult(source: 'soulseek', kind: SearchKind.album, id: 'folder'),
      SearchResult(
        source: 'soulseek',
        kind: SearchKind.track,
        id: 'file',
        filename: r'Folder\file.flac',
        peer: PeerOffer(username: 'ann'),
      ),
      SearchResult(source: 'library', kind: SearchKind.track, id: 'x'),
    ]) {
      expect(
        () => jobs.enqueue(
          targetDevice: host.uid,
          source: 'soulseek',
          tier: 'hires',
          items: [item],
        ),
        throwsArgumentError,
      );
    }
    expect(jobs.list(), isEmpty);
    expect(phone.engine.vector(), vector);
  });
}
