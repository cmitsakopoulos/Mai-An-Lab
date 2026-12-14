/// One search result, typed (5.2 R1).
///
/// Search grew on `Map<String, Object?>` rows (`ui_title`, `ui_detail`,
/// `slsk_file`…) shared by the phone's screen, the Companion RPC and the
/// Soulseek mapping. [SearchResult] names those fields so new code (result
/// grouping, ranking, delegated download jobs) can rely on them, while
/// [SearchResult.fromMap] and [SearchResult.toMap] let old map readers move
/// over one file at a time: a map read and written back is the same map,
/// keys the class doesn't know included.
///
/// [toJson] is the serialisable subset a job or an RPC reply carries: no
/// live objects (the phone keeps a `SoulseekFile` under `slsk_file`), only
/// what identifies and describes the item.
library;

/// What a result is.
enum SearchKind {
  track('track'),
  album('album'),
  artist('artist'),
  playlist('playlist'),

  /// A list row that loads the next page of an artist's albums.
  loadMore('load_more_artist'),

  /// A list row that says an artist has no more albums.
  exhausted('search_exhausted'),

  /// Anything else a source sent; kept so it round-trips.
  other('');

  const SearchKind(this.wire);

  /// The `media_type` string in maps.
  final String wire;

  static SearchKind parse(Object? raw) {
    final s = '${raw ?? ''}';
    for (final k in values) {
      if (k != other && k.wire == s) return k;
    }
    return other;
  }
}

/// What a file is, as far as the source says.
class AudioQuality {
  const AudioQuality({
    this.extension = '',
    this.lossless = false,
    this.bitDepth,
    this.sampleRate,
    this.bitRate,
    this.vbr = false,
  });

  /// Lower case, no dot (`flac`, `mp3`); empty when unknown.
  final String extension;
  final bool lossless;
  final int? bitDepth;
  final int? sampleRate;

  /// kbps, for lossy files.
  final int? bitRate;
  final bool vbr;

  static const unknown = AudioQuality();

  static const losslessExtensions = {
    'flac', 'alac', 'wav', 'aiff', 'aif', 'ape', 'wv', //
  };

  /// From a file name's extension.
  factory AudioQuality.fromExtension(
    String extension, {
    int? bitDepth,
    int? sampleRate,
    int? bitRate,
    bool vbr = false,
  }) {
    final ext = extension.toLowerCase();
    return AudioQuality(
      extension: ext,
      lossless: losslessExtensions.contains(ext),
      bitDepth: bitDepth,
      sampleRate: sampleRate,
      bitRate: bitRate,
      vbr: vbr,
    );
  }

  /// Lossless above CD (more than 16 bits or more than 48 kHz).
  bool get hiRes =>
      lossless && ((bitDepth ?? 0) > 16 || (sampleRate ?? 0) > 48000);

  /// `FLAC 24/96`, `FLAC`, `MP3 320 VBR`, `MP3`; empty when unknown.
  String get label {
    final ext = extension.toUpperCase();
    if (lossless) {
      if (bitDepth != null && sampleRate != null) {
        final khz = sampleRate! / 1000;
        final k = khz == khz.roundToDouble()
            ? khz.toStringAsFixed(0)
            : khz.toStringAsFixed(1);
        return '$ext $bitDepth/$k';
      }
      return ext;
    }
    if (bitRate != null) return '$ext $bitRate${vbr ? ' VBR' : ''}';
    return ext;
  }

  Map<String, Object?> toJson() => {
    if (extension.isNotEmpty) 'ext': extension,
    if (lossless) 'lossless': true,
    'bit_depth': ?bitDepth,
    'sample_rate': ?sampleRate,
    'bit_rate': ?bitRate,
    if (vbr) 'vbr': true,
  };

  factory AudioQuality.fromJson(Map<String, Object?> m) => AudioQuality(
    extension: '${m['ext'] ?? ''}',
    lossless: m['lossless'] == true,
    bitDepth: _intOrNull(m['bit_depth']),
    sampleRate: _intOrNull(m['sample_rate']),
    bitRate: _intOrNull(m['bit_rate']),
    vbr: m['vbr'] == true,
  );

