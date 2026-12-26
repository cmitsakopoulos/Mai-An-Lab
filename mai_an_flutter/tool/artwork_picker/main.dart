// Simulator entry point for ArtworkUITests. An empty temporary library,
// the real Edit sheet and the production channel. No app bootstrap or sync.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/edit_sheet.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized().ensureSemantics();
  final folder = await Directory.systemTemp.createTemp('artwork_ui');
  final repo = await LibraryRepository.open(
    '${folder.path}/test.db',
    writable: true,
  );
  final id = await repo.createPlaylist('Synthetic');
  final library = LibraryController(() async => repo);
  await library.load();
  final status = ValueNotifier('Ready');
  runApp(
    MaterialApp(
      theme: Tokens.theme(),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (context) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ValueListenableBuilder(
                  valueListenable: status,
                  builder: (_, value, _) => Text(value),
                ),
                FilledButton(
                  onPressed: () async {
                    final saved = await editItem(
                      context,
                      library,
                      EditKind.playlist,
                      id: id,
                      say: (s) => status.value = s,
                    );
                    if (!saved) return;
                    final item = await repo.readEdit(EditKind.playlist, id: id);
                    final hash = (item!['picture'] as Map)['hash'] as String;
                    final bytes = (await repo.artThumb(hash))!;
                    final art = ArtPicture(bytes);
                    final codec = await ui.instantiateImageCodec(bytes);
                    final image = (await codec.getNextFrame()).image;
                    final pixels = await image.toByteData();
                    // The injected magenta fixture has a 600 px short side.
                    if (art.hash == hash &&
                        art.fits &&
                        image.width == 500 &&
                        image.height == 500 &&
                        pixels!.getUint8(0) > 210 &&
                        pixels.getUint8(1) < 40 &&
                        pixels.getUint8(2) > 210) {
                      status.value = 'Verified saved JPEG';
                    } else {
                      status.value = 'Unexpected saved image';
                    }
                    image.dispose();
                    codec.dispose();
                  },
                  child: const Text('Edit fixture'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
