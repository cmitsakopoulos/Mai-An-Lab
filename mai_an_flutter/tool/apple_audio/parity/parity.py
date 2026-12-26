"""Punch on the iPhone against Android's PunchProcessor.kt and the
Companion's punch_worklet.dart, on synthetic signals.

parity.py write DIR   the scenarios (NAME.scn) and their sound (NAME.in, f32)
parity.py check DIR   what came out: NAME.ios.out, NAME.kt.out, NAME.js.out,
                      and the meter readings NAME.iosm, NAME.ktm

The iPhone and the Companion play 20 ms late; Android holds those 20 ms back
and gives them at the end, so its sound is compared 20 ms later.
"""

import sys
from pathlib import Path

import numpy as np

ON = "enabled=true"
PRESETS = {
    "subtle": "amounts=0.35,0.15,0.05,0;memoryMs=300;maxBoostDb=5;headroomDb=2",
    "punchy": "",
    "heavy": "amounts=0.9,0.5,0.2,0.05;memoryMs=800;maxBoostDb=12;outputDb=-2",
    "drop": "amounts=0.7,0.2,0,0;attackMs=10;releaseMs=150;memoryMs=2500;maxBoostDb=9;outputDb=-2;ease=0.5",
    "tame": "amounts=-0.4,-0.25,-0.15,-0.1;memoryMs=300;maxBoostDb=6;outputDb=0",
}
rng = np.random.default_rng(53)


def beat(rate, seconds, level=0.5):
    """Kicks and hats over a steady bass and noise: hits in every band."""
    t = np.arange(int(rate * seconds)) / rate
    k, h = t % 0.5, (t + 0.25) % 0.5
    return level * (
        0.9 * np.sin(2 * np.pi * (55 * k + 4 * (1 - np.exp(-k / 0.02)))) * np.exp(-k / 0.09)
        + 0.15 * np.sin(2 * np.pi * 82 * t) + 0.1 * np.sin(2 * np.pi * 700 * t)
        + 0.3 * rng.standard_normal(t.size) * np.exp(-h / 0.02) + 0.01 * rng.standard_normal(t.size))


def sweep(rate, seconds, level=0.4):
    t = np.arange(int(rate * seconds)) / rate
    hi = min(20000, rate * 0.45)
    r = np.log(hi / 20)
    return level * np.sin(2 * np.pi * 20 * seconds / r * (np.exp(t / seconds * r) - 1))


