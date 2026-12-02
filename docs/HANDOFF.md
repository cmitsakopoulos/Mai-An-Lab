# Handoff: picking up Mai An (2026-12-02)

For an agent continuing this work. Read this first, then
[RELEASING.md](RELEASING.md) (the versioning and branch rules) and
[REMOTE_PARITY_PLAN.md](REMOTE_PARITY_PLAN.md) (Phase B specs and Progress).

## Where things stand

- **Released:** `v3.1.0` (2026-12-02, tag `v3.1.0` on `master` at `e82c6bc`).
  Phase A (remote connectivity over iroh, QR pairing, Stay reachable,
  resumable transfers, self-hosted relay, away UX, USB cable fixes) is
  shipped, published on GitHub, and verified via `install.sh` and on the
  user's Pixel 8. `remote/phase-a` is deleted.
- **Current branch: `parity/phase-b`** (cut off `master` at `e82c6bc`).
- **Completed on `parity/phase-b` (all tested and analyzed clean):**
  1. **B1 (`904dec4`) — RPC on the live link (Link protocol 2):**
     - Bumped `kLinkProtocol = 2` (`mai_an_flutter/lib/sync/link_protocol.dart`),
       `linkProtocol = 2` (`mai_an_mac/src/server.dart`), and `LiveLink.version = 2`
       on both sides. Minimums stay `1` so 3.1.0 builds remain compatible.
     - Phone (`mai_an_flutter/lib/sync/rpc.dart`): `RpcRegistry` handling
       `call {id, m, p}`, `result {id, ok, data | err}`, `event {sub, data}`,
       and `cancel {id}`; versioned methods advertised in `hello.can` and
       dynamic `can` frames; call-scoped and long-lived subscriptions;
       `cancelAll()` on disconnect; bounded JSONL `RemoteAuditLog`
       (`remote_audit.jsonl`, exposed via `audit.list`).
     - Existing `NowShare` (`player.*`) and `QueueShare` (`queue.*`) commands
       migrated to RPC methods while keeping legacy `cmd`/`ack` for v1 Macs.
     - Mac (`mai_an_mac/src/rpc.dart`, `live_link.dart`, `server.dart`,
       `ui_server.dart`): `LiveLink.call` / `cancel` / `events`, bounded
       `RpcBlobStore` for large payloads over REST (`/api/v1/rpc/blob` and UI
       `/api/rpc/blob`), `POST /api/rpc/call`, `POST /api/rpc/cancel`, SSE
       forwarding of `event: rpc` on `/api/events`, and transparent RPC/legacy
       dispatch in `nowCommand`.
  2. **B2 (`d8f85fd`) — Modular Mac UI & shared components:**
     - Split `mai_an_mac/src/ui_script.dart` into native ES modules under
       `mai_an_mac/src/ui/` (`app.dart`, `state.dart`, `rpc.dart`, `core.dart`,
       `components.dart`, `player.dart`, and one module per page under
       `/js/pages/*.js`), compiled into the binary and served by `UiServer` at
       `/js/*.js` (zero JS build toolchain).
     - Shared components in `/js/components.js` + `/js/rpc.js`: modal
       `confirmPrompt` / `confirmAction`, slide-over `openSheet`, sortable
       `dataTable`, `renderManifestForm`, toast tones, and multiplexed
       `createEventStream` (state snapshots + `event: rpc`).
     - Phone serves canonical confirmation texts via `ui.confirms` RPC
       (`mai_an_flutter/lib/sync/remote_confirms.dart`); all raw
       `window.confirm()` calls in the Mac UI are replaced.
     - `mai_an_mac/test/ui_modules_test.dart` verifies every ES module's
       imports/exports, checks no raw `confirm()` exists, and syntax-checks
       every module with `node --input-type=module --check`.
  3. **B3 (`6b0c3be`) — Manifest-driven settings parity:**
     - Phone (`mai_an_flutter/lib/sync/settings_rpc.dart`, wired in
       `main.dart`): `RemoteSettingsService` publishes `settings.manifest` and
       `settings.set {key, value, baseRev}` across Companion & Sync, Storage,
       Appearance, Haptics, Accounts & Sources, AI Assistant, Library &
       Metadata, and Android Permissions.
     - Optimistic concurrency (`baseRev`) refuses stale writes with `conflict`
       + current `rev`; secrets (`qobuz.password_or_token`, `qobuz.app_secret`,
       `deezer.arl`, `soulseek.password`, `assistant.gemini_api_key`) are
       strictly write-only (never returned or audited); Android-only settings
       are `phoneOnly: true` with explicit reasons and denied if written.
     - Mac (`mai_an_mac/src/ui/page_settings.dart`, `ui_page.dart`): Settings
       now has **This Mac | Phone** tabs; the Phone tab filters and renders
       `settings.manifest` via `renderManifestForm` and auto-refreshes on
       `conflict`.

## Next steps (continue on `parity/phase-b`, step by step)

Commit each step separately with unit/integration tests, clean
`flutter analyze` & `dart analyze`, and `[Unreleased]` entries in
`CHANGELOG.md` + `docs/REMOTE_PARITY_PLAN.md`:

1. **B4 — EQ / Punch / DSP (S):**
   - Phone RPC (`dsp.state` / `dsp.set` or `dsp.preset`): expose 10-band EQ
     gains, presets, Dynamism enhancement, and Punch settings using the exact
     same validation as `mai_an_flutter/lib/settings/audio_dsp.dart`,
     `punch_section.dart`, and `player/dsp.dart`.
   - Mac UI: live debounced sliders and preset picker (e.g. a new Audio / DSP
     page or sheet accessible from the mini-player and sidebar).
