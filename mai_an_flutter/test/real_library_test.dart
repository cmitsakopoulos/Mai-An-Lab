// Opt-in smoke test against a real library.db written by the Python app:
//   LIBRARY_DB=/path/to/library.db flutter test test/real_library_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';

import 'support/flet_reference.dart';

void main() {
  final path =
      Platform.environment['LIBRARY_DB'] ?? fletGolden('library.db')?.path;
  test(
    'loads tracks and stations from a real library',
    () async {
      final sw = Stopwatch()..start();
      final repo = await LibraryRepository.open(path!);
      addTearDown(repo.close);
      final tracks = await repo.allTracks();
      expect(tracks, isNotEmpty);
      final tTracks = sw.elapsedMilliseconds;
      final g = await repo.stations();
      expect(g.paths, isNotEmpty);
      final tGraph = sw.elapsedMilliseconds - tTracks;
      final paths = {for (final t in tracks) t.path};
      final seed = g.paths[g.length ~/ 2];
      final ws = Stopwatch()..start();
      final walk = g.walk(seed, length: 10);
      final tWalk = ws.elapsedMicroseconds;
      // ignore: avoid_print
      print(
        'tracks=${tracks.length} ($tTracks ms)  graph=${g.length}x${g.dim} '
        'artists=${g.graph.length} tags=${g.graph.tags.length} '
        'skipped=${g.skipped} ($tGraph ms)  walk=$tWalk µs',
      );
      expect(walk, isNotEmpty);
      expect(paths.containsAll([seed, ...walk]), isTrue);
    },
    skip: path == null ? 'set LIBRARY_DB to run' : false,
  );
}
