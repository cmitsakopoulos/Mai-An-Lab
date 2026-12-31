# Soulseek engine contract (API version 2)

What the engine APK (`com.maian.soulseek_engine`) must provide so Mai-An can drive it. Both sides are built:
- Mai-An: `SoulseekEngineLink.kt` (binder client), `lib/soulseek/soulseek_native_engine.dart` (Dart engine), and the AIDL files below.
- The engine: `soulseek_engine/` at the repo root (.NET 10 for Android on Soulseek.NET). See its README.

The plan and the reasons are in `SOULSEEK_INVESTIGATION.md` §6.

## 1. Files to share

Compile these two files into the engine unchanged:

- `packages/maian_native/android/src/main/aidl/com/maian/soulseek_engine/api/ISoulseekEngine.aidl`
- `packages/maian_native/android/src/main/aidl/com/maian/soulseek_engine/api/ISoulseekEngineCallback.aidl`

.NET for Android builds them with the `AndroidInterfaceDescription` build action. The engine's project points at Mai-An's copies, so the two can't drift.

**.NET's AIDL generator ignores `oneway`.** Its callback proxy makes every call synchronous, so the engine would wait on Mai-An for each event, and a call into a frozen Mai-An would fail. The engine sends callbacks through its own proxy (`soulseek_engine/src/CallbackProxy.cs`) with `FLAG_ONEWAY`, using the same parcel layout and transaction codes (`onEvent` is `FIRST_CALL_TRANSACTION + 4`). Any change to them needs a new API version on both sides (`SoulseekEngineLink.API_VERSION`, `NativeSoulseekEngine.apiVersion`, and the engine's `apiVersion()`).

## 2. Manifest

```xml
<permission
    android:name="com.maian.soulseek_engine.permission.BIND_ENGINE"
    android:protectionLevel="signature" />

<application>
  <service
      android:name=".EngineService"
      android:exported="true"
      android:permission="com.maian.soulseek_engine.permission.BIND_ENGINE"
      android:foregroundServiceType="dataSync">
    <intent-filter>
      <action android:name="com.maian.soulseek_engine.BIND_ENGINE" />
    </intent-filter>
  </service>
</application>
```

Mai-An declares the same permission and uses it, so the install order doesn't matter. An APK signed with another key can't declare it: Android refuses that install.

The engine needs Android 10 (API 29) or later, for MediaStore's `RELATIVE_PATH`.

Sign the engine with Mai-An's key (`~/.android/debug.keystore` during development). Otherwise:
- Android refuses the install, because both apps declare the same permission.
- Mai-An's `engineIdentity` check fails.
- The Mac companion won't offer the build (see `mai_an_mac/README.md`).

## 3. Mai-An's checks before it calls anything

In order:
1. The engine package is installed and signed with Mai-An's key.
2. Mai-An binds by explicit package, and checks the signature again once connected.
3. `apiVersion()` must equal 2. Otherwise Mai-An unbinds and asks the user to update both apps from the Mac.
4. `attach(callback)`.

Only after Mai-An's own gates have passed (VPN, notifications, account, port) does it call `connect`.

## 4. What each call must do