2. **B5 — Metadata editing (L):**
   - Mac reads track tags from its library mirror.
   - Phone RPC `meta.apply {edits[], baseRev}` goes through the phone's
     `metadata_service` (tag writer stays on the phone); conflicts are shown,
     not overwritten.
   - Support batch edits, the workbench audit list, and MusicBrainz / Qobuz /
     AI lookups as RPC calls on the phone (and cover uploads via B1's
     `/api/rpc/blob` handle store if needed).
3. **B6 — Search & downloads (M):**
   - Local search runs on the Mac's mirror (instant).
   - Online sources (Qobuz/Deezer) and Soulseek run as RPC calls streaming
     results over `event {sub, data}` (cancellable via `cancel {id}`).
   - Downloads enter the phone's download queue and appear on Transfers.
   - Soulseek follows the parity rule: going online is allowed, the phone
     enforces the VPN gate and keeps its loud foreground notification; the Mac
     shows the same banner and state changes. Chat stays on the phone in the
     first cut.
4. **B7 — Stations & random walks (M):**
   - Add explain output to `station.dart` and `artist_graph.dart` (seed, each
     step, candidates, scores, why chosen).
   - Mac draws the walk over the artist/genre graph on a `<canvas>`, reusing
     Play (`queue.play_paths`) and Save-as-playlist ops.
5. **B8 — Library upkeep (S):**
   - RPC wrappers for rescan, remove missing, duplicates, and analysis status
     (streamed progress via `event` frames where long-running).
6. **B9 — Assistant (optional):** Ask the user after B8 whether to add Jarvis
   chat to the Mac or keep it phone-only.
7. **Pixel + Mac check & release (`v3.2.0`):**
   - Build & install `mai_an_mac` (`./tool/make_app.sh --install`) and Android
     release APK (`flutter build apk --release --target-platform android-arm64`)
     so the user can test B1–B8 on Pixel 8 + Mac before merging `parity/phase-b`
     into `master` and cutting `v3.2.0`.
8. **Phase C — Offload as jobs:** After Phase B ships, measure Pixel jobs >10 s
   and build the job weight model sharing Dart via `mai_an_mac/src/shared.dart`.

## Versioning & branch rules (summary of `RELEASING.md`)

- **`master` holds released code only.** Never commit unreleased work to
  `master`; keep committing step by step on `parity/phase-b`.
- **Don't bump app/Mac versions until cutting a release.** Currently both are
  at `3.1.0` (`3.1.0+6` on Android). Next release with Phase B will be `3.2.0`
  (`3.2.0+7`), minor because `minPhoneLink` and `kMinMacLink` remain `1`.
- **Link protocol is already bumped to `2`** on both sides for Phase B; adding
  new RPC methods advertised in `can` does NOT require bumping `kLinkProtocol`
  again.
- **CHANGELOG.md:** add user-facing entries under `[Unreleased]` per step.

## How to work with this user

- **They test on a Pixel 8.** You build/test locally; they verify on the
  Pixel. Never claim something works on the phone unless directly observed in
  `adb logcat`, `~/Library/Logs/MaiAn/companion.log`, or `/api/state`.
- **Never push to GitHub yourself** — give the user the `git push` / publish
  commands when ready. There is no `gh` CLI installed.
- **Output style is concise.** Lead with the result, no recaps, clickable
  `file://` links for referenced files.
- **Mac parity rule:** Mac may do anything the phone UI can behind the same
  confirmations. Only Android OS consents (permissions, SAF, VPN consent,
  foreground tile), the Soulseek VPN gate, and secret protection justify limits.
- **Never print the release key password**
  (`mai_an_flutter/android/key.properties`, gitignored).

## Building, running, testing

- **Rust (`maian_p2p`):**
  `PATH=/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH`
  `./maian_p2p/build.sh --android` (gitignored `.so`) and `--mac` (`.dylib`).
  Keep `panic = "unwind"` and `--remap-path-prefix` (required by
  `make_app.sh --release` privacy check).
- **Phone APK:**
  `cd mai_an_flutter && flutter build apk --release --target-platform android-arm64`
  (Mac watches `build/app/outputs/flutter-apk` and offers it automatically, or
  `adb install -r build/app/outputs/flutter-apk/app-release.apk`).
- **Mac Companion:**
  `cd mai_an_mac && ./tool/make_app.sh --install` (log at
  `~/Library/Logs/MaiAn/companion.log`, UI at `http://localhost:8946`).
  Note: after a fresh `.app` install, macOS may pop a Local Network permission
  prompt that blocks UI port 8946 until clicked.
- **Tests (all green as of `6b0c3be`):**
  - `cd mai_an_mac && dart analyze && dart test` (`138` passed, `1` skipped;
    opt-in remote test: `MAIAN_P2P_TEST=1 dart test test/remote_test.dart`).
  - `cd mai_an_flutter && flutter analyze && flutter test`
    (note: `agent_progress_test` "streamed text…" occasionally flakes under
    full-suite load — rerun alone to confirm).
  - B1–B3 quick targeted suite:
    `cd mai_an_flutter && flutter test test/rpc_test.dart test/settings_rpc_test.dart test/link_protocol_test.dart test/now_share_test.dart test/queue_share_test.dart test/companion_v3_live_test.dart`
