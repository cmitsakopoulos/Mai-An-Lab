# G9 · Search at 340 px

**Dark passes this fixture. Light readability remains open.** Flutter 3.44.8
rendered the real `AppShell` and `SearchScreen` at 340 × 850 logical pixels,
DPR 1 and default text scale. The S0 library and two Soulseek peers are
synthetic. These are headless widget captures. No physical Pixel, network
search, device insets or on-device frame timings were tested.

| Host | Glass | Grouped and searching | Expanded folder | Track selection |
| --- | --- | --- | --- | --- |
| Production dark | 0.15 | [Progress](G9-os-dark-glass15/grouped-progress.png) | [Open](G9-os-dark-glass15/expanded.png) | [Selected](G9-os-dark-glass15/selection.png) |
| Production dark | 1.0 | [Progress](G9-os-dark-solid/grouped-progress.png) | [Open](G9-os-dark-solid/expanded.png) | [Selected](G9-os-dark-solid/selection.png) |
| Forced light | 0.15 | [Progress](G9-light-host-glass15/grouped-progress.png) | [Open](G9-light-host-glass15/expanded.png) | [Selected](G9-light-host-glass15/selection.png) |
| Forced light | 1.0 | [Progress](G9-light-host-solid/grouped-progress.png) | [Open](G9-light-host-solid/expanded.png) | [Selected](G9-light-host-solid/selection.png) |

## Findings

- Both OS brightness settings resolved to dark through `Tokens.theme()`.
  All six OS-light PNGs matched their OS-dark counterparts byte for byte.
  The last two rows substitute `ThemeData.light()` in the test host only.
- The collapsed folder title's foreground and scaffold colours give **21.00:1**
  in production and **1.05:1** in forced light. In forced light, folder
  and track titles nearly disappear and progress text fades into the header.
  At 0.15 the view labels and selection count also lose contrast. Solid
  glass improves the controls but leaves the titles and progress hard to read.
- Two replies with eight files produced one two-source folder and four
  tracks. “Asking Soulseek… 2 people, 8 files” and Stop fit together.
  Stopping, expanding, switching to Tracks, long pressing, choosing Select…,
  selecting all four and cancelling worked in every run. The footer and
  selection actions remained on screen and hit-testable above the dock.
  No layout overflow or visible text truncation occurred in these frames.
  The hidden input hint is excluded while the query is present.
- At `9cf2765` all six runs caught a 200 ms folder rotation. Commit
  `0ed2324` uses `Tokens.motionBase` for the shared quarter turn.
  The [mock-up](../g-mockup.html) specifies 160 / 220 / 320 ms.
  The fixture checks the picker route opening and closing (320 / 160),
  source and folder rotations (220), and view pill movement and opacity
  (220 / 160). These checks inspect configured durations.

## Reproduce

Use macOS with Flutter 3.44.8 on PATH and the app's dependencies resolved.
From the repository root run

```sh
cd mai_an_flutter
python3 tool/search_g9_capture.py
cd .dart_tool/search-g9
diff -qr G9-os-dark-glass15 G9-os-light-glass15
diff -qr G9-os-dark-solid G9-os-light-solid
```

The [runner](../../../../mai_an_flutter/tool/search_g9_capture.py) uses
a temporary SDK view so the tester renders real tab labels without its Ahem
substitution. The [S0 fixture](../../../../mai_an_flutter/tool/search_s0_capture.dart)
loads Roboto and Material Icons. Only the [G9 cases](../../../../mai_an_flutter/tool/search_g9.dart)
run. Six passed after the timing change. The forced light contrast measurement
is diagnostic and does not gate the layout and interaction checks.
