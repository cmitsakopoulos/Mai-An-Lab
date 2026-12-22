import 'dart:convert';

/// What Mai-An shares on Soulseek (M3, docs/SOULSEEK_M3_M4_PLAN.md): the
/// audio files in one folder the user fills on purpose. Mai-An lists them
/// and sends the list to the engine before each login (`setShares`, the
/// contract's §6); the engine keeps it in memory for that session only and
/// serves a file only when a peer asks for exactly a name on this list.

/// The root of every name peers see: `@@maian\Artist\Album\01 - Title.flac`.
const kShareVirtualRoot = r'@@maian\';

/// The engine's ShareIndex limits.
const kMaxSharedFiles = 100000;
const kMaxVirtualPathLength = 1024;

/// One `setShares` part's arguments stay under the engine's 64 KB.
const kSharePartBytes = 60 * 1024;

/// Audio the engine will serve.
const kShareExtensions = [
  '.mp3',
  '.flac',
  '.m4a',
  '.wav',
  '.ogg',
  '.opus',
  '.aac',
];

/// The folder Mai-An suggests: `Music/Soulseek Share`.
String defaultShareFolder(String musicDir) => '$musicDir/Soulseek Share';

class ShareEntry {
  const ShareEntry({
    required this.virtualPath,
    required this.path,
    required this.size,
    this.length,
    this.bitRate,
    this.sampleRate,
    this.bitDepth,
    this.sha256,
  });

  final String virtualPath;
  final String path;
  final int size;

  /// Seconds; kbps; Hz; bits.
  final int? length;
  final int? bitRate;
  final int? sampleRate;
  final int? bitDepth;

  /// Optional 64-hex lowercase SHA-256 content identity for pinned entries
  /// (iPhone reviewed unknown-origin files). Omitted for Android and dynamic
  /// shares.
  final String? sha256;

  Map<String, Object?> toJson() => {
    'virtualPath': virtualPath,
    'path': path,
    'size': size,
    if (length != null) 'length': length,
    if (bitRate != null) 'bitRate': bitRate,
    if (sampleRate != null) 'sampleRate': sampleRate,
    if (bitDepth != null) 'bitDepth': bitDepth,
    if (sha256 != null) 'sha256': sha256,
  };
}

/// The name peers see for [path] inside the share folder [root], or null
/// when the network can't carry it. Files straight in [root] go in a folder
/// named after it, because every shared file needs one.
String? virtualPathFor(String root, String path) {
  final r = root.endsWith('/') ? root.substring(0, root.length - 1) : root;
  if (!path.startsWith('$r/')) return null;
  final parts = path.substring(r.length + 1).split('/');
  if (parts.length == 1) parts.insert(0, r.substring(r.lastIndexOf('/') + 1));
  for (final p in parts) {
    // A backslash would split the name differently on the network.
    if (p.isEmpty || p == '.' || p == '..' || p.contains(r'\')) return null;
    if (p.codeUnits.any((c) => c < 0x20 || c == 0x7f)) return null;
  }
  final v = kShareVirtualRoot + parts.join(r'\');
  return v.length > kMaxVirtualPathLength ? null : v;
}

/// The `setShares` calls for [entries], in order: each a JSON object under
/// [kSharePartBytes]. An empty share is one part with no files.
List<Map<String, Object?>> shareParts(String root, List<ShareEntry> entries) {
  final chunks = <List<Map<String, Object?>>>[[]];
  // part, parts, root and the punctuation around them.
  final overhead = utf8.encode(jsonEncode(root)).length + 64;
  var bytes = overhead;
  for (final e in entries) {
    final json = e.toJson();
    final n = utf8.encode(jsonEncode(json)).length + 1;
    if (chunks.last.isNotEmpty && bytes + n > kSharePartBytes) {
      chunks.add([]);
      bytes = overhead;
    }
    chunks.last.add(json);
    bytes += n;
  }
  return [
    for (var i = 0; i < chunks.length; i++)
      {'part': i, 'parts': chunks.length, 'root': root, 'files': chunks[i]},
  ];
}