def scenarios():
    """name -> (rate, channels, buffer, sound (mono or frames x ch), steps).
    A step is a line of the scenario, or a number of frames to feed; None
    feeds the rest."""
    for name, p in PRESETS.items():
        yield name, 48000, 2, 4096, beat(48000, 3), [f"params {ON};{p}", None]
    for rate in (22050, 32000, 44100, 88200, 96000, 192000):
        yield f"rate{rate}", rate, 2, 4096, beat(rate, 1.5), [f"params {ON};{PRESETS['heavy']}", None]
    # The buffer's size must not matter at all.
    x = beat(44100, 1.5)
    for size in (1, 37, 512, 1024, 4096):
        yield f"buffer{size:04}", 44100, 2, size, x, [f"params {ON}", None]
    impulse = np.zeros(48000)
    impulse[[9600, 30000]] = 0.9, -0.5
    yield "impulse", 48000, 2, 4096, impulse, [f"params {ON}", None]
    yield "sweep", 48000, 2, 4096, sweep(48000, 4), [f"params {ON};{PRESETS['heavy']}", None]
    yield "silence", 48000, 2, 4096, np.zeros(48000), [f"params {ON}", None]
    gap = beat(48000, 3)
    gap[48000:96000] = 0
    yield "silent_gap", 48000, 2, 4096, gap, [f"params {ON}", None]
    yield "loud", 48000, 2, 4096, np.clip(beat(48000, 4, 1.4), -1, 1), [f"params {ON};{PRESETS['heavy']}", None]
    yield "clipping", 48000, 2, 4096, beat(48000, 3, 3), [f"params {ON};{PRESETS['heavy']};outputDb=12;ceilingDb=-1", None]
    broken = beat(48000, 1.5).astype(np.float32)
    broken[[30000, 30001, 40000, 41000]] = np.nan, np.inf, -np.inf, 1e9
    yield "broken", 48000, 2, 4096, broken, [f"params {ON}", None]
    yield "mono", 44100, 1, 1024, beat(44100, 1.5), [f"params {ON}", None]
    six = np.stack([beat(48000, 1.5, 0.5 / (c + 1)) for c in range(6)], 1)
    yield "six_channels", 48000, 6, 1024, six, [f"params {ON}", None]
    yield "eight_bands", 48000, 2, 4096, beat(48000, 2), [
        f"params {ON};crossoversHz=60,120,250,500,1000,3000,8000;amounts=0.8,0.6,0.5,0.4,0.3,0.2,0.1,0.05", None]
    yield "one_band", 48000, 2, 4096, beat(48000, 2), [f"params {ON};crossoversHz=;amounts=1", None]
    yield "odd_settings", 48000, 2, 4096, beat(48000, 2), [
        f"params {ON};crossoversHz=3000,5,120,121,1e9,500;amounts=99,-0.2;attackMs=0;memoryMs=-1;headroomDb=99", None]
    yield "off", 44100, 2, 4096, beat(44100, 1), ["params enabled=false", None]
    b = 12 * 4096
    yield "switching", 48000, 2, 4096, beat(48000, 7), [
        b, f"params {ON};{PRESETS['heavy']}", b, "params enabled=false", b, f"params {ON};{PRESETS['drop']}", None]
    yield "splits_dragged", 48000, 2, 4096, beat(48000, 3), [
        f"params {ON}", b, f"params {ON};crossoversHz=200,900,5000", None]
    yield "new_bands", 48000, 2, 4096, beat(48000, 3), [
        f"params {ON}", b, f"params {ON};crossoversHz=250,2000;amounts=0.6,0.2,0.1", None]
    yield "seeks", 48000, 2, 4096, np.clip(beat(48000, 6, 1.4), -1, 1), [
        f"params {ON}", 2 * b, "seek 4800000", b + 1000, "seek 0", 700, "seek 96000", None]


def write(folder):
    for name, rate, ch, size, x, steps in scenarios():
        x = np.asarray(x, np.float32)
        if x.ndim == 1:
            # The sides differ, or a mix-up of channels would pass.
            x = np.stack([x * (1 - 0.3 * (c % 2)) for c in range(ch)], 1)
        look = int(np.floor(rate * 0.02 + 0.5))
        x = np.concatenate([x, np.zeros((look, ch), np.float32)])  # what AVPlayer plays past the end
        left, lines = len(x), [f"format {rate} {ch}", f"buffer {size}"]
        for s in steps:
            n = left if s is None else s
            lines.append(s if isinstance(s, str) else f"feed {n}")
            left -= 0 if isinstance(s, str) else n
        (folder / f"{name}.scn").write_text("\n".join(lines) + "\n")
        x.astype("<f4").tofile(folder / f"{name}.in")


def rows(path):
    return [np.array(line.split(), float) for line in path.read_text().splitlines()]


