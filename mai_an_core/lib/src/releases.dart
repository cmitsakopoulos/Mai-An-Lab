import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Mai An's releases on GitHub: what the phone and the Mac Companion check
/// for updates. The assets are found by name, so these names are an API:
/// renaming one breaks updates for everyone already installed (see
/// docs/RELEASING.md).
const releaseRepo = 'cmitsakopoulos/Mai-An-Lab';

String phoneApkName(String version) => 'Mai-An-$version-android-arm64.apk';
String engineApkName(String version) =>
    'Mai-An-Soulseek-Engine-$version-android-arm64.apk';
String companionZipName(String version) =>
    'Mai-An-Companion-$version-macOS-arm64.zip';

/// The Companion for Linux (5.0 B.3), one per processor: [arch] is `x64`
/// or `arm64` ([linuxArch] turns `uname -m` into one).
String companionLinuxName(String version, String arch) =>
    'Mai-An-Companion-$version-linux-$arch.tar.gz';

/// `uname -m` → the Linux bundle's arch, or null for one not built.
String? linuxArch(String machine) => switch (machine) {
  'x86_64' || 'amd64' => 'x64',
  'aarch64' || 'arm64' => 'arm64',
  _ => null,
};
const sha256SumsName = 'SHA256SUMS.txt';

/// SHA-256 of the certificate that signs the released APKs (the app and
/// the Soulseek engine). An install signed with another key (a development
/// build) can't take a release over it, so it isn't offered one. A new
/// release key changes this, and strands every install signed with the old.
const releaseSigner =
    'aacd6f0d0e4aaf064909c5bc49435daa9dc7395e75a607b0c5ba1f7ccb426f16';

/// A version as `MAJOR.MINOR.PATCH[-pre][+build]` (a leading `v` and the
/// build part are ignored). Pre-releases sort before their release.
class SemVer implements Comparable<SemVer> {
  const SemVer(this.major, this.minor, this.patch, [this.pre = const []]);

  final int major, minor, patch;
  final List<String> pre;

  static final _re = RegExp(
    r'^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$',
  );

  static SemVer? tryParse(String? s) {
    final m = _re.firstMatch((s ?? '').trim());
    if (m == null) return null;
    return SemVer(
      int.parse(m[1]!),
      int.parse(m[2]!),
      int.parse(m[3]!),
      m[4] == null ? const [] : m[4]!.split('.'),
    );
  }

  @override
  int compareTo(SemVer o) {
    for (final (a, b) in [
      (major, o.major),
      (minor, o.minor),
      (patch, o.patch),
    ]) {
      if (a != b) return a.compareTo(b);
    }
    if (pre.isEmpty || o.pre.isEmpty) {
      return pre.isEmpty == o.pre.isEmpty ? 0 : (pre.isEmpty ? 1 : -1);
    }
    for (var i = 0; i < pre.length && i < o.pre.length; i++) {
      final x = int.tryParse(pre[i]), y = int.tryParse(o.pre[i]);
      final c = x != null && y != null
          ? x.compareTo(y)
          : x != null
          ? -1
          : y != null
          ? 1
          : pre[i].compareTo(o.pre[i]);
      if (c != 0) return c;
    }
    return pre.length.compareTo(o.pre.length);
  }

  bool operator >(SemVer o) => compareTo(o) > 0;
  bool operator <(SemVer o) => compareTo(o) < 0;

  @override
  bool operator ==(Object other) => other is SemVer && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, pre.join('.'));

  @override
  String toString() =>
      '$major.$minor.$patch${pre.isEmpty ? '' : '-${pre.join('.')}'}';
}

/// True when [a] is a strictly newer version than [b]; false when either
/// isn't a version.
bool isNewerVersion(String? a, String? b) {
  final x = SemVer.tryParse(a), y = SemVer.tryParse(b);
  return x != null && y != null && x > y;
}

class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.size,
    required this.url,
    this.sha256,
    this.createdAt,
  });

  final String name;
  final int size;
  final Uri url;

  /// Lowercase hex, from GitHub's digest or SHA256SUMS.txt; null: unknown,
  /// and an asset without one is never installed.
  final String? sha256;
  final DateTime? createdAt;

  ReleaseAsset withSha(String? sha) => ReleaseAsset(
    name: name,
    size: size,
    url: url,
    sha256: sha,
    createdAt: createdAt,
  );

  static ReleaseAsset? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = j['name'], url = j['browser_download_url'];
    if (name is! String || url is! String) return null;
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final digest = j['digest'];
    String? sha;
    if (digest is String && digest.startsWith('sha256:')) {
      sha = _hex(digest.substring(7));
    }
    return ReleaseAsset(
      name: name,
      size: (j['size'] as num?)?.toInt() ?? 0,
      url: uri,
      sha256: sha,
      createdAt: DateTime.tryParse('${j['created_at']}'),
    );
  }
}

