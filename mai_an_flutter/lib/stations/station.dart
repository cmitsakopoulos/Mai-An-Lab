import 'dart:math' as math;
import 'dart:typed_data';

import 'artist_graph.dart';
import 'credit_keys.dart';

/// Stations over the library: the Dart counterpart of `track_graph`'s
/// coordinate graph (`load_live_coordinate_graph`), its artist-graph cache
/// (`_artist_graph_cached`), `Station`, `open_station` and `walk`.

/// One `play_counts` row with coordinates, joined with its display metadata
/// (`db_manager.get_tracks_pca_coords`).
class StationRow {
  const StationRow({
    required this.path,
    required this.coords,
    this.bpm = 0,
    this.energy = 0,
    this.title,
    this.artist,
    this.album,
  });
  final String path;

  /// The float32 `pca_coords` blob.
  final Uint8List coords;
  final double bpm;
  final double energy;
  final String? title;
  final String? artist;
  final String? album;
}

/// `db_manager.get_artist_meta_for_paths`, one path's entry.
class ArtistMeta {
  const ArtistMeta({
    this.artist,
    this.country,
    this.genres = const [],
    this.manual = false,
  });
  final String? artist;
  final String? country;
  final List<String> genres;
  final bool manual;
}

/// Everything the stations need, read in one database job.
class StationData {
  const StationData({
    required this.rows,
    this.enrichment = const {},
    this.npmi = const {},
  });
  final List<StationRow> rows;
  final Map<String, ArtistMeta> enrichment;
  final Map<String, double> npmi;
}

/// The coordinate graph and the artist graph built over it. Built once per
/// library load (off the UI isolate); stations opened from it are cheap.
class StationSource {
  StationSource._({
    required this.paths,
    required this.dim,
    required this.xUnit,
    required this.bpm,
    required this.energy,
    required this.titles,
    required this.artists,
    required this.albums,
    required this.graph,
    required this.artistKeys,
    required this.skipped,
  }) : indexOf = {for (var i = 0; i < paths.length; i++) paths[i]: i};

  final List<String> paths;
  final Map<String, int> indexOf;
  final int dim;

  /// (N, dim) L2-normalised coordinates, row-major.
  final Float32List xUnit;
  final Float64List bpm;
  final Float64List energy;
  final List<String?> titles;
  final List<String?> artists;
  final List<String?> albums;
  final ArtistGraph graph;

  /// `_credit_key_set` of each track's display artist.
  final List<Set<String>> artistKeys;

  /// Rows dropped because their blob was empty or had another dimension.
  final int skipped;

  int get length => paths.length;
  bool contains(String path) => indexOf.containsKey(path);

  factory StationSource.build(StationData data) {
    var dim = 0;
    for (final r in data.rows) {
      final n = r.coords.lengthInBytes;
      if (n >= 4 && n % 4 == 0) {
        dim = n ~/ 4;
        break;
      }
    }
    final kept = [
      for (final r in data.rows)
        if (dim > 0 && r.coords.lengthInBytes == dim * 4) r,
    ];
    final x = Float32List(kept.length * dim);
    final row = Float32List(dim);
    for (var i = 0; i < kept.length; i++) {
      final bytes = ByteData.sublistView(kept[i].coords);
      var norm = 0.0;
      for (var d = 0; d < dim; d++) {
        // numpy writes native-endian float32; every target we ship is LE.
        row[d] = bytes.getFloat32(d * 4, Endian.little);
        norm += row[d] * row[d];
      }
      final n32 = Float32List.fromList([math.sqrt(norm)])[0];
      final div = math.max(n32, 1e-9);
      for (var d = 0; d < dim; d++) {
        x[i * dim + d] = row[d] / div;
      }
    }
    final keys = CreditKeyCache();
    final meta = <TrackMeta>[];
    for (final r in kept) {
      final e = data.enrichment[r.path];
      meta.add(
        TrackMeta(
          artist: _truthy(e?.artist) ?? r.artist,
          credit: r.artist,
          genres: e?.genres ?? const [],
          country: e?.country,
          manual: e?.manual ?? false,
          names: [r.artist, r.album, r.title],
        ),
      );
    }
    final graph = ArtistGraph(
      x,
      dim,
      meta,
      npmi: data.npmi,
      creditKeys: keys.call,
    );
    return StationSource._(
      paths: [for (final r in kept) r.path],
      dim: dim,
      xUnit: x,
      bpm: Float64List.fromList([for (final r in kept) r.bpm]),
      energy: Float64List.fromList([for (final r in kept) r.energy]),
      titles: [for (final r in kept) r.title],
      artists: [for (final r in kept) r.artist],
      albums: [for (final r in kept) r.album],
      graph: graph,
      artistKeys: [for (final r in kept) keys(r.artist)],
      skipped: data.rows.length - kept.length,
    );
  }

