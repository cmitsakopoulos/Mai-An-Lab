/// The same release from several people as one result (5.2 E1), with the
/// best source picked (E2) and gappy folders marked (E4).
///
/// Works on the Soulseek result maps (see [SearchResult]): file rows carry
/// `id`, `filename`, `size`, `quality` and the peer's `username`,
/// `free_slot`, `queue_length`, `upload_speed`; folder rows carry `id`,
/// `folder` and the same peer fields, and their files come from a lookup.
///
/// A false match costs more than a missed match. Two copies
/// fold together only when they have the same files by cleaned name, the
/// same count, the same format and quality as far as the peers said, and
/// every file's size within [kGroupSizeTolerance] of the other's.
library;

import 'dart:convert';

import 'search_result.dart';
import 'search_refine.dart';
import 'text_fold.dart';

/// Sizes of the same file from two people may differ by tags and padding;
/// more than this and it is a different encode or edition.
const kGroupSizeTolerance = 0.03;

/// `03 - Title.flac`, `03. Title.flac`, `A1 Title.mp3`
/// → `title`: lower case, accents folded, track numbers, extension and
/// punctuation gone, spaces collapsed.
String cleanTrackName(String filename) {
  var s = filename.split(RegExp(r'[\\/]')).last;
  final dot = s.lastIndexOf('.');
  if (dot > 0) s = s.substring(0, dot);
  s = s.replaceFirst(
    RegExp(r'^\s*(?:[A-Da-d]?\d{1,3})(?:\s*[-._)]\s*|\s+)'),
    '',
  );
  s = fold(s);
  s = s.replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();
  return s;
}

/// The leading track number of a file name, when it has one.
int? trackNumber(String filename) {
  final base = filename.split(RegExp(r'[\\/]')).last;
  final m = RegExp(r'^\s*(?:[A-Da-d])?(\d{1,3})\b').firstMatch(base);
  if (m == null) return null;
  final n = int.parse(m.group(1)!);
  return n == 0 ? null : n;
}

/// Numbers missing between 1 and the highest track number of [filenames]
/// (E4). Empty when nothing is missing or the files aren't numbered.
List<int> numberingGaps(Iterable<String> filenames) {
  final nums = <int>{for (final f in filenames) ?trackNumber(f)};
  // Unnumbered folders, or numbering that looks like something else (a
  // year, a catalogue number), say nothing.
  if (nums.length < 2) return const [];
  final top = nums.reduce((a, b) => a > b ? a : b);
  if (top > 99 || top > nums.length * 3) return const [];
  return [
    for (var i = 1; i <= top; i++)
      if (!nums.contains(i)) i,
  ];
}

/// Whether a copy of quality [q] gives the tier without making it worse
/// (C1/E2): `mp3` (High) wants lossy ≥ 320 kbps or lossless to convert;
/// `cd` wants 16-bit lossless (24-bit converts down where ffmpeg runs);
/// `hires` wants the best copy, preferring Hi-Res. An empty tier ("ask")
/// matches everything.
int tierFit(AudioQuality q, String tier) {
  switch (tier) {
    case 'mp3':
      if (!q.lossless) return (q.bitRate ?? 0) >= 320 ? 0 : 2;
      return 1; // lossless: downloaded and converted to AAC 320
    case 'cd':
      if (!q.lossless) return 2;
      return (q.bitDepth ?? 16) <= 16 ? 0 : 1;
    case 'hires':
      if (!q.lossless) return 2;
      return q.hiRes ? 0 : 1;
    default:
      return 0;
  }
}

/// E2: matches the tier ≫ free slot ≫ short queue > fast upload. Negative
/// when [a] is the better source.
int compareSources(
  Map<String, Object?> a,
  Map<String, Object?> b, {
  required String tier,
  AudioQuality? Function(Map<String, Object?> m)? qualityOf,
  bool breakTies = true,
}) {
  AudioQuality q(Map<String, Object?> m) =>
      qualityOf?.call(m) ?? SearchRefine.fileQuality(m) ?? AudioQuality.unknown;
  if (tier.isNotEmpty) {
    final fit = tierFit(q(a), tier).compareTo(tierFit(q(b), tier));
    if (fit != 0) return fit;
  }
  final slot = (b['free_slot'] == true ? 1 : 0).compareTo(
    a['free_slot'] == true ? 1 : 0,
  );
  if (slot != 0) return slot;
  final queue = _int(a['queue_length']).compareTo(_int(b['queue_length']));
  if (queue != 0) return queue;
  final speed = _int(b['upload_speed']).compareTo(_int(a['upload_speed']));
  if (speed != 0 || !breakTies) return speed;
  return _str(
    a['id'] ?? a['member_id'],
  ).compareTo(_str(b['id'] ?? b['member_id']));
}

