# Public Soulseek via Mac Companion

On the trial Mac, open **Soulseek Live.command** in the user's Applications folder. Choose **1** for outbound-only VPN access, or **2** if your current VPN provider has assigned an incoming TCP port. Enter your public Soulseek username and hidden password in that Terminal window and leave it open. The launcher keeps them in memory until you close it. No VPN key is needed. It uses the Mac's active IPv4 utun interface.

On the paired iPhone, open **Mai An → Settings → Authentication → Open Soulseek session → Via Mac Companion → Open Mac Companion → Public Soulseek → Start public Mac session**. If already on the Companion page, start at **Public Soulseek**. Use the pairing you already saved. The Mac's mode choice and the iPhone's session start are independent. Returning to regular **Search** keeps the connection active. Submit a query there to see Soulseek alongside the selected source and library, then tap a file and confirm **Download**. The screen stays awake during the transfer. Enable **Keep Mac session when locked** to keep the session across a lock or app switch while iOS permits. If the Mac link is interrupted, reopen Mai An and tap **Retry** on the interrupted file after reconnecting. Use **Go offline** when finished.

Search for an artist or title. An active reachable peer may return results. A peer behind its own closed port may be unreachable in outbound-only mode. Select a file you have permission to download. A completed MP3, FLAC, M4A or WAV with supported audio appears in the app’s Music library. Tap **Play imported track** to listen. Other file types are available in **Files → Browse → On My iPhone → Mai An → Downloads**, or through **Share or save file** in Search. The transfer streams to iPhone storage. Free space, peer reachability and the peer’s queue determine whether it can finish. The launcher defaults to one generated three-second original tone. To share your own audio for this run, choose a folder when the Mac asks. The helper copies its audio to a private temporary folder for each session, up to 2,500 files and 2 GB. Hidden names and symlinks are skipped. The iPhone cannot select a Mac folder. A second account on another reachable peer can share its own original test WAV.

## What runs on the Mac

The live service uses the production server `server.slsknet.org:2271` and Mai An client version `20261201`. Its packaged engine includes the existing M4 room, private message, acknowledgement, wishlist, privilege and browse calls. The paired iPhone shows Messages, Rooms, Browse a user and Wishlist during a public Mac session. Type `help` in the local launcher for console commands and `watch` to display incoming events locally. Inbox and wishlist data on the phone belong to the pairing and Mac account. The private lab keeps its separate Soulfind process, synthetic accounts, protocol version and restricted peers.

Both modes use the same pinned TLS certificate. The live controller on TCP 47380 checks the existing paired phone key using a read-only connection to the pairing database. The private fixture continues to use 47360. The live host reads no other account store. A protected Mac proxy binds each outgoing IPv4 socket to the chosen utun's interface index and address. The process sandbox confines the protocol engine to that authenticated loopback proxy. DNS for the official server uses TLS over the same bound interface. The Mac ends the session on revocation, controller loss, interface loss or address change. Reconnecting requires a tap.

Outbound-only opens no peer listener and reports zero as the protocol listen port. The forwarded option opens the specified port on the tunnel and requires both an open result from Soulseek's HTTPS port checker and an incoming connection on that listener before passing account details to the engine. Ordinary NordVPN servers and the Dedicated IP option lack inbound forwarding. Nord documents a separate Dedicated Server feature. [Provider documentation](https://support.nordvpn.com/hc/en-us/articles/19483392309649-Does-NordVPN-offer-port-forwarding)

## Rebuild and check the private trial

From the checkout root on the configured trial Mac with .NET and Python 3.11 or newer:

```sh
trial="$HOME/Library/Application Support/MaiAn-Companion-Live"
mkdir -p -m 700 "$trial"
python3 -m venv "$trial/venv"
"$trial/venv/bin/pip" install 'websockets==15.0.1'
mai_an_mac/tool/soulseek_live/build.sh
dotnet build -c Release soulseek_engine/tools/TestPeer
```

The build fetches the pinned upstream source and applies the Mac's passive-mode patch. An existing Git checkout of that revision may be supplied in `SOULSEEK_SOURCE_CHECKOUT`. The private launcher expects the existing paired Companion identity and Wi-Fi endpoint under `~/Library/Application Support/MaiAn-Companion-Lab`. To install the entry point on this Mac, symlink `mai_an_mac/tool/soulseek_live/start.command` into the user's Applications folder as `Soulseek Live.command`.

```sh
"$trial/venv/bin/python" mai_an_mac/tool/soulseek_live/check_proxy.py utun5
"$trial/venv/bin/python" mai_an_mac/tool/soulseek_live/serve.py --interface utun5 --outbound-only --check
# Run while Soulseek Live is closed. Uses the retained lab's Soulfind binary, a fresh DB and generated media.
"$trial/venv/bin/python" mai_an_mac/tool/soulseek_live/check_engine.py
```

Use the current VPN interface name in place of `utun5` on another connection. The public checks complete a TCP handshake and send no login. The isolated check exercises login, room list, wishlist, privileges, a public-mode controller connected to the private server, outbound-only peer search and WAV download, and revocation with a disposable pairing. For focused coverage, run `check_engine.py --community` and then `check_engine.py --flutter-community` with Flutter on PATH. The latter drives the shared Flutter session through pinned TLS with an isolated answering peer. These checks use loopback only. A running live launch writes only its latest stage and timestamp to the private `status.json`.

The engine's [NOTICE](../../../soulseek_engine/tools/CompanionLive/NOTICE) and [GPLv3 license and additional terms](../../../soulseek_engine/LICENSE) accompany the local binary. This is a private development preview.

For the regular Search integration test, set `MAIAN_SEARCH_UI_SIMULATOR` to a disposable booted simulator UDID and run `check_engine.py` as above. The script generates a 185-second FLAC, a WAV, an MP3, an M4A and a text file. Both iPhone routes use its isolated Soulfind server. The simulator uses a disposable pairing for the Mac controller. The test verifies peer file hashes, native playback and the text file under Downloads.
