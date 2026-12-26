// Simulator entry point for ArtworkUITests. The fixture library survives
// app restarts on the disposable simulator. No app bootstrap or sync.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/edit_sheet.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_pictures.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:path_provider/path_provider.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized().ensureSemantics();
  final support = await getApplicationSupportDirectory();
  final folder = await Directory(
    '${support.path}/artwork_ui',
  ).create(recursive: true);
  final repo = await LibraryRepository.open(
    '${folder.path}/test.db',
    writable: true,
  );
  final playlists = await repo.allPlaylists('name');
  final id = playlists.isEmpty
      ? await repo.createPlaylist('Synthetic')
      : playlists.single.id;
  final library = LibraryController(() async => repo);
  // Match the local artwork lookup in main.dart, without online sources.
  LibraryPictures.setUp(repository: () => library.repository);
  await library.load();
  await LibraryPictures.refresh();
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
                    await LibraryPictures.refresh();
                    final item = await repo.readEdit(EditKind.playlist, id: id);
                    final hash = (item!['picture'] as Map)['hash'] as String;
                    final bytes = (await repo.artThumb(hash))!;
                    final art = ArtPicture(bytes);
                    final codec = await ui.instantiateImageCodec(bytes);
                    final image = (await codec.getNextFrame()).image;
                    final pixels = await image.toByteData();
                    // Both synthetic images have a 600 px short side.
                    if (art.hash == hash &&
                        art.fits &&
                        image.width == 500 &&
                        image.height == 500 &&
                        pixels!.getUint8(2) > 210) {
                      final red = pixels.getUint8(0),
                          green = pixels.getUint8(1);
                      status.value = red > 210 && green < 40
                          ? 'Verified magenta JPEG'
                          : green > 210 && red < 40
                          ? 'Verified cyan JPEG'
                          : 'Unexpected saved pixels';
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