| Call | Engine behaviour |
|---|---|
| `apiVersion()` | Return `2`. |
| `attach(cb)` | Keep `cb`, replacing any earlier one. `cb.asBinder().linkToDeath(...)`: when Mai-An dies, **disconnect at once** (no draining). Also check `Binder.getCallingUid()` is signed with the same key (`checkSignatures`). |
| `connect(user, pass, port, networkId)` | Blocks until logged in. Find the `Network` whose `getNetworkHandle()` string is `networkId`. Refuse unless **the engine's own** default network is that VPN. `bindProcessToNetwork` it, listen on `port`, log in. Return `null`/`""` on success, else a short reason Mai-An shows the user. A `disconnect()` that arrives during the login must abort it. |
| `disconnect()` | Log out, close every peer connection, end every search (`onSearchDone`) and download (`onTransfer` with `cancelled`). Safe to call twice. Don't call `onEnded`. (Mai-An goes offline before it calls this, so these final updates are harmless.) |
| `setDraining(on)` | While on: once no transfer is moving bytes, disconnect and call `onEnded("drained", null)`. |
| `search(id, q)` | `onSearchResponse(id, json)` per peer, then `onSearchDone(id, null)` when the search window closes, or `onSearchDone(id, reason)` on failure. |
| `cancelSearch(id)` | Stop it. No further callbacks for `id`. |
| `download(id, user, filename, size)` | `onTransfer(id, json)` on each state change, and for byte progress at most 4×/s, until a final state. Write to `Music/Soulseek/<folder>/<file>` through MediaStore, with the folder and file names from the `SoulseekFile.safeRelativePath` rules. The entry stays pending (hidden) until it completes, and an unfinished one is deleted. Only audio files are accepted, and only with a known size up to 4 GB that fits in free storage (the size is the peer's claim). The entry is created when bytes start, so a download the peer queues leaves nothing behind. `localPath` on `completed` is the absolute path, for example `/storage/emulated/0/Music/Soulseek/Album/01 - Track.flac`. Mai-An then rescans its library, whose default folder is Music. |
| `cancelDownload(id)` | Stop it. A final `cancelled` update is optional. |
| `call(method, argsJson)` | API version 2's general call (§6). |

The engine must also hold the line by itself (see `soulseek_engine.dart`). It watches its own default network and, the moment it stops being the bound VPN, disconnects and calls `onEnded("network", why)`. A lost server connection sends `onEnded("disconnected", why)`. Only an explicit server kick sends `onEnded("kicked", why)`. It never reconnects on its own.

**When the engine ends a session itself** (`network`, `disconnected`, `kicked`, `drained`), it sends only `onEnded`, with no per-search or per-download finals. Mai-An pauses unfinished downloads on `onEnded`, but a `cancelled` update arriving first would read as the user cancelling them.

**Which server.** The server is fixed at build time (`-p:SoulseekServer=host:port`, which `soulseek_engine/build.sh` fills in with this Mac's address). An engine built without one refuses `connect`. The official servers are refused in code until Mai-An is a full client (M4).

## 5. JSON

Search response (`onSearchResponse`):

```json
{"username": "peer", "hasFreeUploadSlot": true, "uploadSpeed": 2048, "queueLength": 0,
 "files": [{"filename": "@@music\\Artist\\Album\\01 - Title.flac", "size": 31457280,
            "bitRate": null, "bitDepth": 16, "sampleRate": 44100, "length": 215, "isVbr": false}]}
```

`filename` is the peer's virtual path exactly as received (backslashes). `uploadSpeed` is in bytes/s. Keep one callback under ~64 KB: one-way calls in flight share half of the 1 MB binder buffer, so bigger ones fail when a few queue up. Split a huge share into several responses with the same `username`. Send only files Mai-An can use (audio, `filename` ≤ 1024 characters, `username` ≤ 64), at most 5,000 per peer.

Transfer update (`onTransfer`):

```json
{"state": "transferring", "bytes": 1048576, "queuePosition": null, "message": null, "localPath": null}
```

`state` is one of `requested`, `queuedRemotely`, `transferring`, `completed`, `failed`, `cancelled`. Set `localPath` and the final byte count matching the request on `completed`, and `message` on `failed`.

`onEnded` reasons include `network`, `disconnected`, `kicked`, `drained` and `shares` (the share was emptied while on the official network, which requires sharing). Mai-An adds `died` when the binder dies and treats missing or unknown reasons as an engine stop.

## 6. API version 2: general calls and events

Every feature after search and download (M3 and M4, see `SOULSEEK_M3_M4_PLAN.md`) goes through one call and one callback, so neither the AIDL nor the hand-written `CallbackProxy` changes per feature:

```
String call(String method, String argsJson);   // ISoulseekEngine
void onEvent(String type, String json);         // ISoulseekEngineCallback (oneway)
```

- **Arguments:** a JSON object of at most 64 KB in UTF-8 (`Calls.MaxArgsBytes`; Mai-An refuses bigger before sending). Empty means `{}`.
- **Result:** a JSON object. `{"error": "why"}` is a failure, and `why` is shown to the user, so it is written for them. `{}` is success with nothing to return. An unknown method, arguments that aren't a JSON object, or a missing or wrong-typed argument are errors, never exceptions. A crash inside a method answers a generic error and is logged in the engine; its message never crosses the binder.
- **Threads:** Mai-An runs `call`s on their own pool of 4 threads, apart from the queue that carries `disconnect`, `search` and `download`, so a slow call never delays going offline. A method that waits on the network has its own timeout in the engine.
- **Events:** each `json` is an object under ~64 KB, like the other callbacks; a bigger one is split by its sender. Mai-An passes on only events that arrive during a session, and drops ones whose JSON it can't read.

| Method | Arguments | Result |
|---|---|---|
| `methods` | none | `{"methods": [...]}`: every method this engine answers, so Mai-An can tell a missing feature from a broken one. |
| `setShares` | `{"part", "parts", "root", "files": [{"virtualPath", "path", "size", "length"?, "bitRate"?, "sampleRate"?, "bitDepth"?}]}` | `{}` for each part but the last; `{"files": n}` when the last commits the list. Sent before `connect`, part 0 first (with the share folder as `root`). One bad entry or a part out of order fails the whole list, so a half-listed share never goes live. Every `virtualPath` is `@@maian\…` with at least one folder; every `path` must be inside `root`. At most 100,000 files. Kept in memory only. |
| `setClientVersion` | `{"version": n}` | `{}`, or an error when `n` is taken by another client (100, 760–7699999, 9999) or outside 1–2147483647. The client minor version sent at the next login (Soulseek.NET licence, Additional Terms 5). Default 20261201. Mai-An sends it before every login and stops if it's refused. |
| `setUploadLimits` | `{"wifi": 1–10, "cellular": 1–10}` | `{}`. Uploads at once; the engine picks by what carries the VPN. No speed cap. |
| `storageAccess` | none | `{"granted": bool}`: may the engine read the shared files? When not, Mai-An opens the engine's `PermissionActivity` (Android's prompt) and doesn't log in. |
| `cancelUpload` | `{"id"}` | `{}`. Stops sending that file. |
| `setWishlist` | `{"terms": [text, …]}` | `{"terms": n}`. Sent before every `connect` (an empty list clears it) and again when the user changes it while online. At most 50 terms of 100 characters; blanks skipped, repeats kept once. In memory only. While online the engine runs one term per server `WishlistInterval` (never under 60 s; the first after a full interval), taking turns. |
| `sendMessage` | `{"username", "message"}` | `{}` once the server took it. |
| `ackMessage` | `{"id"}` | `{}`. Mai-An calls it after storing a `message` event. An id past 2^31 arrives negative and Soulseek.NET can't acknowledge it: `{}`, and the server sends the message again next login (Mai-An stores by id, so it shows once). |
| `roomList` | `{"refresh"?: bool}` | `{"rooms": [{"name", "users"}]}`: public rooms, biggest first, at most 300. The server's list from login unless `refresh`. |
| `joinRoom` | `{"room"}` | `{"room", "userCount", "users": [names, at most 500]}`. One room at a time: joining leaves the last. The room is left when the session ends. |
| `leaveRoom` | `{"room"}` | `{}`. |
| `sayInRoom` | `{"room", "message"}` | `{}`. Only the joined room. The server echoes it to everyone in the room, so it comes back as a `roomMessage`. |
| `privileges` | none | `{"days": n}`. Also sent as an event after login. |
| `userInfo` | `{"username"}` | `{"username", "presence": "online"/"away"/"offline", "privileged", "files", "folders", "averageSpeed", "description"?, "uploadSlots"?, "queueLength"?, "hasFreeUploadSlot"?, "infoError"?}`. Presence and share size come from the server's watch request (the official server never answers a plain status request for a name nobody has); an unknown name fails the call. `averageSpeed` is bytes per second. The info fields only when the user answered (`infoError` says why not). Description cut to 1,000 characters; no picture. |
| `browse` | `{"id", "username"}` | `{}` at once; the files arrive as `browse` events, then one `browseDone`. A new `browse` with the same id replaces the old. |
| `folder` | `{"id", "username", "folder"}` | As `browse`, for one folder of the user's share, whole (a search answers only with the files that matched). Gives up after 15 s. Host engine since 5.3; ask `methods` before using it on the phone. |
| `cancelBrowse` | `{"id"}` | `{}`. No `browseDone` follows. |

Messages (private and room) are one line of at most 2,048 UTF-8 bytes: servers drop one with a line break without a word (Soulfind does), so the engine refuses it with a reason, and Mai-An turns line breaks into spaces before sending. Every name argument is 1–64 characters with no control characters. A call that waits on the server gives up after 15 s.

**What the engine does with the share list.** It answers other users' searches (every word must match, `-word` excludes, at most 100 files) and browses from it, leaving out every file with a phrase the server excludes. A peer gets a file only when the name it asks for is exactly one on the list; the path read always comes from the list, and at the moment the upload starts the file must still be the listed size and, with links resolved, inside `root`. It joins the distributed network only with something to share, and never accepts children. With files listed but no read access, `connect` refuses.

| Event | JSON |
|---|---|
| `upload` | `{"id", "username", "filename", "size", "bytes", "state", "message"}`. `state` is `queued`, `transferring`, `completed`, `failed` or `cancelled`; byte progress at most 4×/s. Uploads end with the session, with no final events: Mai-An drops its list when it goes offline. They never keep a session alive (drain counts downloads only). |
| `message` | `{"id", "username", "message", "timestamp" (ms, UTC), "replayed"}`. A private message, not yet acknowledged. Sent from the moment the client exists, so messages the server replays at login may arrive before `connect` returns. |
| `roomMessage` | `{"room", "username", "message", "timestamp"}`. Only for the joined room. |
| `roomUser` | `{"room", "username", "joined": bool}`. Someone joined or left the joined room (our own join may show too). |
| `privileges` | `{"days"}`. After login. |
| `wishlistResult` | A search response (`username`, `hasFreeUploadSlot`, `uploadSpeed`, `queueLength`, `files`, as `onSearchResponse`) with `"term"` first. Audio files only, as searches. Split like search responses. |
| `browse` | A search response with `"id"` first: part of a user's share, each file named `folder\file`. Audio only, at most 25,000 files in all. |
| `browseDone` | `{"id", "error"}`; `error` is null on success, else why, for the user. |

## 7. Mai-An's side, for reference

- `SoulseekEngineLink.kt`:
  - binds with a 10 s timeout, by explicit package;
  - runs calls off the main thread, and the login on its own thread;
  - accepts callbacks only from the engine's UID;
  - on any break (`onServiceDisconnected`, `onBindingDied`, binder death) tells Dart `ended/died` and unbinds, with no automatic rebind;
  - when Mai-An's Dart detaches, tells the engine to disconnect and unbinds.
- `NativeSoulseekEngine`: one instance per session. `call(method, args)` and `events` are API version 2. It binds in `connect` and unbinds in `disconnect` or on `ended`, so the engine process doesn't outlive the session.
- Tests: `test/soulseek_native_engine_test.dart`, which runs the session end to end over a scripted wire. The engine's call dispatch is tested on the Mac by `soulseek_engine/tools/CallsTest`.