  @override
  bool operator ==(Object other) =>
      other is AudioQuality &&
      other.extension == extension &&
      other.lossless == lossless &&
      other.bitDepth == bitDepth &&
      other.sampleRate == sampleRate &&
      other.bitRate == bitRate &&
      other.vbr == vbr;

  @override
  int get hashCode =>
      Object.hash(extension, lossless, bitDepth, sampleRate, bitRate, vbr);

  @override
  String toString() => label.isEmpty ? 'AudioQuality(?)' : label;
}

/// The Soulseek user offering a result, as their answer described them.
class PeerOffer {
  const PeerOffer({
    required this.username,
    this.freeSlot = false,
    this.queueLength = 0,
    this.uploadSpeed = 0,
  });

  final String username;
  final bool freeSlot;
  final int queueLength;

  /// Bytes per second, as the peer advertises it.
  final int uploadSpeed;

  Map<String, Object?> toJson() => {
    'username': username,
    'free_slot': freeSlot,
    'queue_length': queueLength,
    'upload_speed': uploadSpeed,
  };

  factory PeerOffer.fromJson(Map<String, Object?> m) => PeerOffer(
    username: '${m['username'] ?? ''}',
    freeSlot: m['free_slot'] == true,
    queueLength: _intOrNull(m['queue_length']) ?? 0,
    uploadSpeed: _intOrNull(m['upload_speed']) ?? 0,
  );

  @override
  bool operator ==(Object other) =>
      other is PeerOffer &&
      other.username == username &&
      other.freeSlot == freeSlot &&
      other.queueLength == queueLength &&
      other.uploadSpeed == uploadSpeed;

  @override
  int get hashCode => Object.hash(username, freeSlot, queueLength, uploadSpeed);
}

/// The exact alternate file offered by a peer for the same grouped result.
class PeerFileOffer {
  const PeerFileOffer(this.username, this.filename, this.size, this.quality);

  final String username, filename;
  final int size;
  final AudioQuality quality;

  Map<String, Object?> toJson() => {
    'username': username,
    'filename': filename,
    'size': size,
    'quality': quality.toJson(),
  };

  factory PeerFileOffer.fromJson(Map<String, Object?> json) => PeerFileOffer(
    _str(json['username']),
    _str(json['filename']),
    _intOrNull(json['size']) ?? 0,
    AudioQuality.fromJson((json['quality'] as Map).cast<String, Object?>()),
  );
}

/// One row of search results: a track, an album (or a Soulseek folder),
/// an artist or a playlist from Qobuz, Deezer or Soulseek.
class SearchResult {
  const SearchResult({
    required this.source,
    required this.kind,
    required this.id,
    this.title = '',
    this.subtitle = '',
    this.detail = '',
    this.name = '',
    this.artist = '',
    this.album = '',
    this.year = '',
    this.imageUrl = '',
    this.url = '',
    this.numTracks = 0,
    this.size = 0,
    this.quality = AudioQuality.unknown,
    this.peer,
    this.filename = '',
    this.folder = '',
    this.previewable,
    this.isInLibrary = false,
    this.ownedTracks = 0,
    this.peerFiles = const [],
    this.extra = const {},
  }) : _mapKeys = null,
       _mapValues = null;

  /// `qobuz`, `deezer`, `soulseek` (or whatever a source calls itself).
  final String source;
  final SearchKind kind;

  /// The source's own id. Soulseek: `user|path` for a file,
  /// `user|folder` for a folder.
  final String id;

  /// What the row shows (`ui_title`, `ui_subtitle`, `ui_detail`).
  final String title;
  final String subtitle;
  final String detail;

  /// Matching fields (`name`, `artist`, `album`, `year`).
  final String name;
  final String artist;
  final String album;

  /// As the source gave it; `N/A` when Qobuz/Deezer have none.
  final String year;
  final String imageUrl;
  final String url;

  /// Tracks in an album, folder or playlist.
  final int numTracks;

  /// Bytes (Soulseek; summed over a folder).
  final int size;

