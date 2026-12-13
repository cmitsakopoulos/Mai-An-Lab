// The browser's file chooser, for the web demo's "Add your music": the
// files are read into memory and never leave the page.
import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

Future<List<(String, Uint8List)>> pickAudioFiles() {
  final done = Completer<List<(String, Uint8List)>>();
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..multiple = true
    ..accept = 'audio/*,.flac,.mp3,.m4a,.ogg,.opus,.wav';
  Future<void> read() async {
    final out = <(String, Uint8List)>[];
    final files = input.files;
    if (files != null) {
      for (var i = 0; i < files.length; i++) {
        final f = files.item(i)!;
        final buf = await f.arrayBuffer().toDart;
        out.add((f.name, buf.toDart.asUint8List()));
      }
    }
    if (!done.isCompleted) done.complete(out);
  }

  input.onchange = ((web.Event _) {
    unawaited(read());
  }).toJS;
  input.oncancel = ((web.Event _) {
    if (!done.isCompleted) done.complete(const []);
  }).toJS;
  input.click();
  return done.future;
}
