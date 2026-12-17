// The Mac copying the songs only this phone holds for its queue, so they
// play on while the phone is locked.
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/mac_copy_hold.dart';

class _Grant implements CopyGrant {
  final progress_ = <(int, int, String)>[];
  bool? ended;
  @override
  void progress(int done, int total, String detail) =>
      progress_.add((done, total, detail));
  @override
  Future<void> end({required bool success}) async => ended = success;
}

void main() {
  test('holds while the parts come, with progress, and lets go after the '
      'last part of the last song', () {
    fakeAsync((async) {
      final said = <String>[];
      var changes = 0;
      final grants = <_Grant>[];
      final titles = <String>[];
      final hold = MacCopyHold(
        computer: () => 'Studio Mac',
        say: said.add,
        onChange: () => changes++,
        grant: (title, path, paused) async {
          titles.add(title);
          final g = _Grant();
          grants.add(g);
          return g;
        },
      );
      hold.served({'i': 0, 'n': 2}, '/a.flac', 0, 50, 100);
      async.flushMicrotasks();
      expect(hold.active, isTrue);
      expect(changes, 1);
      expect(titles, ['Copying songs to Studio Mac']);
      expect(said.single, contains('2 songs to Studio Mac'));
      hold.served({'i': 0, 'n': 2}, '/a.flac', 50, 50, 100);
      hold.served({'i': 1, 'n': 2}, '/b.flac', 0, 60, 120);
      expect(grants.single.progress_.last, (1500, 2000, 'Song 2 of 2'));
      expect(hold.active, isTrue);
      hold.served({'i': 1, 'n': 2}, '/b.flac', 60, 60, 120);
      async.flushMicrotasks();
      expect(hold.active, isFalse);
      expect(changes, 2);
      expect(grants.single.ended, isTrue);
      expect(said.last, contains('plays on if this iPhone locks'));
    });
  });

  test('lets go when no part comes for a while (the queue changed)', () {
    fakeAsync((async) {
      final said = <String>[];
      final hold = MacCopyHold(computer: () => 'Mac', say: said.add);
      hold.served({'i': 0, 'n': 3}, '/a.flac', 0, 10, 100);
      async.elapse(const Duration(seconds: 11));
      expect(hold.active, isTrue);
      hold.served({'i': 0, 'n': 3}, '/a.flac', 10, 10, 100);
      async.elapse(const Duration(seconds: 11));
      expect(hold.active, isTrue);
      async.elapse(const Duration(seconds: 2));
      expect(hold.active, isFalse);
      expect(said, hasLength(1), reason: 'no "ready" for an unfinished copy');
    });
  });

  test('iOS taking the time back ends the hold', () {
    fakeAsync((async) {
      late void Function(String) pause;
      final g = _Grant();
      var changes = 0;
      final hold = MacCopyHold(
        computer: () => 'Mac',
        onChange: () => changes++,
        grant: (title, path, paused) async {
          pause = paused;
          return g;
        },
      );
      hold.served({'i': 0, 'n': 1}, '/a.flac', 0, 10, 100);
      async.flushMicrotasks();
      pause('Background time ended.');
      async.flushMicrotasks();
      expect(hold.active, isFalse);
      expect(g.ended, isFalse);
      expect(changes, 2);
    });
  });
}