  /// The file's quality (a folder: its best file's).
  final AudioQuality quality;

  /// Soulseek only.
  final PeerOffer? peer;

  /// Soulseek: the peer's full path of a file.
  final String filename;

  /// Soulseek: the peer's folder of a folder result.
  final String folder;

  /// Whether a 30 s preview can play; null when the source didn't say.
  final bool? previewable;

  final bool isInLibrary;
  final int ownedTracks;
  final List<PeerFileOffer> peerFiles;

  /// Map keys this class doesn't model, kept as they were.
  final Map<String, Object?> extra;

  bool get isSoulseek => source == 'soulseek';
  bool get lossless => quality.lossless;

  /// The keys [fromMap] reads into fields; every other key goes to [extra].
  static const modelledKeys = {
    'source', 'media_type', 'id', 'ui_title', 'ui_subtitle', 'ui_detail', //
    'name', 'artist', 'album', 'year', 'image', 'url', 'num_tracks', 'size',
    'username', 'free_slot', 'queue_length', 'upload_speed', 'filename',
    'folder', 'lossless', 'previewable', 'is_in_library', 'owned_tracks',
    'quality',
  };

  /// Reads a result map from any producer. [quality] comes from a nested
  /// `quality` map when there is one, else from the file name and the
  /// `lossless` flag; producers that carry a live file object (Soulseek's
  /// `slsk_file`) can fill in its details through [qualityOf].
  factory SearchResult.fromMap(
    Map<String, Object?> m, {
    AudioQuality? Function(Map<String, Object?> m)? qualityOf,
  }) {
    final username = m['username'];
    final filename = _str(m['filename']);
    final q = m['quality'];
    final quality =
        qualityOf?.call(m) ??
        (q is Map
            ? AudioQuality.fromJson(q.cast<String, Object?>())
            : _qualityFromName(filename, lossless: m['lossless'] == true));
    final r = SearchResult(
      source: _str(m['source']),
      kind: SearchKind.parse(m['media_type']),
      id: _str(m['id']),
      title: _str(m['ui_title']),
      subtitle: _str(m['ui_subtitle']),
      detail: _str(m['ui_detail']),
      name: _str(m['name']),
      artist: _str(m['artist']),
      album: _str(m['album']),
      year: _str(m['year']),
      imageUrl: _str(m['image']),
      url: _str(m['url']),
      numTracks: _intOrNull(m['num_tracks']) ?? 0,
      size: _intOrNull(m['size']) ?? 0,
      quality: quality,
      peer: username is String
          ? PeerOffer(
              username: username,
              freeSlot: m['free_slot'] == true,
              queueLength: _intOrNull(m['queue_length']) ?? 0,
              uploadSpeed: _intOrNull(m['upload_speed']) ?? 0,
            )
          : null,
      filename: filename,
      folder: _str(m['folder']),
      previewable: m['previewable'] is bool ? m['previewable'] as bool : null,
      isInLibrary: m['is_in_library'] == true,
      ownedTracks: _intOrNull(m['owned_tracks']) ?? 0,
      extra: {
        for (final e in m.entries)
          if (!modelledKeys.contains(e.key)) e.key: e.value,
      },
    );
    // Remember the map's keys, their order and its raw media_type so
    // [toMap] writes back the same map (a Qobuz row has no `size`, a
    // Soulseek row has no `year`; the values the fields didn't change).
    return SearchResult._shaped(
      r,
      [...m.keys],
      {
        for (final k in modelledKeys)
          if (m.containsKey(k)) k: m[k],
      },
    );
  }

  SearchResult._shaped(SearchResult r, this._mapKeys, this._mapValues)
    : source = r.source,
      kind = r.kind,
      id = r.id,
      title = r.title,
      subtitle = r.subtitle,
      detail = r.detail,
      name = r.name,
      artist = r.artist,
      album = r.album,
      year = r.year,
      imageUrl = r.imageUrl,
      url = r.url,
      numTracks = r.numTracks,
      size = r.size,
      quality = r.quality,
      peer = r.peer,
      filename = r.filename,
      folder = r.folder,
      previewable = r.previewable,
      isInLibrary = r.isInLibrary,
      ownedTracks = r.ownedTracks,
      peerFiles = r.peerFiles,
      extra = r.extra;

