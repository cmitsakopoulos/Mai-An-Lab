// What a sync does, played slowly enough to be seen (sync_show.dart), and the
// words for a round.
import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

void main() {
  late DateTime at;
  late SyncShow show;
  const into = SyncStep.moving(incoming: true, rows: 3);
  const out = SyncStep.moving(incoming: false, rows: 12);
  void pass(int ms) => at = at.add(Duration(milliseconds: ms));
  String? now() => show.now?.toString();

  setUp(() {
    at = DateTime(2026);
    show = SyncShow(clock: () => at);
  });

  test('a round over at once is played one step after the other', () {
    show
      ..add(const SyncStep.comparing(), hold: true)
      ..add(into, hold: true)
      ..add(out, hold: true)
      ..end();
    expect(now(), 'comparing');
    pass(700);
    expect(now(), 'getting 3');
    expect(show.wait, show.least);
    pass(1500);
    expect(now(), 'sending 12');
    pass(1500);
    expect(now(), isNull);
    expect(show.wait, isNull);
  });

  test('pages add up, and the last step stays until the end', () {
    show
      ..add(out, hold: true)
      ..add(out, hold: true);
    pass(60000);
    expect(now(), 'sending 24');
    expect(show.wait, isNull);
    // A slow step makes room at once.
    show.add(into, hold: true);
    expect(now(), 'getting 3');
    show.end();
    pass(1499);
    expect(now(), 'getting 3');
    pass(1);
    expect(now(), isNull);
  });

  test('changes stay the news when the two compare again', () {
    show
      ..add(into)
      ..add(const SyncStep.comparing());
    expect(now(), 'getting 3');
    pass(1500);
    expect(now(), isNull);
  });

  test('a round in words', () {
    String said(int pulled, int pushed) => SyncReport(
      peer: 'x',
      peerName: 'X',
      pulled: pulled,
      pushed: pushed,
      complete: true,
    ).said;
    expect(said(0, 0), 'Already in sync');
    expect(said(1, 0), 'Got 1 change');
    expect(said(0, 12), 'Sent 12 changes');
    expect(said(3, 1), 'Sent 1 change, got 3');
    expect(const SyncStep.comparing().said, 'Comparing…');
    expect((into.said, out.said), ('Getting 3 changes', 'Sending 12 changes'));
  });
}
