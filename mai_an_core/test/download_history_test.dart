import 'package:mai_an_core/download_history.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

void main() {
  Dev device(String name) {
    final dev = Dev(name, seed: name.codeUnitAt(0));
    addTearDown(dev.close);
    return dev;
  }

  DownloadRecord sample(
    int n, {
    String deviceUid = 'phone-1',
    DownloadOutcome outcome = DownloadOutcome.done,
    String? reason,
  }) => DownloadRecord(
    id: 'rec-$n',
    title: 'Album $n',
    artist: 'Artist $n',
    kind: 'album',
    source: 'qobuz',
    tier: 'cd',
    format: 'FLAC',
    deviceUid: deviceUid,
    deviceName: deviceUid == 'phone-1' ? 'Pixel' : 'Mac',
    startedAt: 1000 + n * 10,
    finishedAt: 2000 + n * 10,
    outcome: outcome,
    reason: reason,
    trackUids: ['t-$n-1', 't-$n-2'],
    trackCount: 2,
  );

  test('record, list newest-first, update, remove, and clear', () {
    final phone = device('a');
    final h = DownloadHistory(phone.cat);

    h.record(sample(1));
    h.record(sample(3));
    h.record(sample(2, outcome: DownloadOutcome.failed, reason: 'Offline'));

    final listed = h.list();
    expect([for (final r in listed) r.id], ['rec-3', 'rec-2', 'rec-1']);
    expect(listed[1].outcome, DownloadOutcome.failed);
    expect(listed[1].reason, 'Offline');
    expect(listed.first.trackUids, ['t-3-1', 't-3-2']);

    h.remove('rec-2');
    expect([for (final r in h.list()) r.id], ['rec-3', 'rec-1']);

    h.clear();
    expect(h.list(), isEmpty);
  });

  test('household-wide cap keeps newest 50 records', () {
    final phone = device('a');
    final h = DownloadHistory(phone.cat);

    for (var i = 1; i <= 55; i++) {
      h.record(sample(i));
    }
    final listed = h.list();
    expect(listed, hasLength(DownloadHistory.maxRecords));
    expect(listed.first.id, 'rec-55');
    expect(listed.last.id, 'rec-6');
  });

  test('records, removals, cap pruning and clear sync between two peers', () {
    final phone = device('a'), mac = device('b');
    final hp = DownloadHistory(phone.cat);
    final hm = DownloadHistory(mac.cat);

    hp.record(sample(1, deviceUid: phone.uid));
    hm.record(sample(2, deviceUid: mac.uid));
    settle([phone, mac]);

    expect([for (final r in hp.list()) r.id], ['rec-2', 'rec-1']);
    expect([for (final r in hm.list()) r.id], ['rec-2', 'rec-1']);

    // Removing on Mac removes on Phone after sync.
    hm.remove('rec-1');
    settle([phone, mac]);
    expect([for (final r in hp.list()) r.id], ['rec-2']);
    expect([for (final r in hm.list()) r.id], ['rec-2']);

    // Clear on Phone clears on Mac after sync.
    hp.clear();
    settle([phone, mac]);
    expect(hp.list(), isEmpty);
    expect(hm.list(), isEmpty);
  });
}