  /// `open_station`: a station from [seed]. [focused] keeps it under the
  /// seed's genre umbrella. Repeat caps count over the last [window] emitted
  /// tracks (0 = the whole station). [avoid] is never emitted. A seed without
  /// coordinates gives an empty station.
  Station open(
    String seed, {
    Iterable<String> avoid = const [],
    bool focused = false,
    int maxPerArtist = 2,
    int maxPerAlbum = 1,
    int window = 0,
  }) {
    final s = indexOf[seed];
    if (s == null) return Station._(null, this);
    return Station._(
      Drift(
        graph,
        xUnit,
        s,
        exclude: [for (final p in avoid) ?indexOf[p]],
        artistKeys: artistKeys,
        albumKeys: albums,
        caps: RollingCaps(
          maxPerArtist: maxPerArtist,
          maxPerAlbum: maxPerAlbum,
          window: window,
        ),
        focused: focused,
        bpm: bpm,
        energy: energy,
      ),
      this,
    );
  }

  /// `walk`: a station's first [length] tracks. Deterministic.
  List<String> walk(
    String seed, {
    int length = 10,
    Iterable<String> avoid = const [],
    int maxPerArtist = 2,
    int maxPerAlbum = 1,
    bool focused = false,
  }) => open(
    seed,
    avoid: avoid,
    focused: focused,
    maxPerArtist: maxPerArtist,
    maxPerAlbum: maxPerAlbum,
  ).take(length);

  /// Deterministic walk with full per-step candidates, scores, reasons, and a
  /// 2D artist/genre neighborhood subgraph for visualization.
  Map<String, Object?>? walkExplained(
    String seed, {
    int length = 15,
    Iterable<String> avoid = const [],
    Iterable<String> reject = const [],
    int maxPerArtist = 2,
    int maxPerAlbum = 1,
    bool focused = false,
    int maxCandidates = 6,
    int maxGraphNodes = 56,
  }) {
    final seedIdx = indexOf[seed];
    if (seedIdx == null) return null;
    final st = open(
      seed,
      avoid: avoid,
      focused: focused,
      maxPerArtist: maxPerArtist,
      maxPerAlbum: maxPerAlbum,
    );
    if (reject.isNotEmpty) st.reject(reject);
    final rawSteps = st.takeExplained(length, maxCandidates: maxCandidates);

    final seedUnit = graph.unitOf[seedIdx];
    final visitedOrder = <int, int>{seedUnit: 0};
    final includedUnits = <int>{seedUnit};

    for (final s in rawSteps) {
      visitedOrder.putIfAbsent(s.unit, () => s.step);
      includedUnits.add(s.unit);
    }
    // Add runner-up candidates as context nodes in the neighborhood graph.
    for (final s in rawSteps) {
      for (final c in s.candidates) {
        if (includedUnits.length >= maxGraphNodes) break;
        includedUnits.add(c.unit);
      }
    }
    // Fill remaining node budget with nearest graph neighbors of the seed.
    if (includedUnits.length < maxGraphNodes) {
      final seedRow = graph.row(seedUnit);
      final order = List.generate(graph.length, (i) => i)
        ..sort((a, b) => seedRow[b].compareTo(seedRow[a]));
      for (final u in order) {
        if (includedUnits.length >= maxGraphNodes) break;
        if (seedRow[u] >= minAffinity) includedUnits.add(u);
      }
    }

    // Project artist centroids onto the first two PCA axes (normalized to [-1, 1]).
    final unitList = includedUnits.toList()..sort();
    double rawX(int u) => dim >= 1 ? graph.centroids[u * dim] : 0.0;
    double rawY(int u) => dim >= 2 ? graph.centroids[u * dim + 1] : 0.0;
    var minX = double.infinity, maxX = double.negativeInfinity;
    var minY = double.infinity, maxY = double.negativeInfinity;
    for (final u in unitList) {
      final vx = rawX(u), vy = rawY(u);
      if (vx < minX) minX = vx;
      if (vx > maxX) maxX = vx;
      if (vy < minY) minY = vy;
      if (vy > maxY) maxY = vy;
    }
    final spanX = (maxX - minX).abs() > 1e-6 ? (maxX - minX) : 1.0;
    final spanY = (maxY - minY).abs() > 1e-6 ? (maxY - minY) : 1.0;
    double normX(int u) => ((rawX(u) - minX) / spanX) * 2.0 - 1.0;
    double normY(int u) => ((rawY(u) - minY) / spanY) * 2.0 - 1.0;

    Map<String, Object?> trackInfo(int idx) {
      final u = graph.unitOf[idx];
      return {
        'path': paths[idx],
        'title': titles[idx] ?? paths[idx].split('/').last,
        'artist': artists[idx] ?? graph.units[u],
        'album': albums[idx] ?? '',
        'bpm': double.parse(bpm[idx].toStringAsFixed(1)),
        'energy': double.parse(energy[idx].toStringAsFixed(3)),
        'unit': u,
        'unitName': graph.units[u],
        'genres': graph.topTagsOf(u, limit: 4),
      };
    }

    final nodes = <Map<String, Object?>>[
      for (final u in unitList)
        {
          'id': u,
          'name': graph.units[u],
          'genres': graph.topTagsOf(u, limit: 4),
          'culture': graph.culture[u],
          'trackCount': graph.tracksOf[u].length,
          'isSeed': u == seedUnit,
          'visited': visitedOrder.containsKey(u),
          'firstStep': visitedOrder[u],
          'x': double.parse(normX(u).toStringAsFixed(4)),
          'y': double.parse(normY(u).toStringAsFixed(4)),
        },
    ];

    // Edges: affinity/collab background edges + directed walk edges.
    final edges = <Map<String, Object?>>[];
    final seenBg = <String>{};
    for (final a in unitList) {
      final row = graph.row(a);
      for (final b in unitList) {
        if (b <= a) continue;
        final w = row[b];
        final isCollab =
            graph.collab[a].contains(b) || graph.sameAct[a].contains(b);
        if (isCollab || w >= 0.42) {
          final key = '$a-$b';
          if (seenBg.add(key)) {
            edges.add({
              'from': a,
              'to': b,
              'weight': double.parse(w.toStringAsFixed(3)),
              'kind': isCollab ? 'collab' : 'affinity',
            });
          }
        }
      }
    }

    var prevU = seedUnit;
    for (final s in rawSteps) {
      edges.add({
        'from': prevU,
        'to': s.unit,
        'weight': double.parse(s.score.toStringAsFixed(3)),
        'kind': 'walk',
        'step': s.step,
      });
      prevU = s.unit;
    }

    return {
      'seed': trackInfo(seedIdx),
      'flavour': st.flavour,
      'focused': focused,
      'steps': [
        for (final s in rawSteps)
          {
            'step': s.step,
            ...trackInfo(s.trackIndex),
            'affinity': double.parse(s.affinity.toStringAsFixed(3)),
            'segue': double.parse(s.segue.toStringAsFixed(3)),
            'score': double.parse(s.score.toStringAsFixed(3)),
            'flavour': s.flavour,
            'why': s.why,
            'candidates': [
              for (final c in s.candidates)
                {
                  ...trackInfo(c.trackIndex),
                  'affinity': double.parse(c.affinity.toStringAsFixed(3)),
                  'segue': double.parse(c.segue.toStringAsFixed(3)),
                  'score': double.parse(c.score.toStringAsFixed(3)),
                  'seedAffinity': double.parse(
                    c.seedAffinity.toStringAsFixed(3),
                  ),
                  'prevAffinity': double.parse(
                    c.prevAffinity.toStringAsFixed(3),
                  ),
                  'why': c.why,
                  'chosen': c.chosen,
                },
            ],
          },
      ],
      'graph': {'nodes': nodes, 'edges': edges},
    };
  }
}

