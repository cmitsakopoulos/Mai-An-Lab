# 4.6: a faster remote link, Search on the Mac, search on the host

Draft, 2026-12-06. Nothing built yet. **2026-12-07: proposed to fold into
PLAN_5.0.md as its stages E and F (no 4.6 release); see its Q4.** Work starts after 4.5 ships (its
Pixel checks come first). Steps are on one branch, logged here as in
PLAN_4.5.md.

## Why

- **The remote link is slow when relayed.** n0's free relays throttle each
  connection (a token bucket, limits unpublished and "tuned as needed"),
  share their capacity with every iroh user, and are meant for "development
  and hobby use only". A relayed byte also takes two hops. A direct path
  skips the relay and its limit.
- **The Mac's Search page does too many jobs.** It searches the library
  (which ⌘K and the Library page already do), proxies three outside sources
  that run on the phone, and carries Soulseek's controls, the wishlist,
  previews and the new-releases cards. Every outside download lands on the
  phone, and the page doesn't say so. Its Library line ("this Mac's copy of
  the phone's library") is no longer true since 4.5.
- **The host should be able to search by itself**, as groundwork for the
  home server. Today the Mac can't search Qobuz or Deezer while the phone is
  away.

## Steps

### L: the remote link

| Step | What | Notes |
|---|---|---|
| L1 | **Show the path.** The phone's link status and the Mac's Devices page say *Direct* or *Through a relay*, with the delay, and how much has moved. | The tunnel already reports it (`path_summary` in `maian_p2p/src/tunnel.rs`); nothing shows it. Measure before changing anything else. |
| L2 | **A fixed port on the Mac**, with a check that says whether the phone can reach it directly. Setting: off (today) or a UDP port number you forward on your router. | One reachable side is enough for a direct path, so a forwarded port on the Mac makes the phone go direct on mobile data, ProtonVPN and most public Wi-Fi. The Mac already asks the router (UPnP/NAT-PMP, `portmapper`), but many routers have it off. iroh binds to a given port via the endpoint builder. |
| L3 | **Lighter transfers through a relay.** Only if L1 shows relayed transfers are the slow part. | Open: sending smaller copies (AAC) through a relay contradicts 4.5's "downloads keep the original file". See Q6. |

A self-hosted relay (built in A6) stays as it is: it only helps on a rented
server. At home it needs a forwarded port, and with one, L2 is simpler.

### S: Search on the Mac

| Step | What | Notes |
|---|---|---|
| S1 | **Library search leaves the Search page.** ⌘K and the Library page's filter are where you find your own music. | One library since 4.5, so one place to look. |
| S2 | **The page is for getting new music:** Qobuz, Deezer, Soulseek, and the new-releases cards. One visible choice: *Downloads go to: Phone / This Mac* (This Mac once H3 exists; until then it says *Phone*). | The rule: the device that searches is the device that downloads. |
| S3 | **Soulseek's controls in one sheet** (stay online, wishlist, share rescan), so the results aren't crowded. | Behaviour unchanged: Soulseek stays on the phone. |
| S4 | **A look pass** once S1–S3 are in, from the user's screenshots. | |

### H: search on the host

| Step | What | Notes |
|---|---|---|
| H1 | **The Qobuz and Deezer clients move to `mai_an_core`**, no visible change. | `mai_an_flutter/lib/sources/` is plain Dart except `source_config.dart` (Flutter's `foundation`). The download queue is more tied to the phone and needs a Flutter-free half. |
| H2 | **A VPN gate on the host**, fail-closed like the phone's: refuse unless the default route and all public IPv4 go through a VPN interface, re-checked on network changes, sockets bound to that interface. | The Soulseek engine's `VpnRoutes`/`RouteCoverage` is the template. On Linux later, a network namespace that only has the VPN is cleaner. |
| H3 | **Qobuz and Deezer search and download on the Mac**, into the Mac's library, behind H2. The Mac page uses its own search when it can, else the phone's, with the same screen. | Needs a decision on credentials (Q2). Capabilities already decide what the page shows (`rpcCan`). |

Soulseek on the host is **not** in this plan (Q1).

## Open questions

- **Q1. Soulseek on the host.** It stays phone-only (the 2026-11-28
  decision) unless the user reopens it. A Soulseek account allows one login
  at a time, so if the host ever holds it, the phone would search *through*
  the host, never alongside it.
- **Q2. Accounts on the host.** Its own Qobuz/Deezer login, or copied from
  the phone at pairing? One account used from two addresses at once may
  clash (not checked).
- **Q3. How tightly the apps are bound. Decided 2026-12-07: peers.** Every
  device runs the same core and holds the whole catalogue; the newest change
  wins (4.5's clock and log), whatever the connection did. No device is a hub
  the others need. Remote control is kept only for what one device alone can
  do (its speaker, its VPN). An always-on server is one more peer, never the
  master.
- **Q4. "Operation mode".** An always-on host that stores songs, keeps the
  catalogue, takes offloaded work, and (most ambitious) runs a phone's
  Soulseek search, downloads, analyses and sends the result ready. A
  setting on the Mac app, or a headless `maian` that the Mac app is one
  window onto?
  *Direction (2026-12-07, not yet decided):* a headless `maian` that is
  always on, holds most of the files, and takes **jobs** from the other
  devices (search, download, analyse behind its VPN). A job is a synced
  entry, not a live call: the phone posts it, may go away, and finds the
  result (a grey song, ready to download) at the next sync. Live search
  results still need a live link. Open: which machine runs it (this Mac, or
  a separate Linux box, which needs the postponed Linux port).
- **Q5. One phone ↔ one Mac (D5).** A home server for others likely means
  more than one phone per host. Lift D5, and when?
- **Q6. Smaller copies through a relay** (L3) against "downloads keep the
  original file".
