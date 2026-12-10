import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/link_journal.dart';
import 'package:mai_an_lab/network/phone_journal.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('pj'));
  tearDown(() => dir.deleteSync(recursive: true));

  test(
    'sends each computer what it lacks, once, and survives a restart',
    () async {
      final pj = PhoneJournal.open(dir.path);
      pj.record('screen', {'on': false});
      pj.record('link.down', {'reason': 'x'});
      final got = <String, List<int>>{};
      Future<int> Function(List<Map<String, Object?>>) to(String who) =>
          (events) async {
            final list = got.putIfAbsent(who, () => []);
            list.addAll(events.map((e) => e['seq']! as int));
            return list.last;
          };
      await pj.flush('Mac', to('Mac'));
      await pj.flush('Mac', to('Mac'));
      expect(got['Mac'], [1, 2]);
      pj.record('link.up', {});
      final again = PhoneJournal.open(dir.path);
      await again.flush('Mac', to('Mac'));
      await again.flush('Server', to('Server'));
      expect(got['Mac'], [1, 2, 3]);
      expect(got['Server'], [1, 2, 3]);
    },
  );

  test('a failed send keeps the rest for next time', () async {
    final pj = PhoneJournal(LinkJournal(), cursorFile: File('${dir.path}/c'));
    pj.record('a', {});
    await pj.flush('Mac', (_) async => throw const SocketException('gone'));
    var sent = 0;
    await pj.flush('Mac', (e) async {
      sent += e.length;
      return 1;
    });
    expect(sent, 1);
  });
}