  // Set by [fromMap]: the map's keys in order, and its modelled values as
  // they were (so a value the fields read loosely, such as a numeric id or
  // `year: 'N/A'`, comes back with its original type).
  final List<String>? _mapKeys;
  final Map<String, Object?>? _mapValues;

  Map<String, Object?> _fields() {
    final p = peer;
    return {
      'source': source,
      'media_type': kind.wire,
      'id': id,
      'ui_title': title,
      'ui_subtitle': subtitle,
      'ui_detail': detail,
      'name': name,
      'artist': artist,
      'album': album,
      'year': year,
      'image': imageUrl,
      'url': url,
      'num_tracks': numTracks,
      'size': size,
      if (p != null) ...{
        'username': p.username,
        'free_slot': p.freeSlot,
        'queue_length': p.queueLength,
        'upload_speed': p.uploadSpeed,
      },
      'filename': filename,
      'folder': folder,
      'lossless': quality.lossless,
      'previewable': ?previewable,
      'is_in_library': isInLibrary,
      'owned_tracks': ownedTracks,
      'quality': quality.toJson(),
    };
  }

  /// The map the old readers expect. For a result read by [fromMap], the
  /// map it was read from (same keys, order and values), with any field a
  /// [copyWith] changed written in.
  Map<String, Object?> toMap() {
    final fields = _fields();
    final keys = _mapKeys;
    if (keys == null) {
      return {
        for (final e in fields.entries)
          if (_meaningful(e.key, e.value)) e.key: e.value,
        ...extra,
      };
    }
    final original = _mapValues!;
    final fresh = SearchResult.fromMap(original)._fields();
    return {
      for (final k in keys)
        k: !modelledKeys.contains(k)
            ? extra[k]
            // Unchanged since it was read: the original value, as typed.
            : _same(fresh[k], fields[k])
            ? original[k]
            : fields[k],
    };
  }

  // A peer's fields are always written (a reader tells "no free slot"
  // from "not Soulseek" by `username`).
  static const _alwaysKept = {
    'source', 'media_type', 'id', 'num_tracks', 'lossless', 'username', //
    'free_slot', 'queue_length', 'upload_speed',
  };

  static bool _meaningful(String key, Object? v) =>
      _alwaysKept.contains(key) ||
      switch (v) {
        null => false,
        String() => v.isNotEmpty,
        int() => v != 0,
        bool() => v,
        Map() => v.isNotEmpty,
        _ => true,
      };