String? _hex(String s) {
  final h = s.trim().toLowerCase();
  return RegExp(r'^[0-9a-f]{64}$').hasMatch(h) ? h : null;
}

/// `<hex>  <name>` lines (`sha256sum` / `shasum -a 256` output; a `*`
/// before the name marks binary mode).
Map<String, String> parseSha256Sums(String text) {
  final out = <String, String>{};
  for (final line in const LineSplitter().convert(text)) {
    final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$').firstMatch(line);
    if (m != null) out[m[2]!] = m[1]!.toLowerCase();
  }
  return out;
}

class Release {
  const Release({
    required this.tag,
    required this.version,
    required this.name,
    required this.notes,
    required this.htmlUrl,
    required this.assets,
    this.publishedAt,
    this.prerelease = false,
  });

  final String tag;
  final SemVer version;
  final String name;

  /// The release text (Markdown), as written on GitHub.
  final String notes;
  final String htmlUrl;
  final List<ReleaseAsset> assets;
  final DateTime? publishedAt;
  final bool prerelease;

  String get versionName => version.toString();

  ReleaseAsset? asset(String name) {
    for (final a in assets) {
      if (a.name == name) return a;
    }
    return null;
  }

  ReleaseAsset? get phoneApk => asset(phoneApkName(versionName));
  ReleaseAsset? get engineApk => asset(engineApkName(versionName));
  ReleaseAsset? get companionZip => asset(companionZipName(versionName));
  ReleaseAsset? companionLinux(String arch) =>
      asset(companionLinuxName(versionName, arch));
  ReleaseAsset? get sums => asset(sha256SumsName);

  /// A tag that isn't a version, or a draft: null.
  static Release? fromJson(Object? j) {
    if (j is! Map || j['draft'] == true) return null;
    final tag = '${j['tag_name'] ?? ''}';
    final v = SemVer.tryParse(tag);
    if (v == null) return null;
    return Release(
      tag: tag,
      version: v,
      name: '${j['name'] ?? tag}',
      notes: '${j['body'] ?? ''}'.trim(),
      htmlUrl: '${j['html_url'] ?? ''}',
      publishedAt: DateTime.tryParse('${j['published_at']}'),
      prerelease: j['prerelease'] == true,
      assets: [
        for (final a in (j['assets'] as List? ?? const []))
          ?ReleaseAsset.fromJson(a),
      ],
    );
  }

  /// Fills in hashes GitHub didn't give from SHA256SUMS.txt. Where both
  /// are known and disagree, the asset gets none (and won't be installed).
  Release withSums(Map<String, String> sums) => Release(
    tag: tag,
    version: version,
    name: name,
    notes: notes,
    htmlUrl: htmlUrl,
    publishedAt: publishedAt,
    prerelease: prerelease,
    assets: [
      for (final a in assets)
        switch (sums[a.name]) {
          null => a,
          final s when a.sha256 == null => a.withSha(s),
          final s => a.sha256 == s ? a : a.withSha(null),
        },
    ],
  );
}

/// Something about the release, said plainly for the person waiting.
class ReleaseError implements Exception {
  const ReleaseError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Hosts a release and its files come from; nothing else is ever fetched.
bool isGithubReleaseHost(Uri u) {
  if (u.scheme != 'https') return false;
  final h = u.host.toLowerCase();
  return h == 'api.github.com' ||
      h == 'github.com' ||
      h == 'objects.githubusercontent.com' ||
      h == 'release-assets.githubusercontent.com';
}

/// Reads releases from GitHub's public API (no account, no token) and
/// downloads their files.
class GithubReleases {
  GithubReleases({
    this.repo = releaseRepo,
    Uri? api,
    bool Function(Uri)? allowHost,
    this.userAgent = 'MaiAn-Updater',
  }) : api = api ?? Uri.parse('https://api.github.com/'),
       allowHost = allowHost ?? isGithubReleaseHost;

  final String repo;
  final Uri api;
  final bool Function(Uri) allowHost;
  final String userAgent;

  /// The newest release (GitHub leaves drafts and pre-releases out), or
  /// null when there is none.
  Future<Release?> latest() => _release('repos/$repo/releases/latest');

  /// The release of [version] (`4.2.0`), or null when there is none.
  Future<Release?> forVersion(String version) =>
      _release('repos/$repo/releases/tags/v$version');

