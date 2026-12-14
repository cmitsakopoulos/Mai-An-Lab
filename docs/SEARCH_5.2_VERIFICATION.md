# Search 5.2 verification

The product baseline is `e0fdde71efb9e5f8b1616a47a5def8c8ae231cba`.
The fixture runner was archived at `79a7235`, before the Search changes.
The development branch contains the candidate. At review handoff, upstream
`master` was `b600b68` and `origin/search/5.2` was `0746e57`. The app and
Companion versions are still 5.1.1. Release, tagging and the branch push
remain gated on the owner's decisions and final review.

| Check | Result |
| --- | --- |
| Flutter 3.44.8, complete suite | 1,407 passed, 21 skipped. One pre-existing migration fixture failure, reproduced on the archived baseline. |
| Flutter analyze | Two existing `onReorder` deprecation infos in Library and Queue. |
| Core, macOS and Linux | 438 passed on macOS. 437 passed and one skipped on Linux arm64. Analyze passed on both. |
| Companion, macOS and Linux | 312 passed and four skipped on each. Analyze passed on both. The complete runs include SQLite teardown, browser modules, ffmpeg conversion, and browser Stop against a synced job. |
| Android | Debug APK and instrumentation APK assembled. The earlier C3 check in `3c1b193` ran seven MediaCodec tests on an Android 14 arm64 emulator, covering the AAC encode and decode, sample-rate cap, cancellation and battery behavior. |
| Native engine | Calls, sharing, chat, route coverage and upload slots passed on macOS and Linux. Host interop passed on macOS arm64, Linux arm64 and Linux x64 with an isolated Soulseek protocol fixture. Guarded-host fixtures checked socket binding, logout, partial-file cleanup and link loss. |
| VPN | Linux isolated namespaces refused VPN-off, split-route and outside-DNS cases. The fixture read `SO_BINDTODEVICE=tun0` from live DNS and download descriptors, interrupted transfers after DNS or link changes, and observed zero IPv4 or ARP frames on the fallback interface. The compiled macOS helper refused a missing helper, detected the local VPN route, and closed real loopback DNS and transfer connections on a simulated revocation. |
| C5 and failure recovery | Verified phone replacement with a fixture encoder and Companion replacement with ffmpeg, including last-lossless-copy consent and stable song identity. Host output must decode before replacement. Retry tests checked the peer's exact alternate file and the original tier, with no retry before an explicit action. Browser Stop synced from Companion to the target catalogue and returned to the requesting phone. |

## Screens

- The 42 [5.1.1 fixture captures](images/search-5.1/fixture/README.md) use synthetic peers and a simulated transfer on the Mac. The historical S0 driver passed all three cases at `79a7235`. On the candidate, that same historical scenario stops at the old expectation that the selected `Title` sort remains visible as text. The current header uses the shared Sort action. Current result refinements are covered by the Search tests and G9 fixture.
- The six [G9 cases](images/search-5.2/g9/README.md) use the app's Search entry point at 340 px with both appearances and glass settings, including live theme changes and explicit overrides. The archived fixture measured the light collapsed folder title at 14.98:1, up from 1.05:1. These are widget captures on the Mac.
- The Companion demo passed local search, ranked provider rows, inline albums, grouped Soulseek folders and host selection. The Pixel label and USB status in these screenshots are demo data. [Provider album](images/search-5.2/companion/provider-expanded.png) · [Soulseek folder](images/search-5.2/companion/soulseek-expanded.png) · [Destination picker](images/search-5.2/companion/destination.png)

## Regression disposition

The earlier G9 run reported Companion startup failures in `song_request_live_test.dart`, `companion_v2_test.dart`, `companion_v3_live_test.dart`, `library_sync_live_test.dart`, and setup and teardown in `mac_companion_interop_test.dart`. The interop setup log showed an unresolved `cryptography` package. After restoring the locked Companion packages and putting the Flutter SDK's Dart on `PATH` for subprocesses, the corresponding live tests passed in the archived-baseline comparison and the combined candidate run.

`real_migration_test.dart` still fails for `mai_an_lab_state_20261210_213839.zip` at its precondition that the old database have more than one track. The extracted database has one track. This happens before the migration runs and reproduced at `79a7235`. The backup was read from a temporary copy.

Local receipts for the review are under `/private/tmp/search52-verified-*`, `/private/tmp/search52-final-*` and `/private/tmp/search52-review-linux.log`.

## Open acceptance checks

- Chris has the Pixel. The [18 S0 checks](images/search-5.1/README.md), the physical before and after screens, the album hunt time, taps and dead ends, and physical frame pacing remain open.
- The Pixel run must cover a lossless album converted to High on the phone, the corresponding server and Mac jobs, phone login pausing the active host job, and a peer dropping mid-album followed by an explicit alternate-peer request. Record duration, battery, tags, cover, analysis and final storage location. Production account and VPN success cases await the intended paired devices. The host checks above used isolated fixtures.
- The final review covers the frozen Search branch before a branch-only push. A production release still needs an authorized version bump and release signing. The private iPhone and Mac autostart requests remain queued separately.
