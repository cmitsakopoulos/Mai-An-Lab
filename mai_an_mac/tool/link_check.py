#!/usr/bin/env python3
"""Which path is the phone using to reach the Mac companion?

Run on the Mac. Looks at the companion's live TCP connections and names the
path each one takes:

  USB          127.0.0.1 (adb reverse or the AOA cable tunnel)
  Tailscale    a 100.x tailnet address, direct or relayed (DERP)
  Hotspot/LAN  a private address on the Mac's own network

It also measures round-trip time on the Tailscale path and on the local
network, so the two can be compared.

  mai_an_mac/tool/link_check.py            one report
  mai_an_mac/tool/link_check.py --watch 30 check every 30 s, print when the path
                                 changes, and log each check as a CSV row
                                 (~/Library/Logs/MaiAn/link_check.csv)

Read-only: it never touches the companion or the phone. Remote-parity plan
step A0 (docs/REMOTE_PARITY_PLAN.md).
"""

import argparse
import csv
import ipaddress
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime

PORT = 8945
LOG = os.path.expanduser("~/Library/Logs/MaiAn/link_check.csv")
TS_CANDIDATES = ["tailscale", "/usr/local/bin/tailscale",
                 "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
CGNAT = ipaddress.ip_network("100.64.0.0/10")  # Tailscale's address range


def run(cmd, timeout=15):
    try:
        return subprocess.run(cmd, capture_output=True, text=True,
                              timeout=timeout).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def tailscale_bin():
    for c in TS_CANDIDATES:
        if run([c, "version"], timeout=5).strip():
            return c
    return None


def companion_conns(port):
    """(local, remote) pairs of ESTABLISHED connections to the server port."""
    out = run(["lsof", "-nP", "-iTCP:%d" % port, "-sTCP:ESTABLISHED"])
    conns = []
    for line in out.splitlines()[1:]:
        m = re.search(r"TCP (\S+):(\d+)->(\S+):(\d+)", line)
        if m and int(m.group(2)) == port:  # inbound only, not our own dials
            conns.append((m.group(1), m.group(3).strip("[]")))
    return sorted(set(conns))


def gateway():
    m = re.search(r"gateway: (\S+)", run(["route", "-n", "get", "default"]))
    return m.group(1) if m else None


def ts_peers(ts):
    """Tailnet IP -> peer info, from `tailscale status --json`."""
    if not ts:
        return {}, None
    try:
        d = json.loads(run([ts, "status", "--json"]))
    except ValueError:
        return {}, None
    peers = {}
    for p in (d.get("Peer") or {}).values():
        for ip in p.get("TailscaleIPs") or []:
            peers[ip] = p
    return peers, d.get("BackendState")


def ts_ping(ts, ip, count=3):
    """(ms, via) from `tailscale ping`; via is 'DERP(fra)' or an ip:port."""
    out = run([ts, "ping", "-c", str(count), "--timeout", "3s", ip], timeout=20)
    hits = re.findall(r"via (\S+) in ([\d.]+)ms", out)
    if not hits:
        return None, None
    ms = sorted(float(h[1]) for h in hits)
    return ms[len(ms) // 2], hits[-1][0]


def icmp_ms(ip, count=3):
    out = run(["ping", "-c", str(count), "-t", "5", ip], timeout=10)
    m = re.search(r"= [\d.]+/([\d.]+)/", out)
    return float(m.group(1)) if m else None


def classify(remote, peers, gw):
    try:
        a = ipaddress.ip_address(remote)
    except ValueError:
        return "unknown", remote
    if a.is_loopback:
        return "usb", "USB cable (loopback tunnel)"
    if remote in peers or a in CGNAT:
        p = peers.get(remote, {})
        name = p.get("HostName") or remote
        cur = p.get("CurAddr")
        if cur:
            host = cur.rsplit(":", 1)[0].strip("[]")
            try:
                local = ipaddress.ip_address(host).is_private
            except ValueError:
                local = False
            where = "over the local network" if local else "over the internet"
            return "tailscale-direct", "Tailscale, direct %s (%s) to %s" % (
                where, cur, name)
        relay = p.get("Relay") or "?"
        return "tailscale-relay", "Tailscale, relayed via DERP %s to %s" % (
            relay, name)
    if gw and remote == gw:
        return "hotspot", "Hotspot: the phone is the Mac's router (%s)" % remote
    if a.is_private:
        return "lan", "Local network (%s)" % remote
    return "internet", "Public internet address (%s)" % remote


def check(port, ts, deep=True):
    peers, state = ts_peers(ts)
    gw = gateway()
    conns = companion_conns(port)
    rows = []
    for local, remote in conns:
        kind, text = classify(remote, peers, gw)
        rows.append({"remote": remote, "local": local, "kind": kind,
                     "text": text})
    r = {"time": datetime.now().isoformat(timespec="seconds"),
         "gateway": gw, "tailscale": state, "conns": rows,
         "ts_ms": None, "ts_via": None, "lan_ms": None}
    if not deep:
        return r
    # Times both paths to the phone. The tailnet peer is the one the phone
    # uses if any; otherwise the first online Android peer.
    target = next((c["remote"] for c in rows if c["kind"].startswith("tailscale")),
                  None)
    if target is None:
        for ip, p in peers.items():
            if p.get("Online") and p.get("OS") == "android" and ":" not in ip:
                target = ip
                break
    if ts and target:
        r["ts_ms"], r["ts_via"] = ts_ping(ts, target)
        r["ts_target"] = target
    if gw:
        r["lan_ms"] = icmp_ms(gw)
    return r


def fmt_ms(v):
    return "-" if v is None else "%.0f ms" % v


def report(r, port):
    print("Mai An link check · %s" % r["time"])
    if not r["conns"]:
        print("  The phone isn't connected (no live connection on port %d)." % port)
    for c in r["conns"]:
        print("  Phone connection: %s" % c["text"])
        print("    %s -> %s" % (c["remote"], c["local"]))
    print("  Tailscale: %s; ping %s%s" % (
        r["tailscale"] or "not running", fmt_ms(r["ts_ms"]),
        " via %s" % r["ts_via"] if r["ts_via"] else ""))
    print("  Mac's router (%s): ping %s" % (r["gateway"] or "?",
                                            fmt_ms(r["lan_ms"])))
    kinds = {c["kind"] for c in r["conns"]}
    if "tailscale-relay" in kinds and r["lan_ms"] is not None \
            and r["ts_ms"] is not None and r["lan_ms"] * 3 < r["ts_ms"]:
        print("  Note: the link goes through a Tailscale relay although the "
              "local network answers %s faster." %
              fmt_ms(r["ts_ms"] - r["lan_ms"]))


def summary(r):
    return " + ".join(c["kind"] for c in r["conns"]) or "disconnected"


def log_row(r):
    os.makedirs(os.path.dirname(LOG), exist_ok=True)
    new = not os.path.exists(LOG)
    with open(LOG, "a", newline="") as f:
        w = csv.writer(f)
        if new:
            w.writerow(["time", "path", "phone_addr", "tailscale", "ts_ms",
                        "ts_via", "gateway", "lan_ms"])
        w.writerow([r["time"], summary(r),
                    " ".join(c["remote"] for c in r["conns"]),
                    r["tailscale"], r["ts_ms"], r["ts_via"], r["gateway"],
                    r["lan_ms"]])


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--port", type=int, default=PORT)
    ap.add_argument("--watch", type=int, metavar="SECONDS",
                    help="repeat every SECONDS, log to %s" % LOG)
    ap.add_argument("--minutes", type=float,
                    help="with --watch: stop after this long")
    ap.add_argument("--json", action="store_true", help="print JSON")
    a = ap.parse_args()
    end = time.time() + a.minutes * 60 if a.minutes else None
    ts = tailscale_bin()
    if not a.watch:
        r = check(a.port, ts)
        print(json.dumps(r, indent=2)) if a.json else report(r, a.port)
        return
    last = None
    print("Watching every %d s; log: %s (Ctrl-C stops)" % (a.watch, LOG))
    try:
        while end is None or time.time() < end:
            r = check(a.port, ts)
            log_row(r)
            s = summary(r)
            if s != last:
                report(r, a.port)
                sys.stdout.flush()
                last = s
            time.sleep(a.watch)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
