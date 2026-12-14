# G9 Search at 340 px

Search now follows the phone’s appearance when opened through the app tab bar.
A saved `[appearance]` choice of `light` or `dark` takes precedence. The Flutter
Appearance page already supplied the accent, category colours and glass opacity.
It had no theme picker. These captures use the shipped `MaiAnApp` from
`lib/main.dart` and navigate from Library to Search with the S0 fixture.

## Before and after

Before the fix, the production Flutter app rendered dark Search under both OS
themes. The forced-light fixture made the contrast defect measurable. The
after captures use the production theme selection under each OS appearance.

| Capture | Glass | Grouped and searching | Expanded folder | Track selection |
| --- | ---: | --- | --- | --- |
| Before, production dark | 0.15 | [Progress](G9-os-dark-glass15/grouped-progress.png) | [Open](G9-os-dark-glass15/expanded.png) | [Selected](G9-os-dark-glass15/selection.png) |
| Before, production dark | 1.0 | [Progress](G9-os-dark-solid/grouped-progress.png) | [Open](G9-os-dark-solid/expanded.png) | [Selected](G9-os-dark-solid/selection.png) |
| Before, forced light | 0.15 | [Progress](G9-light-host-glass15/grouped-progress.png) | [Open](G9-light-host-glass15/expanded.png) | [Selected](G9-light-host-glass15/selection.png) |
| Before, forced light | 1.0 | [Progress](G9-light-host-solid/grouped-progress.png) | [Open](G9-light-host-solid/expanded.png) | [Selected](G9-light-host-solid/selection.png) |
| After, OS dark | 0.15 | [Progress](after/G9-os-dark-glass15/grouped-progress.png) | [Open](after/G9-os-dark-glass15/expanded.png) | [Selected](after/G9-os-dark-glass15/selection.png) |
| After, OS dark | 1.0 | [Progress](after/G9-os-dark-solid/grouped-progress.png) | [Open](after/G9-os-dark-solid/expanded.png) | [Selected](after/G9-os-dark-solid/selection.png) |
| After, OS light | 0.15 | [Progress](after/G9-os-light-glass15/grouped-progress.png) | [Open](after/G9-os-light-glass15/expanded.png) | [Selected](after/G9-os-light-glass15/selection.png) |
| After, OS light | 1.0 | [Progress](after/G9-os-light-solid/grouped-progress.png) | [Open](after/G9-os-light-solid/expanded.png) | [Selected](after/G9-os-light-solid/selection.png) |

Additional captures show the [source picker](after/G9-os-light-glass15/sources.png),
[track menu](after/G9-os-light-glass15/actions.png), [quality sheet](after/G9-os-light-glass15/quality.png),
[destination picker](after/G9-os-light-glass15/destinations.png),
[Soulseek sheet](after/G9-os-light-glass15/soulseek-sheet.png),
[download dock](after/G9-os-light-glass15/download-dock.png),
[Downloads sheet](after/G9-os-light-glass15/downloads-sheet.png) and
[Library after returning from Search](after/G9-os-light-glass15/library.png).
The four after directories include those same views at each theme and opacity.

## Rendered contrast

Each value is a WCAG contrast ratio. Before values sample the archived
forced-light PNGs. For progress and Stop, the range covers the background
gradient at the glyph rows. After values use the text foreground composited
against the dominant background pixel in the rendered text box. The G9
fixture requires at least 4.5:1 for each sampled text label.

| Text | Before light 0.15 | After light 0.15 | Before light 1.0 | After light 1.0 |
| --- | ---: | ---: | ---: | ---: |
| Collapsed folder title | 1.05 | 14.98 | 1.05 | 14.98 |
| Expanded folder title | 1.19 | 12.59 | 1.19 | 12.59 |
| Track title | 1.05 | 14.98 | 1.05 | 14.98 |
| Progress status | 1.25–1.46 | 6.50 | 1.25–1.46 | 6.50 |
| Stop | 2.42–2.95 | 5.90 | 2.42–2.95 | 5.90 |
| Folders tab | 3.53 | 5.31 | 4.26 | 5.53 |
| FLAC badge | 1.55 | 6.59 | 1.55 | 6.59 |
| MP3 badge | 2.20 | 6.53 | 2.20 | 6.53 |
| Folder Get | 6.44 | 6.22 | 6.44 | 6.22 |
| Selection count | 1.43 | 15.12 | 17.01 | 15.78 |
| Get selected | 4.51 | 5.95 | 2.64 | 6.22 |

The collapsed title remains 21.00:1 in production dark at both opacity
settings. The adjacent Library track title measures 21.00:1 in every run.

## Reproduce

Use macOS with Flutter 3.44.8 on PATH and the app dependencies resolved.
From the repository root run:

```sh
cd mai_an_flutter
python3 tool/search_g9_capture.py
```

The runner saves PNGs under `.dart_tool/search-g9` and prints the foreground,
background and ratio for every sampled label. It uses a temporary SDK view
to render app fonts in place of Ahem. The four system-theme cases run at
340 × 850 logical pixels, DPR 1 and default text scale. Two further cases
check explicit light and dark preferences under the opposite OS setting and
during a live OS appearance change.

The fixture opens a two-source Soulseek folder, enters and clears selection,
changes the download destination, checks the shared sheets, and returns to
Library. It also checks that changing the OS appearance preserves results
and that picker, segment and folder animations use the 160 / 220 / 320 ms
motion tokens. These are headless widget captures with synthetic results.
Physical device rendering, insets, network requests and frame timings were
outside this check.
