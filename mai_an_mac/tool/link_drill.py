#!/usr/bin/env python3
"""Plan 5.1, N0: break the phone's link on purpose and time the recovery.

Run on the Mac, with the Companion open, the phone connected to it, and the
phone on adb. Each drill does one thing to the phone through adb, then
follows the link journal (the Companion's, which also holds what the phone
sent) and prints every event as it lands, timed from the moment of the
drill, then a summary: when the link went down, when it came back, and
over what.

  link_drill.py wifi-blip [--secs 5]       Wi-Fi off, then on again
  link_drill.py wifi-off [--secs 60]       Wi-Fi off long enough to fall
                                           back to mobile data (remote)
  link_drill.py doze [--minutes 10]        screen off, on battery, forced
                                           into deep Doze
  link_drill.py screen-off [--minutes 60]  screen off on battery, nothing
                                           forced: the Stay reachable test
  link_drill.py cable                      you pull the cable, then put it back
  link_drill.py cable-switch               the Companion's cable link off, then
                                           on: no hands, the pull simulated
  link_drill.py watch                      just follow the journal

adb over USB is fine for every drill: if the link itself is on the cable,
the Wi-Fi drills switch the Companion's cable link off while they run
(and back on after), so the phone has to use Wi-Fi. "doze" and
"screen-off" pretend the phone is unplugged (dumpsys battery unplug) and
put everything back afterwards, also on Ctrl-C.

Phone events reach the Companion only while the phone can send them, so
they may arrive late; each is timed by the phone's own clock.
"""

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime

HOME = os.environ.get(
    "MAIAN_HOME", os.path.expanduser("~/Library/Application Support/MaiAn"))
DOWN = {"link.down", "live.down", "keepalive.miss", "sleep", "sleep.idle"}
UP = {"link.up", "live.up"}


def ui_port():
    try:
        with open(os.path.join(HOME, "ui.port")) as f:
            return int(f.read().strip())
    except (OSError, ValueError):
        sys.exit("The Companion isn't running here (no ui.port in %s)." % HOME)


class Journal:
    def __init__(self):
        self.base = "http://127.0.0.1:%d/api/link/journal" % ui_port()
        try:
            self.last = self._get(0, 1)["last"]
        except urllib.error.HTTPError as e:
            if e.code != 404:
                raise
            sys.exit("This Companion has no link journal: it predates 5.1. Run "
                     "the network/5.1 build (tool/make_app.sh --install), and "
                     "the matching phone build for the phone's half.")
        self.seen = []

    def _get(self, since, limit=500):
        url = "%s?since=%d&limit=%d" % (self.base, since, limit)
        with urllib.request.urlopen(url, timeout=5) as r:
            return json.load(r)

    def cable(self, on):
        """Switches the Companion's cable link. Turning it off waits until
        the phone is back over Wi-Fi and returns that path."""
        t0 = time.time()
        req = urllib.request.Request(
            self.base.replace("/api/link/journal", "/api/service"),
            data=json.dumps({"name": "usb", "on": on}).encode(),
            headers={"x-maian": "1", "content-type": "application/json"})
        urllib.request.urlopen(req, timeout=5).close()
        if on:
            print("Cable link back on.")
            return "cable"
        print("The link is on the USB cable: the Companion's cable link is "
              "off until the drill ends (adb keeps working).")
        while time.time() - t0 < 90:
            for e in self.poll():
                d = e.get("data") or {}
                print("  %+8.1f s   %s" % (at(e) - t0, describe(e)), flush=True)
                if e["kind"] == "link.up" and not e.get("dev") \
                        and d.get("via") not in (None, "cable"):
                    self.last_switch = at(e) - t0
                    print("  the phone is back over %s after %.1f s\n"
                          % (d["via"], self.last_switch))
                    self.seen = []
                    time.sleep(3)
                    return d["via"]
            time.sleep(0.5)
        sys.exit("The phone did not come back over Wi-Fi within 90 s.")

    def recent(self, n=200):
        return self._get(0, n)["events"]

    def poll(self):
        j = self._get(self.last)
        new = j["events"]
        if new:
            self.last = new[-1]["seq"]
        self.seen += new
        return new


