# mai_an_core

The library core shared by the phone app (`mai_an_flutter`) and the Mac
Companion (`mai_an_mac`). Plain Dart: no Flutter, so `maian` can use it.

| Library | What |
|---|---|
| `tinytag.dart` | Tag and duration reader (port of Python's TinyTag) |
| `tagger.dart` | Tag and cover writer for FLAC, MP3, M4A, Ogg |
| `metadata_objects.dart` | `TrackMetadata`, `AlbumMetadata` |
| `py_text.dart`, `py_num.dart` | Python-compatible text folding and numbers |

The phone keeps re-exports at its old paths (`lib/scan/tinytag.dart` and so
on), so its imports didn't change. Run the tests with `dart test` here; the
full tag suites with their goldens stay in `mai_an_flutter/test`.
