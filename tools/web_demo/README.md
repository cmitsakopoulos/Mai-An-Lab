# Web demo

The phone app's Flutter code, adapted to run in a web page over a made-up
backend. It is not on the project page, which shows a drawn tour instead.
It is not the app itself: what the browser can't do is stood in, as listed below.

Nothing in it talks to a network. The library, the search results and the
artwork are invented, the database is SQLite in WebAssembly, and the files live
in memory.

## What is kept and what is stood in

| Kept (the app's own code) | Stood in for the web |
| --- | --- |
| Every screen, the theme, the glass | `dart:io`, `dart:isolate`, `dart:ffi` and `sqlite3`, rewritten to `shims/` |
| Library, browse, search screens and controllers | Files: an in-memory disk (`MemDisk`) |
| Player, queue and auto-play stations | Playback: an `<audio>` element (`overlay/lib/demo/web_backend.dart`) |
| Audio analysis of files the visitor adds | Decoding: the browser's (`web_pcm.dart`) |
| Settings, read from the app's own config template | Qobuz and Deezer: `demo_source.dart`, results made up from the query |

Search previews play a short piece of music generated from the result's id.
Covers are drawn (`demo_art.dart`). "Add your music" opens the visitor's own
files, which stay in the tab. A file with no title or artist tag is listed
under its file name, where the app would skip it.

The demo's look: Cyan accent, Harmonised colours, glass opacity 0.2
(`overlay/lib/main_demo.dart`).

## Build

```sh
FLUTTER=/path/to/flutter/bin ./build.sh            # full build into work/
FLUTTER=/path/to/flutter/bin ./rebuild.sh --release # after changing overlay/ only
./package.sh /path/to/site/public/mai-an-demo       # copy out, with fonts and index.html
```

`build.sh` copies `mai_an_flutter` and `mai_an_core` into `work/`, points their
platform imports at `shims/`, lays `overlay/` on top, applies `web_patches.py` (64-bit reads that dart2js
can't do, and the untagged-file change) and runs
`flutter build web -t lib/main_demo.dart`. `package.sh` hosts the fallback fonts
itself so the page makes no outside requests. The result is about 20 MB.
