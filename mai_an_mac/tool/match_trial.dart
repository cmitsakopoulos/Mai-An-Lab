// What the automatic matcher would do to a library, without doing it. The
// database is opened read-only and nothing is written but the report.
//
//   dart run tool/match_trial.dart <catalogue.db> [--sample 60] [--seed 1]
//       [--seconds 300] [--agent "name/version ( url )"] [--report out.json]
//
// It sends titles, artists and ISRCs of the songs looked up to Deezer,
// MusicBrainz and (for unsettled ones) iTunes.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mai_an_core/song_match.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> main(List<String> args) async {
  String? opt(String name) {
    final i = args.indexOf('--$name');
    return i < 0 || i + 1 >= args.length ? null : args[i + 1];
  }

  if (args.isEmpty || args.first.startsWith('--')) {
    stderr.writeln('usage: match_trial.dart <catalogue.db> [--sample n]');
    exitCode = 64;
    return;
  }
  final db = sqlite3.open(args.first, mode: OpenMode.readOnly);
  final songs = songsToMatch(db, all: true)
    ..shuffle(Random(int.parse(opt('seed') ?? '1')));
  db.close();
  final n = min(songs.length, int.parse(opt('sample') ?? '60'));
  final matcher = SongMatcher.standard(
    userAgent: opt('agent') ?? 'music-metadata-check/0.1',
  );
  final watch = Stopwatch()..start();
  final out = <SongFinding>[];
  final limit = int.parse(opt('seconds') ?? '300');
  await for (final f in matcher.matchAll(songs.take(n))) {
    out.add(f);
    if (watch.elapsed.inSeconds > limit) break;
    if (out.length % 10 == 0) stderr.writeln('${out.length} of $n');
  }
  matcher.close();

  int of(bool Function(SongFinding f) t) => out.where(t).length;
  print(
    '${out.length} of ${songs.length} songs in ${watch.elapsed.inSeconds} s',
  );
  for (final v in Verdict.values) {
    print('  ${v.name.padRight(11)} ${of((f) => f.verdict == v)}');
  }
  for (final s in ['deezer', 'musicbrainz', 'itunes']) {
    print(
      '  $s: fits ${of((f) => (f.best[s]?.fit.index ?? 0) >= Fit.good.index)}'
      ', not reached ${of((f) => f.unavailable.containsKey(s))}',
    );
  }
  for (final a in FieldAction.values) {
    final by = <String, int>{};
    for (final f in out.expand((f) => f.fields).where((x) => x.action == a)) {
      by[f.field] = (by[f.field] ?? 0) + 1;
    }
    print('  ${a.name}: $by');
  }
  print(
    '  covers ${of((f) => f.covers.isNotEmpty)}, '
    'artist pictures ${of((f) => f.artists.values.any((a) => a.picture != null))}',
  );
  final report = opt('report');
  if (report != null) {
    File(
      report,
    ).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(out));
  }
  exit(0); // without waiting for questions still under way
}
