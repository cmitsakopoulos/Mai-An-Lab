# 5.0: the home server

Draft, 2026-12-07. Nothing built. Released only when every stage is tested
on real machines (5.0.x fixes after that). Steps are logged here as in
PLAN_4.5.md.

## What the user decided

- **Peers, one truth** (2026-12-07, PLAN_4.6 Q3). Every device runs the same
  core and holds the whole catalogue; the newest change wins (4.5's clock and
  log). No device is a hub the others need.
- **The server is a separate machine**, running Linux or Windows. It is always
  on, holds most of the music, and does work for the other devices.
- **No release until 5.0 is fully tested.**

## What 4.5 already gives

The sync engine is built for more than two devices: changes carry their
origin and are passed on, each device keeps a version vector per origin, the
clock never runs backwards, deletions are final. The convergence tests
already run several simulated devices. What limits it to two is **pairing
(D5)** and **the link** (one phone ↔ one Mac).

## The shape

- **One program, `maian`, on every computer.** On the Mac it has its window;
  on the server it runs headless and its page is opened from a browser on
  another device. No separate server app.
- **A household:** the devices that share one catalogue. A new device joins
  by pairing with any member; any member can remove one. Each pair of devices
  that can reach each other syncs; the server is simply the one that is
  always reachable.
- **Files have a home.** Each song's files live on one or more devices.
  You choose where (keep on this phone, keep on the server, both). **A device
  never removes the last copy of a song**: the phone lets go of a file only
  after another device has confirmed it holds it intact (same hash).
- **Work is sent as jobs, not remote calls.** A job (download this, analyse
  these) is a synced entry. The phone posts it and may go away; the server
  does it and the result arrives as a grey song at the next sync. Live search
  results are the exception: they need a live link to the server, and they
  are small.

## Stages

| Stage | What | Notes |
|---|---|---|
| A | **Groundwork on the Mac, no visible change**: an OS layer (data folder, start at login, stay awake, network, drive identity, open/reveal), a folder browser inside the page (no native pickers), ffmpeg for covers instead of `sips`, `package:path` with an audit of every containment check, Windows file-name rules in `cleanFilename`, retries on rename/delete, "Mac" → "computer" in the UI, tests on Linux/Windows/macOS in CI | CROSS_PLATFORM_PLAN Phase 0. The path audit is security work: received files must stay inside their folder on every OS. |
| B | **Headless `maian` on Linux**: systemd unit, `libmaian_p2p.so` (x64, arm64), tarball + `install.sh`, then a Docker image | Phase 1. The page today is served to localhost only; from another device it needs a login tied to pairing (B2). |
| B2 | **The page from another device**: signed in by pairing, over the LAN and the remote link | Without it a headless server has no settings screen. |
| C | **Households**: lift D5; pair three or more devices; each syncs with whichever members it reaches | Engine unchanged; pairing, the device list, removal, and the link's choice of peer change. The link protocol bumps. |
| D | **Where files live**: a per-song home, moving music between devices, the last-copy rule, "free up space on this phone" | Builds on 4.5's grey songs and downloads. |
| E | **The server searches and downloads**: Qobuz/Deezer clients into `mai_an_core`, a fail-closed VPN gate on the server, jobs from the phone | PLAN_4.6 H1–H3. Q2 (accounts) applies. |
| F | **The remote link and Search page** | PLAN_4.6 L1–L2 and S1–S4. L1 first: measure before changing. |
| G | **Windows** | Phase 2, see "Windows as a server" below. |
| H | **Soulseek on the server**, only if Q1 is reopened | One login per account, so the phone would search through the server. |

Order: A, then B and B2, then C and D (the core of 5.0), then E, F, G. H last
or never.

## Windows as a server

Windows is the harder server:

- **Running unattended.** A task at logon needs a signed-in user. A service
  runs without one (no user Music folder, no mapped drives), which is right
  for a headless server if its folders are set explicitly; wrong for a
  desktop companion. So: a service for the server, a logon task for a
  desktop.
- **Windows Update restarts the machine.** The service must start on boot and
  resume its jobs.
- **Firewall:** a network marked Public blocks the beacon and the page. The
  remote link needs no inbound port and is the fallback.
- **Docker under WSL2** sits behind its own NAT, so the beacon can't reach it.
  Run natively.
- **VPN gate:** Linux can put the server's outside traffic in a network
  namespace that only has the VPN. Windows has no equivalent; it needs route
  checks and sockets bound to the VPN interface, re-checked on every change.
- **Code signing:** unsigned, SmartScreen warns; Azure signing is US/Canada
  only for individuals (CROSS_PLATFORM_PLAN §D).

## Open questions

- **Q1. Release 4.5 first, or hold it for 5.0?** 4.5 is tested.
- **Q2. Accounts on the server** (Qobuz/Deezer): its own login, or copied from
  the phone at pairing?
- **Q3. Test machines.** A Linux box or VM, and a Windows PC or a Windows 11
  ARM VM on the Mac.
- **Q4. PLAN_4.6** becomes stages E and F here, with no 4.6 release.
- **Q5. Soulseek on the server** (stage H): still phone-only unless reopened.
- **Q6. Smaller copies through a relay** against "downloads keep the original
  file" (PLAN_4.6 Q6).
