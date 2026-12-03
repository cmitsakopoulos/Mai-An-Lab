#!/usr/bin/env python3
"""Live end-to-end RPC check against the paired phone, through the running
companion (http://localhost:8946/api/rpc/call).

  mai_an_mac/tool/live_rpc_check.py           read-only probes + safe round-trips
  mai_an_mac/tool/live_rpc_check.py --backup  also send a real state backup to
                                              this Mac (phone.backup_to_mac)
  mai_an_mac/tool/live_rpc_check.py --ai      also test the AI connection (one
                                              small API call on the phone's key)

Read-only probes never change anything. The round-trips read a value, write
the same value back, and check it reads back unchanged (config.toml, the
automatic-offload switch). Nothing is deleted, no download or search starts,
no database job runs. Exit status 1 when anything fails.
"""

import argparse
import json
import sys
import urllib.error
import urllib.request

PORT = 8946
URL = f"http://localhost:{PORT}/api/rpc/call"

PROBES = [
    ("rpc.methods", {}),
    ("library.status", {}),
    ("library.missing", {}),
    ("library.duplicates", {}),
    ("dsp.state", {}),
    ("settings.manifest", {}),
    ("meta.workbench", {}),
    ("downloads.state", {}),
    ("soulseek.state", {}),
    ("soulseek.wishlist", {}),
    ("soulseek.wishlist_hits", {}),
    ("search.landing", {}),
    ("search.history", {}),
    ("assistant.state", {}),
    ("stations.status", {}),
    ("stations.roadmap", {}),
    ("phone.maintenance_state", {}),
    ("config.raw_read", {}),
]


def call(method, params=None, timeout_ms=30000):
    body = json.dumps({"method": method, "params": params or {},
                       "timeout_ms": timeout_ms}).encode()
    req = urllib.request.Request(URL, data=body, method="POST", headers={
        "content-type": "application/json", "x-maian": "1",
    })
    try:
        with urllib.request.urlopen(req, timeout=timeout_ms / 1000 + 5) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except ValueError:
            return e.code, {"error": raw.decode(errors="replace")}


results = []


def record(name, ok, note=""):
    results.append((name, ok, note))
    print(f"{'PASS' if ok else 'FAIL'}  {name:<28} {note}")


def data_of(resp):
    return resp.get("data", resp) if isinstance(resp, dict) else resp


def first_path(obj):
    if isinstance(obj, str) and obj.startswith("/"):
        return obj
    if isinstance(obj, dict):
        for k in ("path", "seed"):
            if isinstance(obj.get(k), str) and obj[k].startswith("/"):
                return obj[k]
        obj = list(obj.values())
    if isinstance(obj, list):
        for v in obj:
            p = first_path(v)
            if p:
                return p
    return None


def summary(d):
    if not isinstance(d, dict):
        return str(d)[:70]
    keys = ", ".join(list(d)[:6])
    return f"{{{keys}{', …' if len(d) > 6 else ''}}}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--backup", action="store_true")
    ap.add_argument("--ai", action="store_true")
    a = ap.parse_args()

    status, r = call("rpc.methods", timeout_ms=5000)
    if status != 200:
        print(f"Phone not reachable through the companion ({status}): {r}")
        return 2
    methods = data_of(r)
    names = set(methods.get("methods", methods) if isinstance(methods, dict)
                else methods)
    print(f"Phone advertises {len(names)} methods\n")

    seed = None
    for m, p in PROBES:
        if names and m not in names and m != "rpc.methods":
            record(m, False, "not advertised by the phone")
            continue
        status, r = call(m, p)
        d = data_of(r)
        record(m, status == 200, summary(d) if status == 200 else
               f"{status} {r.get('error') or r.get('err') or r}")
        if m == "stations.roadmap" and status == 200:
            seed = first_path(d)

    # stations.walk needs a seed track; take one from the roadmap.
    if seed:
        status, r = call("stations.walk", {"seed": seed, "length": 5})
        d = data_of(r)
        record("stations.walk", status == 200,
               summary(d) if status == 200 else f"{status} {r}")
    else:
        record("stations.walk", False, "no seed track found in the roadmap")

    # art.covers (3.3): a seed's cover goes to the Mac's art store.
    if "art.covers" in names:
        status, r = call("art.covers", {"paths": [seed] if seed else []})
        cov = data_of(r).get("covers") if status == 200 else None
        record("art.covers", isinstance(cov, dict) and (not seed or seed in cov),
               f"{cov}" if status == 200 else f"{status} {r}")
        s2, r2 = call("art.covers", {})
        record("art.covers bad_args", s2 == 400, f"{s2}")

    # Round-trip: config.toml saved back exactly as read.
    status, r = call("config.raw_read")
    if status == 200:
        text = data_of(r)["text"]
        s2, r2 = call("config.raw_save", {"text": text})
        s3, r3 = call("config.raw_read")
        same = s2 == 200 and s3 == 200 and data_of(r3)["text"] == text
        warn = data_of(r2).get("warning") if s2 == 200 else None
        record("config.raw_save (same text)", same and not warn,
               f"{len(text)} bytes" + (f", warning: {warn}" if warn else ""))

    # Round-trip: the automatic-offload switch, set to what it already is.
    status, r = call("phone.maintenance_state")
    off = data_of(r).get("offload", {}) if status == 200 else {}
    if off.get("available"):
        cur = bool(off.get("autoEnabled"))
        s2, r2 = call("phone.offload_auto", {"on": cur})
        record("phone.offload_auto (same)",
               s2 == 200 and data_of(r2).get("autoEnabled") == cur,
               f"autoEnabled={cur}")
        s3, r3 = call("phone.offload_auto", {"on": "yes"})
        record("phone.offload_auto bad_args", s3 != 200, f"{s3}")
    else:
        record("phone.offload_auto", False, "offload not available")

    # The phone refuses an unknown maintenance job before touching anything.
    s, r = call("maintenance.run", {"kind": "nonsense"})
    record("maintenance.run bad_args", s != 200, f"{s}")

    if a.backup:
        s, r = call("phone.backup_to_mac", timeout_ms=120000)
        record("phone.backup_to_mac", s == 200, summary(data_of(r)))
    if a.ai:
        s, r = call("settings.ai_test", timeout_ms=30000)
        record("settings.ai_test", s == 200, str(data_of(r).get("message", r)))

    failed = [n for n, ok, _ in results if not ok]
    print(f"\n{len(results) - len(failed)}/{len(results)} passed"
          + (f"; failed: {', '.join(failed)}" if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
