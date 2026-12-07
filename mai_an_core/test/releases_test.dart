import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/releases.dart';
import 'package:test/test.dart';

const shaA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const shaB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

Map<String, Object?> releaseJson(
  String base, {
  String tag = 'v4.3.0',
  bool digests = true,
  bool draft = false,
}) => {
  'tag_name': tag,
  'name': 'Mai An ${tag.substring(1)}',
  'body': '  Notes here  ',
  'html_url': 'https://github.com/x/y/releases/tag/$tag',
  'published_at': '2026-12-10T10:00:00Z',
  'draft': draft,
  'prerelease': false,
  'assets': [
    {
      'name': phoneApkName(tag.substring(1)),
      'size': 10,
      'browser_download_url': '$base/dl/app.apk',
      if (digests) 'digest': 'sha256:$shaA',
      'created_at': '2026-12-10T09:00:00Z',
    },
    {
      'name': engineApkName(tag.substring(1)),
      'size': 4,
      'browser_download_url': '$base/dl/engine.apk',
    },
    {
      'name': sha256SumsName,
      'size': 100,
      'browser_download_url': '$base/dl/sums',
    },
  ],
};

void main() {
  group('SemVer', () {
    test('parses and orders', () {
      expect(SemVer.tryParse('v4.2.0').toString(), '4.2.0');
      expect(SemVer.tryParse('4.2.0+12').toString(), '4.2.0');
      expect(SemVer.tryParse('4.2'), isNull);
      expect(SemVer.tryParse('nope'), isNull);
      expect(isNewerVersion('4.3.0', '4.2.0'), isTrue);
      expect(isNewerVersion('4.10.0', '4.9.9'), isTrue);
      expect(isNewerVersion('4.2.0', '4.2.0'), isFalse);
      expect(isNewerVersion('4.2.0', '4.3.0'), isFalse);
      expect(isNewerVersion('4.3.0', '4.3.0-beta.2'), isTrue);
      expect(isNewerVersion('4.3.0-beta.10', '4.3.0-beta.2'), isTrue);
      expect(isNewerVersion('4.3.0-rc.1', '4.3.0-beta.9'), isTrue);
      expect(isNewerVersion('4.3.0', 'garbage'), isFalse);
    });
  });

  group('release JSON', () {
    test('assets by name, digest as hash', () {
      final r = Release.fromJson(releaseJson('https://x'))!;
      expect(r.versionName, '4.3.0');
      expect(r.notes, 'Notes here');
      expect(r.phoneApk!.sha256, shaA);
      expect(r.engineApk!.sha256, isNull);
      expect(r.companionZip, isNull);
      expect(r.phoneApk!.createdAt, DateTime.utc(2026, 12, 10, 9));
    });

    test('the Linux bundles: one name per processor', () {
      expect(
        companionLinuxName('5.0.0', 'x64'),
        'Mai-An-Companion-5.0.0-linux-x64.tar.gz',
      );
      expect(linuxArch('x86_64'), 'x64');
      expect(linuxArch('aarch64'), 'arm64');
      expect(linuxArch('armv7l'), isNull);
      expect(
        Release.fromJson(releaseJson('https://x'))!.companionLinux('x64'),
        isNull,
      );
    });

    test('drafts and non-version tags are not releases', () {
      expect(Release.fromJson(releaseJson('https://x', draft: true)), isNull);
      expect(
        Release.fromJson(releaseJson('https://x', tag: 'vlatest')),
        isNull,
      );
    });

    test('SHA256SUMS fills gaps; a disagreement leaves no hash', () {
      final sums = parseSha256Sums(
        '$shaB  ${engineApkName('4.3.0')}\n'
        '${shaB.toUpperCase()} *${phoneApkName('4.3.0')}\n'
        'junk line\n',
      );
      expect(sums[engineApkName('4.3.0')], shaB);
      final r = Release.fromJson(releaseJson('https://x'))!.withSums(sums);
      expect(r.engineApk!.sha256, shaB);
      expect(r.phoneApk!.sha256, isNull, reason: 'digest A, sums B');
    });

    test('GitHub hosts only, https only', () {
      expect(
        isGithubReleaseHost(Uri.parse('https://api.github.com/x')),
        isTrue,
      );
      expect(
        isGithubReleaseHost(
          Uri.parse('https://release-assets.githubusercontent.com/x'),
        ),
        isTrue,
      );
      expect(isGithubReleaseHost(Uri.parse('http://github.com/x')), isFalse);
      expect(isGithubReleaseHost(Uri.parse('https://evil.com/x')), isFalse);
    });
  });

  group('GithubReleases over HTTP', () {
    late HttpServer server;
    late String base;
    late GithubReleases gh;
    var latestStatus = 200;
    var digests = true;
    var appBody = List<int>.generate(10, (i) => i);
    var honourRange = true;
    final seenRanges = <String?>[];

    setUp(() async {
      latestStatus = 200;
      digests = true;
      honourRange = true;
      appBody = List<int>.generate(10, (i) => i);
      seenRanges.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      gh = GithubReleases(
        repo: 'o/r',
        api: Uri.parse('$base/'),
        allowHost: (u) => u.host == '127.0.0.1',
      );
      server.listen((req) async {
        final p = req.uri.path;
        final res = req.response;
        if (p == '/repos/o/r/releases/latest') {
          res.statusCode = latestStatus;
          res.write(jsonEncode(releaseJson(base, digests: digests)));
        } else if (p == '/repos/o/r/releases/tags/v4.2.0') {
          res.statusCode = 404;
        } else if (p == '/dl/sums') {
          res.write('$shaB  ${engineApkName('4.3.0')}\n');
        } else if (p == '/dl/app.apk') {
          // GitHub sends downloads elsewhere.
          res.statusCode = 302;
          res.headers.set('location', '$base/blob/app.apk');
        } else if (p == '/dl/elsewhere') {
          res.statusCode = 302;
          res.headers.set('location', 'https://evil.example/x');
        } else if (p == '/blob/app.apk') {
          final range = req.headers.value('range');
          seenRanges.add(range);
          final m = RegExp(r'bytes=(\d+)-').firstMatch(range ?? '');
          if (m != null && honourRange) {
            final from = int.parse(m[1]!);
            res.statusCode = 206;
            res.add(appBody.sublist(from));
          } else {
            res.add(appBody);
          }
        }
        await res.close();
      });
    });

    tearDown(() => server.close(force: true));

    test('latest, with sums fetched only for missing hashes', () async {
      final r = (await gh.latest())!;
      expect(r.phoneApk!.sha256, shaA);
      expect(r.engineApk!.sha256, shaB);
    });

    test('no release for a version: null', () async {
      expect(await gh.forVersion('4.2.0'), isNull);
    });

    test('rate limited: a plain message', () async {
      latestStatus = 403;
      await expectLater(
        gh.latest(),
        throwsA(
          isA<ReleaseError>().having((e) => e.message, 'm', contains('limit')),
        ),
      );
    });

    test('download follows redirects and resumes a piece', () async {
      final r = (await gh.latest())!;
      final dir = await Directory.systemTemp.createTemp('rel');
      addTearDown(() => dir.delete(recursive: true));
      final f = File('${dir.path}/a.apk')
        ..writeAsBytesSync(appBody.sublist(0, 4));
      final seen = <int>[];
      await gh.download(r.phoneApk!, f, progress: (g, t) => seen.add(g));
      expect(f.readAsBytesSync(), appBody);
      expect(seenRanges, ['bytes=4-']);
      expect(seen.last, 10);
    });

    test('a server that ignores Range starts over', () async {
      honourRange = false;
      final r = (await gh.latest())!;
      final dir = await Directory.systemTemp.createTemp('rel');
      addTearDown(() => dir.delete(recursive: true));
      final f = File('${dir.path}/a.apk')..writeAsBytesSync([9, 9, 9]);
      await gh.download(r.phoneApk!, f);
      expect(f.readAsBytesSync(), appBody);
    });

    test('larger than the release said: refused', () async {
      appBody = List<int>.generate(20, (i) => i);
      final r = (await gh.latest())!;
      final dir = await Directory.systemTemp.createTemp('rel');
      addTearDown(() => dir.delete(recursive: true));
      await expectLater(
        gh.download(r.phoneApk!, File('${dir.path}/a.apk')),
        throwsA(isA<ReleaseError>()),
      );
    });

    test('a redirect off GitHub is refused', () async {
      final dir = await Directory.systemTemp.createTemp('rel');
      addTearDown(() => dir.delete(recursive: true));
      await expectLater(
        gh.download(
          ReleaseAsset(
            name: 'x',
            size: 3,
            url: Uri.parse('$base/dl/elsewhere'),
          ),
          File('${dir.path}/x'),
        ),
        throwsA(
          isA<ReleaseError>().having((e) => e.message, 'm', contains('evil')),
        ),
      );
    });

    test('cancel stops the download', () async {
      final r = (await gh.latest())!;
      final dir = await Directory.systemTemp.createTemp('rel');
      addTearDown(() => dir.delete(recursive: true));
      await expectLater(
        gh.download(
          r.phoneApk!,
          File('${dir.path}/a.apk'),
          cancelled: () => true,
        ),
        throwsA(isA<ReleaseError>()),
      );
    });
  });
}