  static bool _same(Object? a, Object? b) {
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final k in a.keys) {
        if (!b.containsKey(k) || a[k] != b[k]) return false;
      }
      return true;
    }
    return a == b;
  }

  /// The serialisable form for jobs and RPC: no live objects.
  Map<String, Object?> toJson() => {
    'source': source,
    'kind': kind == SearchKind.other
        ? _str(_mapValues?['media_type'])
        : kind.wire,
    'id': id,
    if (title.isNotEmpty) 'title': title,
    if (subtitle.isNotEmpty) 'subtitle': subtitle,
    if (detail.isNotEmpty) 'detail': detail,
    if (name.isNotEmpty) 'name': name,
    if (artist.isNotEmpty) 'artist': artist,
    if (album.isNotEmpty) 'album': album,
    if (year.isNotEmpty) 'year': year,
    if (imageUrl.isNotEmpty) 'image': imageUrl,
    if (url.isNotEmpty) 'url': url,
    if (numTracks != 0) 'num_tracks': numTracks,
    if (size != 0) 'size': size,
    if (quality != AudioQuality.unknown) 'quality': quality.toJson(),
    if (peer != null) 'peer': peer!.toJson(),
    if (filename.isNotEmpty) 'filename': filename,
    if (folder.isNotEmpty) 'folder': folder,
    'previewable': ?previewable,
    if (isInLibrary) 'is_in_library': true,
    if (ownedTracks != 0) 'owned_tracks': ownedTracks,
    if (peerFiles.isNotEmpty)
      'peer_files': [for (final offer in peerFiles) offer.toJson()],
  };

  factory SearchResult.fromJson(Map<String, Object?> m) {
    final q = m['quality'];
    final p = m['peer'];
    return SearchResult(
      source: '${m['source'] ?? ''}',
      kind: SearchKind.parse(m['kind']),
      id: '${m['id'] ?? ''}',
      title: _str(m['title']),
      subtitle: _str(m['subtitle']),
      detail: _str(m['detail']),
      name: _str(m['name']),
      artist: _str(m['artist']),
      album: _str(m['album']),
      year: _str(m['year']),
      imageUrl: _str(m['image']),
      url: _str(m['url']),
      numTracks: _intOrNull(m['num_tracks']) ?? 0,
      size: _intOrNull(m['size']) ?? 0,
      quality: q is Map
          ? AudioQuality.fromJson(q.cast<String, Object?>())
          : AudioQuality.unknown,
      peer: p is Map ? PeerOffer.fromJson(p.cast<String, Object?>()) : null,
      filename: _str(m['filename']),
      folder: _str(m['folder']),
      previewable: m['previewable'] is bool ? m['previewable'] as bool : null,
      isInLibrary: m['is_in_library'] == true,
      ownedTracks: _intOrNull(m['owned_tracks']) ?? 0,
      peerFiles: [
        for (final offer
            in (m['peer_files'] as List? ?? const []).whereType<Map>())
          PeerFileOffer.fromJson(offer.cast<String, Object?>()),
      ],
    );
  }

  SearchResult copyWith({
    String? title,
    String? subtitle,
    String? detail,
    bool? isInLibrary,
    int? ownedTracks,
    AudioQuality? quality,
    PeerOffer? peer,
    List<PeerFileOffer>? peerFiles,
  }) {
    final r = SearchResult(
      source: source,
      kind: kind,
      id: id,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      detail: detail ?? this.detail,
      name: name,
      artist: artist,
      album: album,
      year: year,
      imageUrl: imageUrl,
      url: url,
      numTracks: numTracks,
      size: size,
      quality: quality ?? this.quality,
      peer: peer ?? this.peer,
      filename: filename,
      folder: folder,
      previewable: previewable,
      isInLibrary: isInLibrary ?? this.isInLibrary,
      ownedTracks: ownedTracks ?? this.ownedTracks,
      peerFiles: peerFiles ?? this.peerFiles,
      extra: extra,
    );
    final keys = _mapKeys;
    return keys == null ? r : SearchResult._shaped(r, keys, _mapValues);
  }

  SearchResult? tryAnotherPeer() {
    if (!isSoulseek || peerFiles.isEmpty) return null;
    final offer = peerFiles.first;
    return SearchResult(
      source: source,
      kind: kind,
      id: '${offer.username}|${offer.filename}',
      title: title,
      peer: PeerOffer(username: offer.username),
      filename: offer.filename,
      size: offer.size,
      quality: offer.quality,
      peerFiles: peerFiles
          .skip(1)
          .where((candidate) => candidate.username != offer.username)
          .toList(),
    );
  }

  @override
  String toString() => 'SearchResult($source ${kind.wire} $id)';
}

AudioQuality _qualityFromName(String filename, {required bool lossless}) {
  if (filename.isEmpty) {
    return lossless ? const AudioQuality(lossless: true) : AudioQuality.unknown;
  }
  final base = filename.split(RegExp(r'[\\/]')).last;
  final dot = base.lastIndexOf('.');
  final ext = dot < 0 ? '' : base.substring(dot + 1).toLowerCase();
  final q = AudioQuality.fromExtension(ext);
  return lossless && !q.lossless
      ? AudioQuality(extension: q.extension, lossless: true)
      : q;
}

String _str(Object? v) => v == null ? '' : '$v';

int? _intOrNull(Object? v) => switch (v) {
  int() => v,
  num() => v.toInt(),
  String() => int.tryParse(v),
  _ => null,
};