def adb(*args, check=True):
    r = subprocess.run(["adb", "shell", *args], capture_output=True, text=True)
    if check and r.returncode != 0:
        sys.exit("adb shell %s: %s" % (" ".join(args), r.stderr.strip()))
    return r.stdout.strip()


def at(e):
    """Seconds since the epoch: the journal stores milliseconds."""
    t = e["at"]
    if isinstance(t, (int, float)):
        return t / 1000
    return datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()


def describe(e):
    d = e.get("data") or {}
    bits = ", ".join("%s=%s" % (k, v) for k, v in d.items()
                     if k not in ("os_at",) and v not in (None, ""))
    who = e.get("dev") or "computer"
    return "%-12s %-15s %s" % (who[:12], e["kind"], bits)


def current_path(journal):
    """The way the phone is linked now, from the newest up/down/path events."""
    for e in reversed(journal.recent()):
        d = e.get("data") or {}
        if e["kind"] in ("link.up", "live.up") and d.get("via"):
            return d["via"]
        if e["kind"] == "path" and d.get("kind"):
            return "remote (%s)" % d["kind"]
        if e["kind"] in ("link.down", "live.down"):
            return "down"
    return "unknown"


def follow(journal, t0, until, settle=10.0, stop_when_up=True):
    """Prints events until [until] (seconds after t0) or, once the link is
    back up after going down, [settle] more seconds of quiet."""
    went_down = came_up = None
    up_via = None
    quiet_since = None
    while True:
        now = time.time()
        for e in journal.poll():
            dt = at(e) - t0
            mark = "!" if e["kind"] in DOWN else "+" if e["kind"] in UP else " "
            print("  %+8.1f s %s %s" % (dt, mark, describe(e)), flush=True)
            if e["kind"] in DOWN and went_down is None:
                went_down = dt
            if e["kind"] in UP and went_down is not None and came_up is None:
                came_up = dt
                up_via = (e.get("data") or {}).get("via")
            quiet_since = time.time()
        if now - t0 > until:
            break
        if stop_when_up and came_up is not None and quiet_since \
                and now - quiet_since > settle:
            break
        time.sleep(0.5)
    return went_down, came_up, up_via


def summary(name, before, went_down, came_up, up_via):
    print("\n%s: before, the link was on %s." % (name, before))
    if went_down is None:
        print("  It never dropped.")
    else:
        print("  First trouble at %+.1f s." % went_down)
        if came_up is None:
            print("  It did not come back while watched.")
        else:
            print("  Back up at %+.1f s, over %s." % (came_up, up_via or "?"))


def drill_wifi(j, secs, name):
    before = current_path(j)
    cable_off = before == "cable"
    try:
        if cable_off:
            before = j.cable(False)
        t0 = time.time()
        print("%s: Wi-Fi off for %d s (t=0 is now)" % (name, secs))
        adb("svc", "wifi", "disable")
        try:
            r = follow(j, t0, secs, stop_when_up=False)
        finally:
            adb("svc", "wifi", "enable")
        print("  %+8.1f s   Wi-Fi back on" % (time.time() - t0))
        r2 = follow(j, t0, secs + 120)
        went_down = r[0] if r[0] is not None else r2[0]
        came_up, via = (r2[1], r2[2]) if r2[1] is not None else (r[1], r[2])
        summary(name, before, went_down, came_up, via)
    finally:
        if cable_off:
            j.cable(True)