def check(folder):
    failed, first = [], None
    kotlin = any(folder.glob("*.kt.out"))
    print(f"{'scenario':16} {'vs Android':>12} {'vs Companion':>13} {'meter dB':>9} {'readings':>8}  peak")

    def fail(name, why):
        failed.append(f"{name}: {why}")

    for scn in sorted(folder.glob("*.scn")):
        name, lines = scn.stem, scn.read_text().splitlines()
        rate, ch = map(int, lines[0].split()[1:])
        look = int(np.floor(rate * 0.02 + 0.5))
        x, y = (np.fromfile(folder / f"{name}{e}", "<f4").reshape(-1, ch) for e in (".in", ".ios.out"))
        seeks = any(line.startswith("seek") for line in lines)
        android = companion = meter = float("nan")
        n = 0
        if not np.isfinite(y).all():
            fail(name, "not finite")
        if kotlin:
            k = np.fromfile(folder / f"{name}.kt.out", "<f4").reshape(-1, ch)
            if seeks:
                # A seek drops what Android held; the iPhone goes quiet 20 ms.
                parts, a, b = [], 0, 0
                feeds = [0]
                for line in lines:
                    if line.startswith("seek"):
                        feeds.append(0)
                    elif line.startswith("feed"):
                        feeds[-1] += int(line.split()[1])
                for i, f in enumerate(feeds):
                    if y[a:a + min(look, f)].any():
                        fail(name, "sound from before the seek")
                    m = max(0, f - look)
                    parts.append((y[a + look:a + f], k[b:b + m]))
                    a, b = a + f, b + m
                d = max((np.abs(p - q).max() for p, q in parts if len(p)), default=0)
            else:
                # Same length, and Android's end is the iPhone's too.
                if len(k) != len(x):
                    fail(name, f"Android gave {len(k)} of {len(x)} frames")
                apart = np.abs(y[look:] - k[:-look]).max(1)
                if name == "new_bands":
                    # With a new number of bands Android fades the split sound
                    # in while it still gives whole frames; the iPhone, like
                    # the Companion, waits those 20 ms. The same after that.
                    at = 12 * 4096
                    apart[at:at + rate // 2] = 0
                d = apart.max()
                if y[:look].any():
                    fail(name, "sound before the look-ahead was full")
            android = float(d)
            # Switched off, Android gives the last 20 ms with its fade all but
            # done (within 0.01 dB), the iPhone as they came.
            if android > (1e-5 if name in ("switching", "new_bands") else 0):
                fail(name, f"differs from Android by {android:.2g}")
            a, b = rows(folder / f"{name}.iosm"), rows(folder / f"{name}.ktm")
            n = len(a)
            if len(a) != len(b):
                fail(name, f"{len(a)} readings, Android {len(b)}")
            elif a:
                meter = max(np.abs(p[1:] - q[1:]).max() for p, q in zip(a, b))
                late = max(abs(p[0] - q[0] - look * 1e6 / rate) for p, q in zip(a, b))
                if meter > 2e-3:
                    fail(name, f"meter differs by {meter:.2g} dB")
                if late > 2:
                    fail(name, f"readings {late:.0f} us off the 20 ms")
        js = folder / f"{name}.js.out"
        # The worklet takes settings every 128 frames, so steady ones only (and
        # a change of bands, where it is the one to follow). It also fades its
        # trim in over the silent first 20 ms: the same from 0.2 s on, or once
        # the slow headroom has caught up.
        if js.exists() and (name == "new_bands" or sum(line.startswith("params") for line in lines) == 1):
            start = len(y) - rate // 2 if name == "loud" else rate // 5
            companion = float(np.abs(y - np.fromfile(js, "<f4").reshape(-1, ch))[start:].max())
            if companion > 2e-4:
                fail(name, f"differs from the Companion by {companion:.2g}")
        if name == "off" and not np.array_equal(y[look:], x[:-look]):
            fail(name, "off is not bit-exact")
        if name.startswith("buffer"):
            first = y if first is None else first
            if not np.array_equal(y, first):
                fail(name, "the buffer's size changes the sound")
        print(f"{name:16} {android:12.2g} {companion:13.2g} {meter:9.2g} {n:8}  {np.abs(y).max():.4f}")
    print("\n".join(failed) if failed else "All the same.")
    if not kotlin:
        print("SKIPPED: Android (set KOTLINC to a Kotlin compiler)")
    sys.exit(bool(failed))


{"write": write, "check": check}[sys.argv[1]](Path(sys.argv[2]))
