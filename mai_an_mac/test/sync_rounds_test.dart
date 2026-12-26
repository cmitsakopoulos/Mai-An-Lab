import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/sync_rounds.dart';

void main() {
  Map<String, Object?>? flow(SyncRounds r, String uid) =>
      r.flows().where((f) => f.uid == uid).firstOrNull?.toJson();

  test('a round shows which way it goes, and leaves when it is over', () async {
    var told = 0;
    final r = SyncRounds(onChange: () => told++);
    addTearDown(r.close);
    r.show('box', const SyncStep.comparing(), hold: true);
    expect(flow(r, 'box')!['what'], 'sync');
    expect(flow(r, 'box')!.containsKey('rows'), isFalse);
    r
      ..show('box', const SyncStep.moving(incoming: true, rows: 3), hold: true)
      ..show('box', const SyncStep.moving(incoming: false, rows: 2), hold: true)
      ..end('box');
    final seen = <String>{};
    final end = DateTime.now().add(const Duration(seconds: 15));
    while (flow(r, 'box') != null && DateTime.now().isBefore(end)) {
      final f = flow(r, 'box')!;
      seen.add('${f['to_them']} ${f['rows']}');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(r.flows(), isEmpty);
    // What came from it, then what went to it, each long enough to be seen.
    expect(seen, containsAllInOrder(['false 3', 'true 2']));
    expect(told, greaterThan(2));
  });

  test('a phone is waited for, and what it moved is counted', () async {
    final r = SyncRounds(
      onChange: () {},
      quiet: const Duration(milliseconds: 200),
    );
    addTearDown(r.close);
    r
      ..came('Pixel', got: 9)
      ..ask();
    final answer = r.settled('Pixel', max: const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    r
      ..came('Pixel', got: 2)
      ..came('Pixel', got: 1, sent: 4);
    expect(await answer, (got: 3, sent: 4));
    r.ask();
    expect(
      await r.settled('Pixel', max: const Duration(milliseconds: 300)),
      isNull,
    );
  });
  test('hello then silence cannot establish completion', () async {
    final rounds = SyncRounds(onChange: () {}, quiet: Duration.zero);
    addTearDown(rounds.close);
    rounds.came('phone');
    final summary = SyncSummary();
    expect(summary.said, isNull);
    summary.phone((await rounds.settled('phone', max: Duration.zero))!);
    expect(summary.said, 'Phone sync not confirmed');
    summary.phone((got: 1, sent: 2));
    expect(summary.said, 'Sent 1 change, got 2. Phone sync not confirmed');
  });

  test('a later complete computer round cannot hide an interrupted peer', () {
    SyncReport peer(bool ok) => SyncReport(
      peer: 'p',
      peerName: 'P',
      pulled: 0,
      pushed: 0,
      complete: ok,
    );
    final summary = SyncSummary()..computer(peer(true));
    expect(summary.said, 'Already in sync');
    summary
      ..computer(peer(false))
      ..computer(peer(true));
    expect(summary.said, 'Sync incomplete');
    summary.phone((got: 0, sent: 1));
    expect(
      summary.said,
      'Got 1 change. Sync incomplete. Phone sync not confirmed',
    );
  });
}