def drill_idle(j, minutes, force_doze):
    name = "doze" if force_doze else "screen-off"
    before = current_path(j)
    t0 = time.time()
    print("%s: screen off, on battery%s, for %d min (t=0 is now)"
          % (name, ", deep Doze forced" if force_doze else "", minutes))
    adb("input", "keyevent", "223")  # KEYCODE_SLEEP
    adb("dumpsys", "battery", "unplug")
    try:
        if force_doze:
            print("  " + adb("dumpsys", "deviceidle", "force-idle"))
        follow(j, t0, minutes * 60, stop_when_up=False)
    except KeyboardInterrupt:
        print("\n  stopped early")
    finally:
        if force_doze:
            adb("dumpsys", "deviceidle", "unforce", check=False)
        adb("dumpsys", "battery", "reset", check=False)
        adb("input", "keyevent", "224", check=False)  # KEYCODE_WAKEUP
    print("  %+8.1f s   screen on, battery reset" % (time.time() - t0))
    follow(j, t0, (time.time() - t0) + 60)
    downs = [e for e in j.seen if e["kind"] in DOWN]
    print("\n%s: before, the link was on %s. %d trouble events while asleep."
          % (name, before, len(downs)))


def drill_cable_switch(j):
    before = current_path(j)
    if before != "cable":
        sys.exit("The link is on %s, not the cable: plug the phone in first."
                 % before)
    t0 = time.time()
    print("cable-switch: the Companion's cable link off (t=0 is now)")
    try:
        via = j.cable(False)
        print("  over %s after %.1f s" % (via, time.time() - t0))
        follow(j, t0, time.time() - t0 + 5, stop_when_up=False)
    finally:
        t1 = time.time()
        j.cable(True)
    print("cable link on again (t=0 is now)")
    back = None
    while time.time() - t1 < 60 and back is None:
        for e in j.poll():
            print("  %+8.1f s   %s" % (at(e) - t1, describe(e)), flush=True)
            d = e.get("data") or {}
            if e["kind"] == "link.up" and not e.get("dev") \
                    and d.get("via") == "cable":
                back = at(e) - t1
        time.sleep(0.5)
    print("\ncable-switch: to Wi-Fi in %.1f s; back on the cable %s."
          % (j.last_switch, "in %.1f s" % back if back is not None
             else "not within 60 s"))


def drill_cable(j):
    before = current_path(j)
    input("cable: pull the cable, then press Enter ")
    t0 = time.time()
    r = follow(j, t0, 30, stop_when_up=False)
    input("put the cable back, then press Enter ")
    print("  %+8.1f s   cable back" % (time.time() - t0))
    r2 = follow(j, t0, (time.time() - t0) + 60)
    summary("cable", before, r[0] if r[0] is not None else r2[0],
            r2[1] if r2[1] is not None else r[1],
            r2[2] if r2[1] is not None else r[2])


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("drill", choices=["wifi-blip", "wifi-off", "doze",
                                     "screen-off", "cable", "cable-switch",
                                     "watch"])
    p.add_argument("--secs", type=int)
    p.add_argument("--minutes", type=int)
    a = p.parse_args()
    j = Journal()
    if a.drill not in ("cable", "cable-switch", "watch"):
        if subprocess.run(["adb", "get-state"], capture_output=True,
                          text=True).stdout.strip() != "device":
            sys.exit("No phone on adb.")
    if a.drill == "wifi-blip":
        drill_wifi(j, a.secs or 5, a.drill)
    elif a.drill == "wifi-off":
        drill_wifi(j, a.secs or 60, a.drill)
    elif a.drill == "doze":
        drill_idle(j, a.minutes or 10, True)
    elif a.drill == "screen-off":
        drill_idle(j, a.minutes or 60, False)
    elif a.drill == "cable":
        drill_cable(j)
    elif a.drill == "cable-switch":
        drill_cable_switch(j)
    else:
        print("following the link journal (Ctrl-C to stop)", flush=True)
        try:
            follow(j, time.time(), 10 ** 9, stop_when_up=False)
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