String? _truthy(String? s) => (s == null || s.isEmpty) ? null : s;

/// What auto-play holds of a station (`track_graph.Station`'s surface).
abstract interface class StationHandle {
  /// Display name of the genre the station is playing now, or null.
  String? get flavour;
  List<String> take(int n);
  void exclude(Iterable<String> paths);
  void accept(String path);
  void reject(Iterable<String> paths);

  /// Takes a [reject] back.
  void forgive(Iterable<String> paths);
}

/// A resumable similarity station from one seed track. Every [take]
/// continues where the last stopped and never emits a track twice.
class Station implements StationHandle {
  Station._(this._d, this._src);
  final Drift? _d;
  final StationSource _src;

  bool get isEmpty => _d == null;

  @override
  String? get flavour => _d?.flavour();

  @override
  List<String> take(int n) =>
      _d == null ? const [] : [for (final i in _d.take(n)) _src.paths[i]];

  List<DriftStep> takeExplained(int n, {int maxCandidates = 6}) =>
      _d == null ? const [] : _d.takeExplained(n, maxCandidates: maxCandidates);

  List<int> _idx(Iterable<String> paths) => [
    for (final p in paths) ?_src.indexOf[p],
  ];

  /// Never emit these (e.g. tracks played from elsewhere meanwhile).
  @override
  void exclude(Iterable<String> paths) => _d?.exclude(_idx(paths));

  /// A track listened through: its artist pulls the drift.
  @override
  void accept(String path) {
    final i = _src.indexOf[path];
    if (i != null) _d?.accept(i);
  }

  /// Never emit [paths], and steer away from their artists' neighbourhood.
  @override
  void reject(Iterable<String> paths) => _d?.reject(_idx(paths));

  @override
  void forgive(Iterable<String> paths) => _d?.forgive(_idx(paths));
}
