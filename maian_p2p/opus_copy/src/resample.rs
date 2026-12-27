//! Any sample rate to 48 kHz, the one Opus takes for music.

/// A polyphase windowed sinc (Kaiser, about 100 dB down). Nothing up to
/// 20 kHz is touched. A song keeps its place to the sample: what comes out
/// at n stands where n / 48000 s of the song did.
pub struct Resampler {
    up: usize,
    down: usize,
    taps: usize,
    /// `up` filters of `taps` each, one for every place between two samples.
    filters: Vec<f32>,
    /// The input still needed; `input[0]` is sample `at - taps / 2 + 1`.
    input: [Vec<f32>; 2],
    /// Where the next output stands: whole input samples, and `phase / up`.
    skip: usize,
    phase: usize,
}

const OUT: usize = 48000;

fn gcd(a: usize, b: usize) -> usize {
    if b == 0 { a } else { gcd(b, a % b) }
}

/// The modified Bessel function the Kaiser window is made of.
fn bessel(x: f64) -> f64 {
    let (mut sum, mut term, mut k) = (1.0, 1.0, 1.0);
    while term > sum * 1e-12 {
        term *= (x / (2.0 * k)).powi(2);
        sum += term;
        k += 1.0;
    }
    sum
}

/// Not in order, so that the processor can add eight at a time.
fn dot(a: &[f32], b: &[f32]) -> f32 {
    let mut sums = [0f32; 8];
    for (x, y) in a.chunks_exact(8).zip(b.chunks_exact(8)) {
        for i in 0..8 {
            sums[i] += x[i] * y[i];
        }
    }
    sums.iter().sum()
}

impl Resampler {
    pub fn new(rate: usize) -> Self {
        let g = gcd(rate, OUT);
        let (up, down) = (OUT / g, rate / g);
        // Halfway down at the lower of the two rates' limits.
        let cut = rate.min(OUT) as f64 / 2.0;
        let width = (2.0 * (cut - 20000.0)).max(cut * 0.18);
        let taps = if up == down { 8 } else { (6.41 * rate as f64 / width).ceil() as usize }.next_multiple_of(8);
        let beta = 10.06;
        let mut filters = vec![0f32; up * taps];
        for (p, f) in filters.chunks_exact_mut(taps).enumerate() {
            let mut exact = vec![0f64; taps];
            for (i, x) in exact.iter_mut().enumerate() {
                let t = i as f64 - (taps / 2 - 1) as f64 - p as f64 / up as f64;
                let w = t / (taps / 2) as f64;
                let c = 2.0 * cut / rate as f64 * t * std::f64::consts::PI;
                let sinc = if c == 0.0 { 1.0 } else { c.sin() / c };
                *x = if w.abs() >= 1.0 { 0.0 } else { sinc * bessel(beta * (1.0 - w * w).sqrt()) };
            }
            let sum: f64 = exact.iter().sum();
            for (to, x) in f.iter_mut().zip(&exact) {
                *to = (x / sum) as f32;
            }
        }
        // Silence before the first sample.
        let before = vec![0f32; taps / 2 - 1];
        Self { up, down, taps, filters, input: [before.clone(), before], skip: 0, phase: 0 }
    }

    /// Takes planar samples in; `more` adds them to each side.
    pub fn push(&mut self, more: impl FnOnce(&mut [Vec<f32>; 2])) {
        for side in &mut self.input {
            side.drain(..self.skip);
        }
        self.skip = 0;
        more(&mut self.input);
    }

    /// The next stereo sample, or None: it needs more input.
    pub fn next(&mut self) -> Option<[f32; 2]> {
        let end = self.skip + self.taps;
        if end > self.input[0].len() {
            return None;
        }
        let f = &self.filters[self.phase * self.taps..][..self.taps];
        let out = [dot(&self.input[0][self.skip..end], f), dot(&self.input[1][self.skip..end], f)];
        self.phase += self.down;
        self.skip += self.phase / self.up;
        self.phase %= self.up;
        Some(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// How far a sine through [Resampler] is from the sine itself, in dB.
    fn error(rate: usize, hz: f64) -> f64 {
        let wave = |n: usize, r: usize| (2.0 * std::f64::consts::PI * hz * n as f64 / r as f64).sin() * 0.5;
        let mut r = Resampler::new(rate);
        let (mut out, mut n) = (Vec::new(), 0);
        while out.len() < OUT / 2 {
            r.push(|side| {
                for _ in 0..1000 {
                    side[0].push(wave(n, rate) as f32);
                    side[1].push(0.0);
                    n += 1;
                }
            });
            while let Some(s) = r.next() {
                assert_eq!(s[1], 0.0);
                out.push(s[0] as f64);
            }
        }
        let (mut off, mut all) = (0.0, 0.0);
        for (k, x) in out.iter().enumerate().skip(1000) {
            off += (x - wave(k, OUT)).powi(2);
            all += wave(k, OUT).powi(2);
        }
        10.0 * (off / all).log10()
    }

    #[test]
    fn music_comes_through_in_place() {
        for rate in [44100, 48000, 88200, 96000, 176400, 192000] {
            for hz in [50.0, 1000.0, 15000.0, 19500.0] {
                let e = error(rate, hz);
                assert!(e < -90.0, "{hz} Hz at {rate}: {e:.1} dB");
            }
        }
    }

    #[test]
    fn what_48_khz_cannot_hold_is_left_out() {
        for (rate, hz) in [(96000, 30000.0), (192000, 60000.0), (88200, 40000.0)] {
            let mut r = Resampler::new(rate);
            r.push(|side| {
                for n in 0..rate / 2 {
                    let x = (2.0 * std::f64::consts::PI * hz * n as f64 / rate as f64).sin() as f32;
                    side[0].push(x);
                    side[1].push(x);
                }
            });
            let mut peak = 0f32;
            let mut k = 0;
            while let Some(s) = r.next() {
                if k > 1000 {
                    peak = peak.max(s[0].abs());
                }
                k += 1;
            }
            assert!(peak < 3e-5, "{hz} Hz at {rate}: {peak}");
        }
    }
}