  Future<Release?> _release(String path) async {
    final (status, body) = await _get(api.resolve(path), maxBytes: 4 << 20);
    if (status == 404) return null;
    if (status == 403 || status == 429) {
      throw const ReleaseError(
        'GitHub is limiting requests from this network. Try again later.',
      );
    }
    if (status != 200) throw ReleaseError('GitHub answered $status.');
    final Object? j;
    try {
      j = jsonDecode(utf8.decode(body));
    } on FormatException {
      throw const ReleaseError("GitHub's answer wasn't readable.");
    }
    var r = Release.fromJson(j);
    if (r == null) return null;
    // Older releases (or a GitHub without digests): the checksum file.
    final wanted = [r.phoneApk, r.engineApk, r.companionZip].nonNulls;
    final sums = r.sums;
    if (sums != null && wanted.any((a) => a.sha256 == null)) {
      final (s, text) = await _get(sums.url, maxBytes: 64 << 10);
      if (s == 200) r = r.withSums(parseSha256Sums(utf8.decode(text)));
    }
    return r;
  }

  HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = userAgent;

  /// Follows redirects by hand, so every hop is checked against
  /// [allowHost].
  Future<HttpClientResponse> _open(
    HttpClient client,
    Uri url, {
    Map<String, String> headers = const {},
  }) async {
    var at = url;
    for (var hop = 0; hop < 5; hop++) {
      if (!allowHost(at)) {
        throw ReleaseError('Refused to fetch from ${at.host}.');
      }
      final req = await client.getUrl(at).timeout(const Duration(seconds: 15));
      req.followRedirects = false;
      if (at.host == api.host) {
        req.headers.set(
          HttpHeaders.acceptHeader,
          'application/vnd.github+json',
        );
      }
      headers.forEach(req.headers.set);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (!resp.isRedirect) return resp;
      final loc = resp.headers.value(HttpHeaders.locationHeader);
      await resp.drain<void>().catchError((_) {});
      if (loc == null) break;
      at = at.resolve(loc);
    }
    throw const ReleaseError('GitHub redirected too many times.');
  }

  Future<(int, List<int>)> _get(Uri url, {required int maxBytes}) async {
    final client = _client();
    try {
      final resp = await _open(client, url);
      final out = BytesBuilder(copy: false);
      await for (final c in resp.timeout(const Duration(seconds: 20))) {
        out.add(c);
        if (out.length > maxBytes) {
          throw const ReleaseError("GitHub's answer was too large.");
        }
      }
      return (resp.statusCode, out.takeBytes());
    } finally {
      client.close(force: true);
    }
  }

  /// Download [a] into [to]. A piece left there by an earlier try is
  /// continued (when the server allows); the file never grows past the
  /// asset's size. The caller checks the hash.
  Future<void> download(
    ReleaseAsset a,
    File to, {
    bool Function()? cancelled,
    void Function(int got, int total)? progress,
  }) async {
    var have = to.existsSync() ? to.lengthSync() : 0;
    if (a.size > 0 && have > a.size) {
      to.deleteSync();
      have = 0;
    }
    if (a.size > 0 && have == a.size) {
      progress?.call(have, a.size);
      return;
    }
    final client = _client();
    IOSink? sink;
    try {
      final resp = await _open(
        client,
        a.url,
        headers: {
          HttpHeaders.acceptHeader: 'application/octet-stream',
          if (have > 0) HttpHeaders.rangeHeader: 'bytes=$have-',
        },
      );
      if (resp.statusCode == 200) {
        have = 0; // the whole file, from the start
      } else if (resp.statusCode != 206) {
        await resp.drain<void>().catchError((_) {});
        throw ReleaseError(
          resp.statusCode == 404
              ? 'The file is no longer on GitHub.'
              : 'GitHub answered ${resp.statusCode} to the download.',
        );
      }
      sink = to.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
      var got = have;
      final total = a.size > 0 ? a.size : have + resp.contentLength;
      await for (final c in resp.timeout(const Duration(seconds: 30))) {
        if (cancelled?.call() == true) {
          throw const ReleaseError('Cancelled.');
        }
        got += c.length;
        if (a.size > 0 && got > a.size) {
          throw const ReleaseError('The download was larger than expected.');
        }
        sink.add(c);
        progress?.call(got, total);
      }
      if (a.size > 0 && got != a.size) {
        throw const ReleaseError('The download stopped early. Try again.');
      }
    } finally {
      await sink?.close();
      client.close(force: true);
    }
  }
}

/// GitHub's Markdown, readable as plain text: no heading marks, emphasis
/// or link targets.
String plainReleaseNotes(String md) {
  final lines = <String>[];
  for (var l in md.replaceAll('\r\n', '\n').split('\n')) {
    l = l.replaceFirst(RegExp(r'^#{1,6}\s+'), '');
    l = l.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!);
    l = l.replaceAll(RegExp(r'\*\*|__|`'), '');
    l = l.replaceFirstMapped(RegExp(r'^(\s*)[-*] '), (m) => '${m[1]}• ');
    lines.add(l);
  }
  return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}
