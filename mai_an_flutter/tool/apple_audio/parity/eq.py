"""The iPhone's EQ against the Companion's filters and the drawn curve
(eqCurveAt in lib/player/dsp.dart). eq.py write FILE | eq.py check FILE A B"""

import json
import sys

import numpy as np

CENTRES = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
CURVES = {
    "Rock": [4, 4, 2.9, 2, -0.4, -1.9, 0.4, 2, 3.3, 4],
    "Pop": [2, 2, 2.6, 3, 1.8, 1, -0.2, -0.9, 0.9, 2],
    "Jazz": [3, 3, 2.4, 2, 1.4, 1, 1.6, 2, 2.6, 3],
    "Classical": [3, 3, 2.4, 2, 0.2, -1, 0.8, 2, 2.6, 3],
    "Electronic": [4, 4, 2.9, 2, 0.8, 0, 1.2, 2, 2.6, 3],
    "Bass Booster": [5, 5, 3.9, 3, 1.2, 0, 0, 0, 0, 0],
    "Vocal Booster": [-2, -2, -1.4, -1, 1.4, 3, 2.4, 1.9, 0.1, -1],
    "one band +12": [0, 0, 0, 0, 12, 0, 0, 0, 0, 0],
    "zigzag 12": [12, -12] * 5,
    "level +6": [6] * 10,
    "level -12": [-12] * 10,
    "flat": [0] * 10,
}
RATES = [22050, 32000, 44100, 48000, 96000, 192000]
GRID = CENTRES + list(np.geomspace(20, 20000, 120))


def drawn(gains, hz):
    u = np.interp(np.log(hz), np.log(CENTRES), np.arange(10.0))
    i = np.minimum(u.astype(int), 8)
    f = u - i
    g = np.array(gains, float)
    return g[i] + (g[i + 1] - g[i]) * f * f * (3 - 2 * f)


if sys.argv[1] == "write":
    with open(sys.argv[2], "w") as f:
        json.dump({"curves": list(CURVES.values()), "rates": RATES, "grid": GRID}, f)
    sys.exit()

a, b = (np.loadtxt(p) for p in sys.argv[3:5])
hz, bad = np.array(GRID), []
print(f"{'curve':14} {'rate':>6}  at bands  between  vs Companion   (largest difference, dB)")
for n, (name, gains) in enumerate(CURVES.items()):
    for m, rate in enumerate(RATES):
        row, ref = a[n * len(RATES) + m], b[n * len(RATES) + m]
        ok = hz < rate * 0.45  # what the rate can carry
        off = np.abs(row - drawn(gains, hz))
        bands, between = off[:10][ok[:10]].max(), off[10:][ok[10:]].max()
        comp = np.abs(row - ref)[ok].max()
        if rate >= 44100:
            # Alike to the last digit, but for a level curve: that is a plain
            # volume here, as drawn, where the Companion's filters stray 1 to
            # 3 dB from level between the bands.
            if comp > 1e-6 and not name.startswith("level"):
                bad.append(f"{name} at {rate}: {comp:.3f} dB off the Companion")
            if bands > (1.5 if name.startswith("zigzag") else 0.05):
                bad.append(f"{name} at {rate}: {bands:.3f} dB off at a band")
        if name.startswith("level") and max(bands, between) > 1e-9:
            bad.append(f"{name} at {rate}: not level")
        if rate in (22050, 44100, 192000):
            print(f"{name:14} {rate:6} {bands:9.4f} {between:8.2f} {comp:13.2g}")
print("\n".join(bad) if bad else "The EQ is the Companion's.")
sys.exit(bool(bad))
