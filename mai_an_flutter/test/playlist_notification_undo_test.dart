import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/playlist_undo.dart';
import 'package:mai_an_lab/player/queue_store.dart';

void main() {
  test(
    'an iPhone Undo survives a new process and consumes only the current removal once',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final first = PlaylistUndo(Prefs(dir.path));
      final older = await first.remember(1, ['a'], ['a', 'b']);
      final target = await first.remember(2, ['b'], ['b', 'c']);
      final restarted = Prefs(dir.path);
      await restarted.load();
      final undo = PlaylistUndo(restarted);
      var calls = 0;
      Future<String?> restore(
        int id,
        List<String> paths,
        List<String> order,
      ) async {
        calls++;
        expect(id, 2);
        expect(paths, ['b']);
        expect(order, ['b', 'c']);
        return null;
      }

      await undo.restore(older.split(':').last, restore);
      await Future.wait(
        List.generate(2, (_) => undo.restore(target.split(':').last, restore)),
      );
      expect(calls, 1);
    },
  );
}