/// The underlying peer file/folder id (`user|path`) for [row]'s active
/// source, whether [row] is a grouped row (`sources[best_source].member_id`)
/// or an ungrouped row (`row['id']`).
String activeMemberId(Map<String, Object?> row) {
  final sources = row['sources'];
  if (sources is List && sources.isNotEmpty) {
    final idx = _int(row['best_source']).clamp(0, sources.length - 1);
    final chosen = sources[idx];
    if (chosen is Map && chosen['member_id'] is String) {
      return chosen['member_id']! as String;
    }
  }
  return _str(row['id']);
}

/// Returns a copy of [group] with `sources[index]` promoted as the active
/// source (`best_source`, peer availability/speed, `size`, `folder` or
/// `filename`, and `quality`). Returns [group] unchanged when [group] has no
/// `sources` list or [index] is out of bounds.
Map<String, Object?> selectGroupSource(Map<String, Object?> group, int index) {
  final sources = group['sources'];
  if (sources is! List || index < 0 || index >= sources.length) return group;
  final picked = sources[index];
  if (picked is! Map) return group;
  final out = Map<String, Object?>.of(group);
  out['best_source'] = index;
  if (picked['username'] != null) out['username'] = picked['username'];
  out['free_slot'] = picked['free_slot'] == true;
  out['queue_length'] = _int(picked['queue_length']);
  out['upload_speed'] = _int(picked['upload_speed']);
  if (picked['size'] != null) out['size'] = _int(picked['size']);
  if (picked['folder'] != null) out['folder'] = picked['folder'];
  if (picked['filename'] != null) out['filename'] = picked['filename'];
  if (picked['quality'] != null) out['quality'] = picked['quality'];
  return out;
}

/// Folds Soulseek files that are the same track into one row each (E1),
/// sources best first (E2). Groups come out best first: by their best
/// source, then by how many people have it. Each row is the best source's
/// map with `id`/`group_id`, `source_count`, `sources` (each with
/// `member_id`) and `best_source` (0) added.
List<Map<String, Object?>> groupTracks(
  List<Map<String, Object?>> tracks, {
  String tier = '',
}) {
  final buckets = <String, List<List<Map<String, Object?>>>>{};
  for (final t in tracks) {
    final key = _trackKey(t);
    final clusters = buckets.putIfAbsent(key, () => []);
    final size = _int(t['size']);
    final home = clusters.where(
      (c) => c.every((m) => _near(_int(m['size']), size)),
    );
    if (home.isEmpty) {
      clusters.add([t]);
    } else {
      // One person sharing the same file twice is still one source.
      final c = home.first;
      if (!c.any((m) => m['username'] == t['username'])) c.add(t);
    }
  }
  final out = <Map<String, Object?>>[
    for (final MapEntry(:key, value: clusters) in buckets.entries)
      for (final c in clusters) _groupRow(key, c, tier: tier, isFolder: false),
  ];
  _rankGroups(out, tier);
  return out;
}

/// Folds Soulseek folders that hold the same release into one row each
/// (E1), sources best first (E2); folders with numbering gaps are marked
/// `incomplete` with their `missing` numbers and ranked after complete
/// ones (E4). [filesOf] gives every file in the share, including the ones
/// hidden by a file filter.
List<Map<String, Object?>> groupFolders(
  List<Map<String, Object?>> folders, {
  required List<Map<String, Object?>> Function(Map<String, Object?> folder)
  filesOf,
  String tier = '',
}) {
  final buckets = <String, List<List<(Map<String, Object?>, List<int>)>>>{};
  final filesById = <String, List<Map<String, Object?>>>{};
  for (final f in folders) {
    final entries =
        [
          for (final file in filesOf(f))
            (key: _trackKey(file), size: _int(file['size']), file: file),
        ]..sort((a, b) {
          final key = a.key.compareTo(b.key);
          return key != 0 ? key : a.size.compareTo(b.size);
        });
    final files = [for (final entry in entries) entry.file];
    if (files.isEmpty) continue;
    filesById[_str(f['id'])] = files;
    final key = jsonEncode([for (final entry in entries) entry.key]);
    final sizes = [for (final x in files) _int(x['size'])];
    final clusters = buckets.putIfAbsent(key, () => []);
    final home = clusters.where((c) {
      for (final (_, memberSizes) in c) {
        for (var i = 0; i < sizes.length; i++) {
          if (!_near(memberSizes[i], sizes[i])) return false;
        }
      }
      return true;
    });
    if (home.isEmpty) {
      clusters.add([(f, sizes)]);
    } else if (!home.first.any((m) => m.$1['username'] == f['username'])) {
      home.first.add((f, sizes));
    }
  }
  final out = <Map<String, Object?>>[];
  for (final MapEntry(:key, value: clusters) in buckets.entries) {
    for (final c in clusters) {
      final members = [for (final (f, _) in c) f];
      final row = _groupRow(
        key,
        members,
        tier: tier,
        isFolder: true,
        files: filesById,
      );
      final best =
          filesById[_str((row['sources']! as List).first['member_id'])]!;
      final gaps = numberingGaps([for (final x in best) _str(x['filename'])]);
      row['incomplete'] = gaps.isNotEmpty;
      if (gaps.isNotEmpty) row['missing'] = gaps;
      row['num_tracks'] = best.length;
      row['size'] = best.fold<int>(0, (sum, x) => sum + _int(x['size']));
      // The best copy's quality, so groups can be ranked by the tier too.
      if (best.first['quality'] case final q?) row['quality'] = q;
      out.add(row);
    }
  }
  _rankGroups(out, tier);
  return out;
}

