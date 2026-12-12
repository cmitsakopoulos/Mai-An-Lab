import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/app_download_host.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/scan/ios_folders.dart';
import 'package:mai_an_lab/scan/library_folder.dart';
import 'package:mai_an_lab/settings/config_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('mai_an/files_folders');
  const provider = MethodChannel('plugins.flutter.io/path_provider');
  late Directory base, docs, music, downloads;
  late Map<String, String> available;
  late LibraryController library;
  late ConfigController config;
  late Prefs prefs;
  late bool denyListing, denyPublish;
  late List<String> calls;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    base = Directory.systemTemp.createTempSync('files-folder-test');
    docs = Directory('${base.path}/Documents')..createSync();
    music = Directory('${base.path}/Provider/Albums')
      ..createSync(recursive: true);
    downloads = Directory('${base.path}/Provider/Saved')..createSync();
    available = {
      'ios-files:music': music.path,
      'ios-files:saved': downloads.path,
    };
    calls = [];
    denyListing = denyPublish = false;
    messenger.setMockMethodCallHandler(
      provider,
      (call) async => call.method == 'getApplicationDocumentsDirectory'
          ? docs.path
          : base.path,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      final args = call.arguments;
      switch (call.method) {
        case 'restore':
          return {
            for (final id in (args as Map)['ids'] as List)
              if (available.containsKey(id)) id: available[id],
          };
        case 'list':
          if (denyListing) throw PlatformException(code: 'offline');
          return {
            for (final f in music.listSync().whereType<File>())
              f.path: f.statSync().modified.millisecondsSinceEpoch / 1000,
          };
        case 'beginRead':
          expect(
            (args as Map)['paths'],
            everyElement(startsWith(available[args['id']]!)),
          );
          return 'lease';
        case 'endRead':
          expect(args, 'lease');
          return null;
        case 'publish':
          if (denyPublish) {
            throw PlatformException(
              code: 'revoked',
              message: 'sensitive-provider-detail',
            );
          }
          final map = args as Map;
          final source = File(map['source'] as String);
          final name = (map['components'] as List).single;
          final finalPath = '${available[map['id']]}/$name';
          return (await source.copy(finalPath)).path;
      }
      throw StateError('Unexpected Files operation');
    });
    config = await ConfigController.load(
      ConfigStore(
        base.path,
        template: () async => '[downloads]\nfolder = ""\n',
      ),
    );
    prefs = Prefs(base.path);
    await prefs.load();
    library = LibraryController(
      () => LibraryRepository.open('${base.path}/library.db', writable: true),
      libraryFolder: () => resolveLibraryFolder(base.path),
    );
    await library.load();
  });
  tearDown(() async {
    await IosFolders.restore([]);
    library.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    config.dispose();
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(provider, null);
    await base.delete(recursive: true);
  });

  test(
    'Soulseek keeps its build 27 folder after picking or restoring Files',
    () async {
      const oldContainer =
          '/var/mobile/Containers/Data/Application/'
          '11111111-1111-1111-1111-111111111111/Documents';
      await prefs.set('library_path', '$oldContainer/Albums');
      expect(
        await soulseekMusicFolder(docs.path, prefs, null),
        '${docs.path}/Albums',
      );
      await prefs.set('library_path', 'ios-files:music');
      final reopened = Prefs(base.path);
      await reopened.load();
      expect(
        await soulseekMusicFolder(docs.path, reopened, 'ios-files:saved'),
        '${docs.path}/Albums',
      );
      await reopened.set('iphone_soulseek_music_relative', '../escape');
      expect(
        await soulseekMusicFolder(docs.path, reopened, 'ios-files:saved'),
        '${docs.path}/Music',
      );
    },
  );

  test(
    'scans selected provider bytes, preserves local music, and survives lost access',
    () async {
      final local = Directory(await resolveLibraryFolder(base.path));
      await File('test/goldens/tags/id3v22.mp3').copy('${local.path}/one.mp3');
      await library.scan();
      await prefs.set('library_path', 'ios-files:music');
      final remote = await File(
        'test/goldens/tags/tagged.flac',
      ).copy('${music.path}/two.flac');
      await resolveFolders(base.path, startup: true);
      await library.scan();
      expect(
        library.allTracks.map((t) => t.title),
        unorderedEquals(['Old Title', 'Flac Title']),
      );
      expect(calls, containsAllInOrder(['list', 'beginRead', 'endRead']));
      await remote.delete();
      denyListing = true;
      await library.scan();
      expect(library.total, 2);
      available.clear();
      await expectLater(
        resolveLibraryFolder(base.path),
        throwsA(isA<FolderAccessException>()),
      );
      await library.scan();
      expect(library.total, 2);
      denyListing = false;
      available['ios-files:music'] = music.path;
      await library.scan();
      expect(library.allTracks.single.title, 'Old Title');
    },
  );

  test(
    'Companion writes to the separate Files destination and never falls back on denial or cancellation',
    () async {
      final previousHttp = HttpOverrides.current;
      HttpOverrides.global =
          null; // Exercise a real loopback Companion response.
      addTearDown(() => HttpOverrides.global = previousHttp);
      await config.update({
        'downloads': {'folder': 'ios-files:saved'},
      });
      await prefs.set('library_path', 'ios-files:music');
      final host = AppDownloadHost(
        dataDir: base.path,
        library: library,
        haptics: Haptics(const HapticsConfig(enabled: false)),
        onSnack: (_, {icon, color}) {},
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final audio = File('test/goldens/tags/tagged.flac').readAsBytesSync();
      server.listen((req) {
        req.response
          ..contentLength = audio.length
          ..add(audio)
          ..close();
      });
      final job = (DownloadQueue(host)..holdWorker = true).enqueue({
        'source': 'companion',
        'url':
            'http://127.0.0.1:${server.port}/api/v1/tracks/stream?path=track.flac',
      });
      Future<List<String>> receive({bool cancel = false}) async =>
          host.download(
            job,
            await host.downloadDir(),
            progress: (_, _, _) {},
            isCancelled: () => cancel,
          );
      final saved = await receive();
      expect(saved.single, '${downloads.path}/track.flac');
      expect(File(saved.single).readAsBytesSync(), audio);
      final reopened = await LibraryRepository.open(
        '${base.path}/library.db',
        writable: false,
      );
      try {
        expect((await reopened.allTracks()).single.path, saved.single);
      } finally {
        await reopened.close();
      }
      await File(saved.single).delete();
      await expectLater(receive(cancel: true), throwsA(isA<JobCancelled>()));
      expect(calls.where((c) => c == 'publish').length, 1);
      denyPublish = true;
      await expectLater(
        receive(),
        throwsA(
          isA<FolderAccessException>().having(
            (e) => e.message,
            'user error',
            isNot(contains('sensitive-provider-detail')),
          ),
        ),
      );
      final recovered = Directory(
        '${docs.path}/Download Recovery',
      ).listSync(recursive: true).whereType<File>().single;
      expect(recovered.path, endsWith('/track.flac'));
      expect(recovered.readAsBytesSync(), audio);
      available.remove('ios-files:saved');
      await expectLater(
        host.downloadDir(),
        throwsA(isA<FolderAccessException>()),
      );
      expect(await resolveLibraryFolder(base.path), music.path);
      expect(downloads.listSync(), isEmpty);
      expect(music.listSync(), isEmpty);
      expect(Directory('${docs.path}/Music').listSync(), isEmpty);
    },
  );
}
