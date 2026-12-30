import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.3: what a device's choice comes to, before and after it is made.
void main() {
  late Dev phone, box;
  setUp(() {
    phone = Dev('a', seed: 1);
    box = Dev('b', seed: 2);
  });
  tearDown(() {
    phone.close();
    box.close();
  });

  const mb = 1000000;
  String file(
    Dev d,
    String path,
    String title, {
    String? uid,
    String codec = 'flac',
    int? kbps,
    int size = 30 * mb,
    double seconds = 200,
  }) => d.uidOf(
    d.cat
        .addFile(
          d.loc,
          path,
          songUid: uid,
          tags: uid == null ? {'title': title, 'artist': 'A'} : const {},
          facts: FileFacts(
            codec: codec,
            bitrate: kbps,
            bitDepth: codec == 'flac' ? 16 : null,
            sampleRate: 44100,
            size: size,
            duration: seconds,
          ),
        )
        .songId,
  );

  KeepLook look({
    KeepMode mode = KeepMode.picked,
    FormatProfile target = FormatProfile.opus192,
    Set<String> keep = const {},
  }) => keepLook(
    phone.cat,
    device: phone.uid,
    mode: mode,
    target: target,
    keep: keep,
  );

  test('counts what is here, what can be swapped and what stays', () {
    // On the box as FLAC, here as a large AAC.
    final one = file(box, '/m/1.flac', 'One');
    // Only on the box.
    final two = file(box, '/m/2.flac', 'Two');
    // The box's FLAC is another recording: 3 s longer.
    final three = file(box, '/m/3.flac', 'Three', seconds: 203);
    // The box holds an MP3 only.
    final four = file(box, '/m/4.mp3', 'Four', codec: 'mp3', kbps: 320);
    settle([phone, box]);
    file(
      phone,
      '/p/1.m4a',
      '',
      uid: one,
      codec: 'aac',
      kbps: 400,
      size: 10 * mb,
    );
    file(
      phone,
      '/p/3.m4a',
      '',
      uid: three,
      codec: 'aac',
      kbps: 400,
      size: 10 * mb,
    );
    file(
      phone,
      '/p/4.m4a',
      '',
      uid: four,
      codec: 'aac',
      kbps: 400,
      size: 10 * mb,
    );
    // Small already.
    file(phone, '/p/5.m4a', 'Five', codec: 'opus', kbps: 192, size: 5 * mb);

    final l = look();
    expect((l.songs, l.bytes), (4, 35 * mb));
    expect((l.done, l.stays, l.coming), (1, 2, 0));
    final w = l.swap.single;
    expect((w.uid, w.path, w.from.single), (one, '/p/1.m4a', box.uid));
    // 200 s at 192 kbps is 4.8 MB.
    expect(l.saves, 10 * mb - 4800000);

    final all = look(mode: KeepMode.all);
    expect((all.songs, all.coming), (5, 1));
    expect(look(keep: {two}).coming, 1);
    // As they are: nothing is larger than asked for.
    final same = look(target: FormatProfile.original);
    expect((same.done, same.swap.length, same.saves), (4, 0, 0));

    // There and back for the page and the phone's own screen.
    final back = KeepLook.fromJson(l.toJson());
    expect(back.toJson(), l.toJson());
  });

  test('a size for each quality; a song nobody has lossless keeps its own', () {
    file(box, '/m/1.flac', 'One');
    file(box, '/m/2.mp3', 'Two', codec: 'mp3', kbps: 320, size: 8 * mb);
    settle([phone, box]);
    final s = look(mode: KeepMode.all).sizes;
    expect(s['original'], 38 * mb);
    expect(s['opus_192k'], 4800000 + 8 * mb);
    expect(s['opus_160k'], 4000000 + 8 * mb);
    expect(s.keys, [for (final f in FormatProfile.deviceFormats) f.wire]);
  });

  test('two files of a song here are left alone', () {
    final one = file(box, '/m/1.flac', 'One');
    settle([phone, box]);
    for (final n in ['a', 'b']) {
      file(
        phone,
        '/p/$n.m4a',
        '',
        uid: one,
        codec: 'aac',
        kbps: 400,
        size: 10 * mb,
      );
    }
    final l = look();
    expect(l.stays, 1);
    expect(l.swap, isEmpty);
  });
}