Map<String, Object?> _groupRow(
  String key,
  List<Map<String, Object?>> members, {
  required String tier,
  required bool isFolder,
  Map<String, List<Map<String, Object?>>>? files,
}) {
  // The anchor (first to arrive) names the group, so its id stays put as
  // more people answer (the list keeps rows by id, P3).
  final anchor = _str(members.first['id']);
  final gid = 'g:${_hash(key)}:$anchor';
  AudioQuality? folderQuality(Map<String, Object?> m) {
    final fs = files?[_str(m['id'])];
    if (fs == null || fs.isEmpty) return null;
    return SearchRefine.fileQuality(fs.first);
  }

  final ranked = [...members]
    ..sort(
      (a, b) => compareSources(
        a,
        b,
        tier: tier,
        qualityOf: isFolder ? folderQuality : null,
      ),
    );
  final best = ranked.first;
  return {
    ...best,
    'id': gid,
    'group_id': gid,
    'source_count': ranked.length,
    'best_source': 0,
    'sources': [
      for (final m in ranked)
        {
          'member_id': _str(m['id']),
          'username': m['username'],
          'free_slot': m['free_slot'] == true,
          'queue_length': _int(m['queue_length']),
          'upload_speed': _int(m['upload_speed']),
          'size': isFolder && files?[_str(m['id'])] != null
              ? files![_str(m['id'])]!.fold<int>(
                  0,
                  (sum, x) => sum + _int(x['size']),
                )
              : _int(m['size']),
          if (isFolder) 'folder': m['folder'],
          if (!isFolder && m['filename'] != null) 'filename': m['filename'],
          if (isFolder)
            'quality': files![_str(m['id'])]!.first['quality']
          else if (m['quality'] != null)
            'quality': m['quality'],
        },
    ],
  };
}

/// Best first: complete before incomplete (E4), then the best source (E2),
/// then more people sharing it.
void _rankGroups(List<Map<String, Object?>> rows, String tier) {
  final keyed = [
    for (final (i, r) in rows.indexed)
      (i: i, r: r, inc: r['incomplete'] == true ? 1 : 0),
  ];
  keyed.sort((a, b) {
    final inc = a.inc.compareTo(b.inc);
    if (inc != 0) return inc;
    final s = compareSources(a.r, b.r, tier: tier, breakTies: false);
    if (s != 0) return s;
    final n = _int(b.r['source_count']).compareTo(_int(a.r['source_count']));
    if (n != 0) return n;
    return a.i.compareTo(b.i);
  });
  rows
    ..clear()
    ..addAll([for (final k in keyed) k.r]);
}

String _trackKey(Map<String, Object?> t) {
  final name = cleanTrackName(_str(t['filename']));
  return jsonEncode([
    name,
    _qualityKey(SearchRefine.fileQuality(t)),
    if (name.isEmpty || _int(t['size']) <= 0) t['id'],
  ]);
}

/// Format and what the peer said about its quality; an unknown bit depth
/// is its own value (strict: "16-bit" and "didn't say" don't merge).
String _qualityKey(AudioQuality? q) {
  if (q == null) return '?';
  return q.lossless
      ? '${q.extension}:L:${q.bitDepth ?? '?'}:${q.sampleRate ?? '?'}'
      : '${q.extension}:${q.bitRate ?? '?'}${q.vbr ? 'v' : ''}:${q.sampleRate ?? '?'}';
}

bool _near(int a, int b) {
  if (a <= 0 || b <= 0) return a == b;
  final big = a > b ? a : b;
  return (a - b).abs() / big <= kGroupSizeTolerance;
}

/// FNV-1a, 32 bits, hex: short and stable across runs and devices.
String _hash(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

String _str(Object? v) => v == null ? '' : '$v';
int _int(Object? v) => v is num ? v.toInt() : 0;
