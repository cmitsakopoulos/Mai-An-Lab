# Soulseek in Mai-An: Plan and Evidence

> **Superseded in part (2026-12-14):** D1 (phone only) is replaced by `docs/archive/PLAN_5.2_SEARCH.md` D1–D7 and D13: a Companion may run the engine for searches and downloads, online only while working (F10); the server never does.

Status: plan, no code yet. Researched 2026-11-28. Evidence IDs (R…, P…, A…) refer to the [evidence log](#evidence-log) at the end.

**In one line:** a UI-less engine APK built on **Soulseek.NET** runs only during a session the user started, and only through a VPN. Mai-An provides every screen and never lets the user forget the engine is online.

## Decisions (non-negotiable)

| # | Decision |
|---|---|
| D1 | **On the phone only.** No Mac involvement. Users run stock Soulseek on their computers. |
| D2 | **Reuse, don't reimplement.** All protocol and network code comes from Soulseek.NET (GPL-3.0). We write only the Android host, the policy and the bridge. |
| D3 | **The VPN is mandatory and fail-closed.** No VPN, no connection. If the VPN drops, the connection drops at once. Nothing ever reconnects on its own over a different network. |
| D4 | **Every second online is visible.** There's a notification and an in-app banner for the whole session, alerts on every state change, and no going online while notifications are off. |
| D5 | **No linger.** When the user's downloads finish and they've left, the engine logs out immediately. This matches how people use stock Soulseek: finish, then close. |
| D6 | **Never open another app.** Search, downloads, uploads, chat, rooms, wishlist and privileges all live in Mai-An. |
| D7 | **The target community can forward ports through its VPNs,** so the engine listens on the user's forwarded port. We don't design for firewalled users. |
| D8 | **Battery: offline by default.** Nothing runs between sessions. No background auto-connect of any kind, including the wishlist. |

## Architecture

```
┌──────────── Mai-An (Flutter) ─────────────┐        ┌──────── Mai-An Soulseek Engine (.NET 10 for Android) ────────┐
│ Search screen: "Soulseek" pill            │        │ Foreground service (specialUse), no launcher icon           │
│ Transfers · Messages · Rooms · Wishlist   │ AIDL   │ ├─ VPN gate: bindProcessToNetwork(vpn), onLost → offline    │
│ Global "Soulseek online" banner           │◄──────►│ ├─ Session state machine + notification contract           │
│ maian_native (Kotlin): binder client,     │signat. │ ├─ Soulseek.NET client (protocol, transfers, chat, rooms)   │
│   EventChannel for streamed events        │ perm.  │ ├─ Share index (pushed from Mai-An's library DB)            │
│ Library scanner picks up finished files   │        │ └─ Persistent transfer queue                                 │
└───────────────────────────────────────────┘        └──────────────────────────────────────────────────────────────┘
                                                                   │ only via the VPN Network
                                                                   ▼
                                                          Soulseek server and peers
```

Why a separate APK and not code inside Mai-An: there's no Dart client (C6), and a .NET runtime can't sensibly live inside the Flutter APK. A separate process also lets the VPN binding cover **only** Soulseek traffic, never Mai-An's Qobuz/Deezer traffic (A9). Why build on Soulseek.NET and not fork Seeker: Seeker's session logic calls straight into its Activities (E1), while Soulseek.NET already exposes everything we need (E2/E3).

## 1. VPN gate (fail-closed)

**Going online** requires all of the following, or the engine refuses and says why:
1. The active default `Network` has `TRANSPORT_VPN` (V5) and `NET_CAPABILITY_VALIDATED`.
2. `bindProcessToNetwork(vpnNetwork)` returns true. Every socket the engine creates is then tied to that network (A9).
3. A test connection to the Soulseek server through the bound process succeeds. If the user's VPN excludes the engine through split tunnelling, binding or connecting fails, and the engine stays offline.
4. The forwarded port is set in Mai-An's settings (D7) and passed to `listenPort` (E2).

**While online:**
- A `NetworkCallback` watches **that exact `Network`**. On `onLost`, or capabilities losing `TRANSPORT_VPN`, it calls `client.Disconnect()`, stops the service and raises an alert (§2). Bound sockets also die by design when the network goes away (A9). That's two independent cut-offs.
- **A VPN reconnect or server switch creates a new `Network`.** The engine treats that as lost and **stays offline**: "VPN changed, Soulseek went offline. Tap to reconnect." It never re-binds on its own.
- **No fallback path exists.** The engine has no code that connects without a bound VPN network.

**Belt and braces (onboarding):** tell users to enable Android's *Always-on VPN* and *Block connections without VPN* for their VPN app. That's an OS-level kill switch below ours. We can't confirm it programmatically, so it's advice, not a gate. The user's VPN must offer port forwarding (V1/V2).

**Test matrix (M5):** VPN toggled off mid-download; airplane mode; Wi-Fi ↔ cellular handover; VPN server switch; VPN app force-stopped; split tunnel excluding the engine; VPN without validation (captive portal). Pass condition for every case: no packet to a Soulseek peer or server leaves outside the tunnel (check with `tcpdump` on the non-VPN interface), and the user gets an alert.

## 2. Visibility contract (D4)

| Rule | Mechanism | Why |
|---|---|---|
| **No going online without visible notifications** | The engine checks `areNotificationsEnabled()` and that its "Soulseek status" channel isn't blocked or below default importance. If either fails, it refuses and Mai-An shows how to fix it. | On Android 13+, a denied notification permission hides foreground-service notifications from the drawer, leaving them only in Task Manager (N2). |
| **Ongoing notification for the whole session** | Shows the state ("Online via VPN", "Finishing 2 downloads"), transfer counts and a **Go offline** action. | — |
| **Dismissing it doesn't hide it** | `setDeleteIntent` re-posts the notification immediately. | Android 14 lets users dismiss even `setOngoing(true)` notifications (N1). |
| **Banner in Mai-An** | A persistent banner on every screen while the engine isn't Offline, with Go offline. | Covers the in-app case. |
| **Alert on every transition** | Heads-up for: online; VPN lost → offline; VPN changed → offline; downloads finished → offline; engine error → offline. | The user always learns that the engine went offline and why. |
| **"Stay online" is loud** | Off by default. When on: a re-alert every 15 min, and it switches itself off after a fixed maximum (e.g. 2 h) unless the user confirms. | Prevents a forgotten always-on session. |

## 3. Session lifecycle

| State | Entered when | Behaviour |
|---|---|---|
| **Offline** | Default; after any exit path. | No service, no sockets, no timers. |
| **Connecting** | The user searches with the Soulseek pill, or taps Go online. That's explicit consent per session. | Runs the §1 checks, logs in, alerts "online". |
| **Online** | Login succeeded. | Search, downloads, uploads, chat, wishlist (server interval, E5). |
| **Draining** | Mai-An leaves the foreground or is swiped away (detected with `linkToDeath`), *and* the user has downloads **actively transferring**. | Waits for those downloads only. Uploads already in progress may continue during the drain. No new searches or wishlist. The notification says "Finishing 2 downloads · Go offline". |
| **→ Offline** | Drain complete; the user left with nothing transferring; Go offline; VPN lost or changed; error. | Abort uploads, log out, stop the service, alert. |

- **Remotely queued downloads don't keep the session alive.** Soulseek downloads often wait in a peer's upload queue for hours or longer (N3). On exit they're saved as "paused, re-request next session", and the offline alert lists them. This matches what closing stock Soulseek does.
- **Reconnect floor.** Never log in more than once per 30 s, with exponential backoff after failures (R8: rapid reconnects risk a ban). Mai-An's UI shows the countdown and doesn't hammer.

## 4. Soulseek network obligations

| Obligation | How we meet it | Evidence |
|---|---|---|
| Full client: chat, search, wishlist, download, upload, privileges | Mai-An screens for all six, backed by Soulseek.NET. **No connection to the official server until all six ship (M4).** Develop against **Soulfind**, the open-source server the protocol doc names for testing. | R1, R2, N4 |
| Share files | Share `Music/MaiAn`. The index is pushed from Mai-An's library DB, so the engine doesn't scan. | R2, §5 |
| Filter excluded phrases from outgoing results | Filter in `searchResponseResolver` and `browseResponseResolver`. | P8 |
| Unique client version identity | Our own minor version, registered with the protocol doc maintainers. | P9, C2 |
| No generated usernames or bot behaviour | One user-chosen account. No automated searching outside a session. | R7, D8 |
| Respect privileges | Privileged users first in our upload queue. **Verify** how much Soulseek.NET does itself and how much the queue (our code) must do. | R2 |
| ≤ 5 clients per IP | One engine per device. Several users on one VPN exit IP are outside our control. | R5 |
| Don't extend the protocol | We only use Soulseek.NET's API. | P1 |

## 5. Battery

- **Offline by default and no linger** (D5, D8). Between sessions, the engine costs nothing.
- **Within a session, scale with conditions:**

  | Condition | Upload slots | Distributed children |
  |---|---|---|
  | Wi-Fi + charging | normal | accept (limit ~5) |
  | Wi-Fi on battery | normal | decline |
  | Cellular | 1–2, never 0 | decline |

  Keep `enableDistributedNetwork` on so our shares stay searchable. Decline only children (`acceptDistributedChildren`), which is a normal protocol state (E3, E4).
- **Wake and Wi-Fi locks only while bytes move**, released per transfer.
- **No WorkManager jobs or alarms.** Wishlist runs only inside sessions.

## 6. Bridge (Mai-An ↔ engine)

- **Transport:** a bound service with an AIDL interface, guarded by a custom `signature`-level permission. Both APKs are signed with our key, so no other app can drive the engine. `<queries>` entries cover Android 11+ package visibility.
- **Calls:** `handshake(apiVersion)`, `state()`, `goOnline()`, `goOffline()`, `search(q) → id`, `enqueue(user, file)`, `cancel(id)`, `pm(user, text)`, `joinRoom` / `leaveRoom` / `say`, `setShares(index)`, `setSettings(...)`.
- **Events** (a callback interface, then `maian_native`, then a Flutter `EventChannel`): search responses as they arrive, transfer progress, state changes, messages and room events.
- **Liveness:** each side calls `linkToDeath` on the other. If Mai-An dies, the engine disconnects at once (changed from Draining on 2026-11-28: with Mai-An gone, nothing in-app can show the session or stop it, so it fails closed). If the engine dies, Mai-An goes offline and says why (`EngineEndReason.died`).
- **Version skew:** the handshake returns the engine API version. On a mismatch, Mai-An refuses and offers the engine update.
- **Shipping:** the engine APK goes out through the companion's update flow, in its own slot (`engine_update` in the ping, `/api/v1/app/engine.apk`). The app's "Update now" installs the engine first, then the app. The Mac and the phone both refuse an engine not signed with Mai-An's key. See `mai_an_mac/README.md`. Mai-An already holds `REQUEST_INSTALL_PACKAGES` (A13).

## 7. Licensing and identity

- The engine is GPL-3.0, because Soulseek.NET is GPL-3.0 with §7 terms (C2). The terms we must meet: a unique minor version at login, an intact legal-notices UI (an About screen in Mai-An for the engine), and correct package metadata. Mai-An is already GPL-3.0.
- Add a THIRD_PARTY.md row when Soulseek.NET comes in.
- Recheck the full §7 text of Soulseek.NET's LICENSE before M1. The last ~8 KB was read only as a summary.

## 8. Risks and spikes (in order)

| # | Risk | Spike | Fallback |
|---|---|---|---|
| S1 | Mai-An is visible but the engine isn't, and Android 12+ may block the engine from starting its foreground service (A8). | Bind and start on Android 14 and 15 devices. | Battery-optimisation exemption for the engine (an A8 exemption), granted once at setup through a trampoline activity. This lets it *start*; §3 and §5 still govern its usage. |
| S2 | The VPN binding may not fail closed in some case (split tunnel, server switch, IPv6). | The §1 test matrix with `tcpdump`. | Don't ship until every case passes. |
| S3 | Re-posting a dismissed notification may be suppressed on some OEM skins. | Android 14/15 on a Pixel and a Samsung. | If the re-post fails, dismissing the notification means going offline. Visibility wins. |
| S4 | Soulseek.NET's .NET sockets may not honour `bindProcessToNetwork`. | Log in and run `tcpdump` on the non-VPN interface. | Create sockets via `Network.getSocketFactory()`. This needs a hook in Soulseek.NET's connection factory; check whether it has one. |
| S5 | .NET for Android adds size and cold-start cost. | Measure APK size and the time to Online. | Accept it. It runs only per session. |
| S6 | Upload-queue and privilege semantics may be our job. | Read Soulseek.NET's `ISoulseekClient` and upload APIs, and slskd's queue as a reference. | Implement the queue in the engine. |

## 9. Milestones

The minimal M3 and M4 are planned in detail in `SOULSEEK_M3_M4_PLAN.md`.

| M | Scope | Network |
|---|---|---|
| M0 | Spikes S1–S5 (throwaway code). | Soulfind (local) |
| M1 | Engine skeleton: VPN gate, visibility contract, bridge, login, streamed search into the Soulseek pill. | Soulfind |
| M2 | Downloads, the Draining lifecycle, handoff to Mai-An's library. | Soulfind |
| M3 | Shares and uploads, privilege-aware queue, battery policy. | Soulfind |
| M4 | Messages, rooms, wishlist, privileges, user info screens. **This makes it a full client.** | Soulfind, then the official server |
| M5 | Hardening: §1 test matrix, S3 on OEM devices, onboarding (VPN, port, notifications, exemption). | Official |

## Build status (2026-11-28): Mai-An side, simulated engine

Mai-An's half is built against an engine interface. A simulated engine stands in for the engine APK. It opens no sockets, writes no files, and names every peer `sim_…`. No .NET SDK was available, so no engine code exists yet, and nothing has touched the Soulseek network.

| Piece | File | Status |
|---|---|---|
| Engine seam | `lib/soulseek/soulseek_engine.dart` | Done. The simulated engine is test-only (`test/support/simulated_soulseek_engine.dart`); the app has no Simulation switch. |
| Binder link to the engine (AIDL, §6) | `packages/maian_native/android/src/main/aidl/…`, `SoulseekEngineLink.kt`, `lib/soulseek/soulseek_native_engine.dart` | Done on Mai-An's side (2026-11-30). Compiles into the APK and is unit-tested end to end over a scripted wire. Not yet run against a real engine, because none exists. The engine's obligations are in `SOULSEEK_ENGINE_CONTRACT.md`. |
| Engine APK (M1 skeleton + downloads) | `soulseek_engine/` | Built 2026-11-30: .NET 10 for Android on Soulseek.NET 10.0.2, arm64, signed with Mai-An's key, and the Mac companion offers it. Its VPN gate binds the process and every socket. Downloads go to `Music/Soulseek` through MediaStore, and Mai-An rescans afterwards. Callbacks are one-way. The official server is refused in code. Login, search and download were verified on the Mac against Soulfind with `tools/TestPeer`. **Not yet run on a phone** (spikes S1–S4 are still open). |
| Policy: D3, D4, D5 and D8, reconnect floor, Stay online | `lib/soulseek/soulseek_session.dart` | Done, unit-tested. |
| VPN and notification facts, ongoing card, alerts | `packages/maian_native/.../SoulseekBridge.kt`, `lib/soulseek/soulseek_platform.dart` | Done. Compiles. Not yet run on a device. |
| Results in the existing search UI | `lib/soulseek/soulseek_results.dart`, `search_controller.dart` | Done. Files become tracks and peer folders become albums. There's no artist bucket and no previews. |
| Dock pill and Soulseek sheet | `lib/soulseek/soulseek_ui.dart`, `app_shell.dart` | Done. |
| Settings → Account → Soulseek | `auth_settings.dart`, `[soulseek]` in config.toml | Done. |

**What this proves and what it doesn't:**
- The gate only sees what Android reports: the app's default network is a VPN, it's the same VPN `Network` the session started on, and notifications are visible.
- It does **not** prove that traffic stays inside the tunnel. That is S2 and S4, and it's the engine's job (`bindProcessToNetwork`).
- The Mai-An gate is the second lock, not the first.

**Known gaps:**
- Completed downloads don't go into the library yet. The `onCompleted` hook exists.
- Soulseek transfers live in the Soulseek sheet, not the app's download queue.
- If the process is killed outright, the ongoing card can outlive it. It's cleared on the next launch, and it errs toward "online" when nothing is.

### Hardening pass (2026-11-28)

Audited for the three ways this can go wrong: the OS killing one side of the link, a connection without the VPN, and the wrong app acting as the engine.

| Problem found | Fix |
|---|---|
| Two `goOnline` calls at once (a search and a download tapped together) both passed the gates and logged in. The first engine stayed connected with nothing watching or disconnecting it. | The attempt is claimed before the first `await`; later callers wait for it and get its result. |
| The VPN was checked, then the network callback registered. A drop in between went unseen until after login. | Subscribe, register, then read the network again before any login. A change aborts with no login. |
| A late login after a teardown (VPN dropped mid-login) wasn't undone in every path. | Every abort path disconnects the engine again. |
| The engine dying, or ending the session itself, left Mai-An showing Online. | `SoulseekEngine.ended`: the session goes offline and says why. |
| A frozen Mai-An (Android 14+ freezes background apps) can't watch the VPN or end a drain. | The engine contract now has it hold the line itself (below), `setDraining` hands it the drain, and `appShown` re-reads the network live. |
| Any app can take the engine's package name. | `SoulseekBridge.engineIdentity`: trusted only when signed with Mai-An's key (or a pinned SHA-256). An untrusted engine is refused before it sees the password. `<queries>` entry added. |
| Peer filenames are attacker-controlled (`..\..\data\app\x.so`). | `SoulseekFile.safeRelativePath`: last two segments only, separators, `..`, control and reserved characters removed, length-capped. Oversized names and usernames are dropped from results. |
| Byte progress redrew the dock and sheet on every event (Soulseek.NET reports per buffer). | Byte-only updates coalesce to 4 Hz. Network callbacks are de-duplicated in Kotlin and Dart. |

**The engine's own obligations** (the contract in `soulseek_engine.dart`), because Mai-An's gate is the second lock:

1. `connect` gets the `networkId` Mai-An checked. The engine refuses unless its **own** default network is that VPN, because split tunnelling is per app and the engine is a different app. It then binds its process to that `Network`.
2. It watches its own default network and disconnects when it changes, reporting `network`.
3. It calls `linkToDeath` on Mai-An's binder and disconnects when Mai-An dies.
4. While draining, it stops by itself once nothing is moving.
5. It only answers callers signed with Mai-An's key. Mai-An re-checks `engineIdentity` in `onServiceConnected`, because the package can be replaced between the check and the bind, and binds with an explicit package.
6. It writes only under its own download folder, via the `safeRelativePath` rules. Mai-An's importer must also check that the real path stays inside that folder.

**Still open:**
- Soulseek sends the login password in clear to the server, so the VPN provider can see it. The Settings footer now says to use a password used nowhere else.
- `config.toml` (holding the Soulseek password, like the Qobuz token) goes into state-export zips, and Android auto-backup is on. Both behaved this way before this work.

## Rejected alternatives (on-phone)

| Option | Why not | Evidence |
|---|---|---|
| Fork Seeker and strip its UI | Its session logic references Activities directly. Untangling it plus fork upkeep (rename, version ID, notices) costs more than a host on Soulseek.NET. | E1, A5 |
| Hand off to the Seeker app | No intent filters exist, and it breaks D6. | A3 |
| Rust soulseek-rs-lib in-process via FFI | "Not ready for use"; search and download only, so it fails R1/R2. | A11 |
| slskd under Termux | glibc vs Bionic, the phantom-process killer, user-managed terminal. | A12 |
| .NET runtime inside the Flutter APK | Two managed runtimes in one process, and the VPN binding would catch Mai-An's other traffic. | A9 |
| Our own Dart client | Reimplements the protocol, against the maintainers' request. | P2, C6 |

---

## Evidence log

Grades: **Verbatim** = quoted from the page. **Summary** = from a model summary of an official page. **Secondary** = third-party or search summaries. Recheck Summary and Secondary rows before relying on them.

### Network rules: https://www.slsknet.org/news/node/681 and the Nicotine+ protocol doc

| # | Fact | Source | Grade |
|---|---|---|---|
| R1 | "Spammers, automated clients (robot/bot), combinations of such, or scripts otherwise failing to implement the full range of Soulseek® features are not allowed to connect" | slsknet rules | Verbatim |
| R2 | Alternative clients "that implement the full range of features" are "tolerated". The features are chat, search, wishlist, download, upload, and privileges. | slsknet rules | Verbatim |
| R3 | "Access to the SoulSeek® server is a privilege; not a right. It may be revoked at any time, for any reason." | slsknet rules | Verbatim |
| R4 | "You should only share and download files which you are legally allowed to or have otherwise received permission to share." | slsknet rules | Verbatim |
| R5 | "Users are allowed to connect up to a maximum 5 clients from the same IP." | slsknet rules | Verbatim |
| R7 | "It is unacceptable to use randomly generated usernames, as such automated scripting is disallowed by the official server rules." | https://nicotine-plus.org/doc/SLSKPROTOCOL.html | Verbatim |
| R8 | An anti-DDoS mechanism can ban clients that connect and disconnect too quickly. | https://aioslsk.readthedocs.io/en/latest/USAGE.html | Secondary |

### Protocol: https://nicotine-plus.org/doc/SLSKPROTOCOL.html

| # | Fact | Grade |
|---|---|---|
| P1 | "Please don't extend the protocol without the approval of Soulseek's administrators." | Verbatim |
| P2 | "Please use existing client implementations when possible instead of implementing your own." | Verbatim |
| P3 | Searches go to the server (`FileSearch`). Results come from each peer as a `FileSearchResponse` over a peer connection, so they stream in. | FileSearch verbatim; response flow summary |
| P5 | Indirect connections (`ConnectToPeer` → `PierceFirewall`) need one side to be reachable. | Partly verbatim |
| P7 | Clients join a distributed search tree, and child count is tied to upload speed (`ParentSpeedRatio`). | Verbatim (E-section fetch) |
| P8 | Since about 2024 the server sends excluded search phrases. Soulseek.NET: outgoing results "*must* be filtered to exclude" them. https://github.com/jpdillingham/Soulseek.NET | Verbatim |
| P9 | "Established clients have unique numbers to avoid impersonating each other." | Verbatim |
| N4 | Soulfind is an open-source server for development and testing, "unrelated to the official proprietary Soulseek server". | Verbatim |

### Reusable code

| # | Fact | Source | Grade |
|---|---|---|---|
| C2 | Soulseek.NET is GPL-3.0 + §7 terms. Apps "are required, as a condition of the LICENSE, to use a unique minor version number when logging in". It also requires preserved legal notices, including in "web-based dashboards". | https://github.com/jpdillingham/Soulseek.NET, LICENSE | Verbatim (part summary) |
| C6 | No Dart or Flutter Soulseek implementation exists. | Web search 2026-11-28 | Absence |
| E1 | Seeker `SessionService` calls `SeekerState.ActiveActivityRef.RunOnUiThread(...)`, `is SettingsActivity sa`, and `SeekerApplication.Toaster.ShowToast(...)`. | https://raw.githubusercontent.com/jackBonadies/SeekerAndroid/master/Seeker/Services/SessionService.cs | Verbatim |
| E2 | Soulseek.NET options: `searchResponseResolver`, `browseResponseResolver`, `directoryContentsResolver`, `userInfoResolver`, `placeInQueueResolver`, `enqueueDownload`, `maximumConcurrentUploads`, `maximumUploadSpeed`, `enableListener`, `listenPort` (default 50000), `autoAcknowledgePrivateMessages`, `acceptPrivateRoomInvitations`. | https://raw.githubusercontent.com/jpdillingham/Soulseek.NET/master/src/Options/SoulseekClientOptions.cs | Verbatim names |
| E3 | `enableDistributedNetwork` (default true), `acceptDistributedChildren` (default true), `distributedChildLimit` (0 allowed). | same | Verbatim names |
| E4 | `AcceptChildren`: "We tell the server if we want to accept child nodes" (bool). | SLSKPROTOCOL.html | Verbatim |
| E5 | `WishlistInterval`: "almost always 12 minutes, or 2 minutes for privileged users". | SLSKPROTOCOL.html | Verbatim |
| A1 | Seeker targets `net10.0-android36.0`. | https://raw.githubusercontent.com/jackBonadies/SeekerAndroid/master/Seeker/Seeker.csproj | Verbatim |
| A3 | Seeker's manifest has no `<intent-filter>`. | Seeker `Properties/AndroidManifest.xml` | Verbatim (absence) |
| A5 | Seeker is GPL-3.0-only + §7 terms: rename, unique version ID, remove "Soulseek.NET" user-facing references, mark modified versions. | https://github.com/jackBonadies/SeekerAndroid, LICENSE | Summary |
| A11 | soulseek-rs-lib 0.3.0 is "under development and not ready for use"; it does search and download only. | https://docs.rs/soulseek-rs-lib | Secondary |
| A12 | Termux uses Bionic, not glibc. Android kills phantom processes beyond 32. | https://github.com/termux/termux-packages/wiki/Termux-execution-environment | Secondary |

### Android platform

| # | Fact | Source | Grade |
|---|---|---|---|
| V5 | VPN detection: `NetworkCapabilities.hasTransport(TRANSPORT_VPN)`. A VPN can be present while split tunnelling excludes an app. | https://developer.android.com/reference/android/net/NetworkCapabilities | Primary / secondary |
| A6 | Android 14+ requires a foreground service type. `specialUse` has no time limit, and its subtype "is reviewed" in Play Console (not relevant when sideloading). | https://developer.android.com/develop/background-work/services/fgs/service-types | Verbatim |
| A7 | Android 15+: `dataSync` runs "a total of 6 hours in a 24-hour period". | https://developer.android.com/develop/background-work/services/fgs/timeout | Verbatim |
| A8 | Android 12+: apps "can't start foreground services while the app is running in the background", with exemptions including when "The user turns off battery optimizations for your app." | https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start | Verbatim |
| A9 | `bindProcessToNetwork`: if the network "ever disconnects, all Sockets created in this way will cease to work… This is by design". | https://developer.android.com/reference/android/net/ConnectivityManager | Summary |
| A13 | Mai-An holds `MANAGE_EXTERNAL_STORAGE` and `REQUEST_INSTALL_PACKAGES`, and is sideloaded. | `android/app/src/main/AndroidManifest.xml` | Repo |
| N1 | Android 14: users can dismiss notifications set with `setOngoing(true)`, CallStyle excepted. | https://developer.android.com/about/versions/14/behavior-changes-all | Verbatim |
| N2 | Android 13+: if notification permission is denied, users "still see notices related to these foreground services in the Task Manager but don't see them in the notification drawer". | https://developer.android.com/develop/ui/views/notifications/notification-permission | Verbatim |

### VPN providers (for onboarding)

| # | Fact | Source | Grade |
|---|---|---|---|
| V1 | Mullvad (July 2023) and IVPN dropped port forwarding, and NordVPN doesn't offer it. | https://www.ssdnodes.com/learn/gluetun-port-forwarding-explained, https://discuss.privacyguides.net/t/add-vpns-that-support-port-forwarding/30609 | Secondary |
| V2 | Proton offers port forwarding in its desktop apps and manual configs, but its Android app isn't listed. AirVPN reserves static ports on its website, which works with any WireGuard client. PIA and Windscribe also offer it. | https://protonvpn.com/support/port-forwarding, https://www.allaboutcookies.org/best-vpns-with-port-forwarding | Secondary |

### Behaviour of the network

| # | Fact | Source | Grade |
|---|---|---|---|
| N3 | Downloads often sit "Queued" in a peer's upload queue (one reported position: 959) for hours to weeks, and privileged users get priority. | https://groups.google.com/g/soulseek-discussion/c/3GE_BQqo-CA, https://www.noteburner.com/topic-tips/soulseek-review.html | Secondary (anecdotal) |
