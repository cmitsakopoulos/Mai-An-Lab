import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/friends_host.dart';
import '../src/home.dart';

/// "Can't run here" only when the link library won't load: just after
/// start, before the catalogue opens, friends are starting.
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('maian_fh_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  FriendsHost host(Catalogue? cat) => FriendsHost(
    settings: Settings.load(MaiAnHome('${tmp.path}/home')),
    catalogue: () => cat,
    role: () => DeviceRole.companion,
    householdKey: () => null,
    libraryCandidates: () => ['${tmp.path}/nowhere/libmaian_p2p.dylib'],
  );

  test('before the catalogue opens: starting, not missing', () async {
    final h = host(null);
    await h.tick();
    expect(h.toJson(), containsPair('starting', true));
    expect(h.toJson().containsKey('available'), isFalse);
    expect(h.libraryMissing, isFalse);
  });

  test('a network change before friends run is a no-op', () async {
    final h = host(null);
    await h.networkChanged();
    await h.networkChanged(online: false);
    expect(h.runtime, isNull);
  });

  test('a library that will not load: missing', () async {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    final h = host(Catalogue(db));
    await h.tick();
    expect(h.libraryMissing, isTrue);
    expect(h.toJson(), containsPair('available', false));
    expect(h.toJson().containsKey('starting'), isFalse);
  });
}
