import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/provider_config_vault.dart';
import 'package:mai_an_lab/core/zip_archive.dart';
import 'package:mai_an_lab/data/state_export.dart';
import 'package:mai_an_lab/sync/remote_link.dart';
import 'package:sqlite3/sqlite3.dart';

const _config = '''
general = {library_sort = "title"}
soulseek = {username = "fixture-peer", password = "fixture-password", listen_port = 50300}
"qobuz"."email_or_userid" = "fixture-qobuz-id"
qobuz.password_or_token = "fixture-qobuz-token"
qobuz.secrets = ["fixture-app-secret"]
qobuz.quality = 2
deezer = {arl = "fixture-deezer-arl", quality = 1}
''';

const _secrets = [
  'fixture-peer',
  'fixture-password',
  'fixture-qobuz-id',
  'fixture-qobuz-token',
  'fixture-app-secret',
  'fixture-deezer-arl',
];

class _FixtureVault implements SecretVault {
  int writes = 0;

  @override
  Future<String> seal(String plain) async {
    writes++;
    return base64Encode(utf8.encode(plain));
  }

  @override
  Future<String?> open(String sealed) async =>
      utf8.decode(base64Decode(sealed));
}

void main() {
  late Directory temp;
  late File config;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('portable-providers-');
    config = File(AppConfig.pathFor(temp.path))
      ..createSync(recursive: true)
      ..writeAsStringSync(_config);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test(
    'a legacy mobile config migrates provider credentials and reopens',
    () async {
      final simulated = _FixtureVault();
      final file = File('${temp.path}/provider_credentials.sealed');
      final vault = ProviderConfigVault(file, simulated);
      final store = ConfigStore(temp.path, providerVault: vault);
      final migrated = AppConfig.parse(await store.read()).sources;
      expect(migrated.soulseek.password, 'fixture-password');
      expect(migrated.soulseek.listenPort, 50300);
      expect(simulated.writes, 1);
      final text = config.readAsStringSync();
      for (final value in _secrets) {
        expect(text, isNot(contains(value)));
      }
      // Qobuz and Deezer were removed in 5.3: their tables go entirely.
      expect(text, isNot(contains('qobuz')));
      expect(text, isNot(contains('deezer')));
      await store.writeRaw('[general]\nlibrary_sort = "title"\n');
      expect(
        AppConfig.parse(await store.read()).sources.soulseek.password,
        'fixture-password',
      );
      expect(
        await store.update({
          'soulseek': {'password': ''},
        }),
        isTrue,
      );
      final reopened = ConfigStore(temp.path, providerVault: vault);
      final sources = AppConfig.parse(await reopened.read()).sources;
      expect(sources.soulseek.password, isEmpty);
      expect(sources.soulseek.username, 'fixture-peer');
    },
  );

  test(
    'manual export and snapshot filter legacy credentials and vault file',
    () async {
      File(
        '${temp.path}/provider_credentials.sealed',
      ).writeAsStringSync('sealed-fixture');
      final args = (
        db: '${temp.path}/fixture.db',
        data: temp.path,
        cfg: config.path,
      );
      final db = sqlite3.open(args.db);
      db.execute('CREATE TABLE fixture (name TEXT)');
      db.close();
      final paths = [
        await exportState(
          dbPath: args.db,
          configPath: args.cfg,
          dataDir: args.data,
          outDir: args.data,
        ),
        await exportStateSnapshot(
          dbPath: args.db,
          configPath: args.cfg,
          dataDir: args.data,
          outDir: args.data,
          name: 'phone_snapshot.zip',
        ),
      ];
      for (final path in paths) {
        final zip = ZipReader(path);
        try {
          expect(zip.names, ['library.db', 'config.toml', 'manifest.json']);
          final portable = utf8.decode(zip.read('config.toml')!);
          for (final value in _secrets) {
            expect(portable, isNot(contains(value)));
          }
          expect(portable, isNot(contains('qobuz')));
          expect(portable, isNot(contains('deezer')));
        } finally {
          zip.close();
        }
      }
    },
  );

  test('saved Qobuz and Deezer logins are wiped from the vault', () async {
    final simulated = _FixtureVault();
    final file = File('${temp.path}/provider_credentials.sealed');
    final vault = ProviderConfigVault(file, simulated);
    await vault.write({
      'soulseek': {'username': 'fixture-peer'},
      'qobuz': {'password_or_token': 'fixture-qobuz-token'},
      'deezer': {'arl': 'fixture-deezer-arl'},
    });
    expect((await vault.read()).keys, ['soulseek']);
    final clear = await simulated.open(file.readAsStringSync());
    expect(clear, isNot(contains('fixture-qobuz-token')));
    expect(clear, isNot(contains('fixture-deezer-arl')));
  });

  test('the Gemini key is sealed, and in no raw text or backup', () async {
    config.writeAsStringSync(
      '[assistant]\ngemini_api_key = "fixture-gemini"\nllm_enabled = true\n',
    );
    final store = ConfigStore(
      temp.path,
      providerVault: ProviderConfigVault(
        File('${temp.path}/provider_credentials.sealed'),
        _FixtureVault(),
      ),
    );
    // A backup made before the key was moved leaves it out as well.
    expect(
      splitProviderConfig(config.readAsStringSync()).config,
      isNot(contains('fixture-gemini')),
    );
    String key(String text) => AppConfig.parse(text).assistant.geminiApiKey;
    expect(key(await store.read()), 'fixture-gemini');
    expect(config.readAsStringSync(), isNot(contains('fixture-gemini')));
    // The raw editor saves a text without it: it stays.
    await store.writeRaw('[assistant]\nllm_enabled = false\n');
    expect(key(await store.read()), 'fixture-gemini');
    await store.update({
      'assistant': {'gemini_api_key': ''},
    });
    expect(key(await store.read()), isEmpty);
  });

  test(
    'malformed legacy TOML is omitted instead of exported in the clear',
    () async {
      config.writeAsStringSync('[deezer\narl = "fixture-deezer-arl"');
      final out = await exportState(
        dbPath: '${temp.path}/unused.db',
        configPath: config.path,
        outDir: temp.path,
      );
      final zip = ZipReader(out);
      try {
        expect(zip.names, ['manifest.json']);
      } finally {
        zip.close();
      }
    },
  );
}
