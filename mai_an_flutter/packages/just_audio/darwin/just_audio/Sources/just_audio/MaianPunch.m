#import "MaianPunch.h"
#import <os/lock.h>
#include <math.h>
#include <time.h>

static os_unfair_lock controlLock = OS_UNFAIR_LOCK_INIT;
static PunchParams controls;
static unsigned controlRevision = 1;
enum { blockFrames = 32 };

static double number(NSDictionary *m, NSString *key, double fallback, double lo, double hi) {
    NSNumber *n = m[key];
    if (![n isKindOfClass:NSNumber.class] || !isfinite(n.doubleValue)) return fallback;
    return fmax(lo, fmin(hi, n.doubleValue));
}

BOOL MaianSetPunch(NSDictionary *m) {
    if (![m isKindOfClass:NSDictionary.class]) return NO;
    NSArray *cuts = m[@"crossoversHz"], *amounts = m[@"amounts"];
    if (![cuts isKindOfClass:NSArray.class] || cuts.count >= punchBands ||
        ![amounts isKindOfClass:NSArray.class] || amounts.count != cuts.count + 1) return NO;
    PunchParams next = {0};
    next.enabled = [m[@"enabled"] isEqual:@YES];
    next.bands = (unsigned)amounts.count;
    for (unsigned i = 0; i < next.bands; i++) {
        if (![amounts[i] isKindOfClass:NSNumber.class] || !isfinite([amounts[i] doubleValue])) return NO;
        next.amounts[i] = fmax(-4, fmin(4, [amounts[i] doubleValue]));
        if (i < cuts.count) {
            if (![cuts[i] isKindOfClass:NSNumber.class]) return NO;
            double f = [cuts[i] doubleValue];
            if (!isfinite(f) || f < 20 || f > 20000 || (i && f <= next.cuts[i-1])) return NO;
            next.cuts[i] = f;
        }
    }
    next.attack = number(m, @"attackMs", 5, 0.05, 1000);
    next.release = number(m, @"releaseMs", 60, 1, 5000);
    next.memory = number(m, @"memoryMs", 400, 10, 60000);
    next.smooth = number(m, @"smoothMs", 3, 0.1, 1000);
    next.maxBoost = number(m, @"maxBoostDb", 8, 0, 24);
    next.floor = number(m, @"floorDb", -50, -120, 0);
    next.output = number(m, @"outputDb", -1, -24, 12);
    next.ceiling = number(m, @"ceilingDb", -0.3, -24, 0);
    next.limiterRelease = number(m, @"limiterReleaseMs", 80, 1, 5000);
    os_unfair_lock_lock(&controlLock);
    controls = next;
    controlRevision++;
    os_unfair_lock_unlock(&controlLock);
    return YES;
}

static double coefficient(double ms, double frames, double rate) {
    return -expm1(-frames * 1000 / (ms * rate));
}

void MaianRefreshPunch(MaianPunch *p, double rate) {
    if (!os_unfair_lock_trylock(&controlLock)) return;
    if (p->revision == controlRevision) {
        os_unfair_lock_unlock(&controlLock);
        return;
    }
    unsigned revision = controlRevision;
    PunchParams next = controls;
    os_unfair_lock_unlock(&controlLock);
    unsigned bands = 1;
    while (bands < next.bands && next.cuts[bands-1] < rate * 0.45) bands++;
    if (!p->running || p->bands != bands) {
        memset(p, 0, sizeof(*p));
        p->trim = p->limiter = 1;
        for (unsigned i = 0; i < bands; i++) p->gain[i] = p->target[i] = 1;
    }
    p->revision = revision;
    p->running = next.enabled || p->running;
    if (!p->running) return;
    p->params = next;
    p->bands = bands;
    p->attack = coefficient(next.attack, 1, rate);
    p->release = coefficient(next.release, 1, rate);
    p->memory = coefficient(next.memory, blockFrames, rate);
    p->smooth = coefficient(next.smooth, 1, rate);
    p->fade = coefficient(15, 1, rate);
    p->limiterRelease = coefficient(next.limiterRelease, 1, rate);
    p->output = next.enabled ? pow(10, next.output / 20) : 1;
    p->ceiling = next.enabled ? pow(10, next.ceiling / 20) : 1;
    p->warmupBlocks = MAX(2u, (unsigned)(0.050 * rate / blockFrames));
    for (unsigned b = 0; b + 1 < bands; b++) {
        double w = 2 * M_PI * next.cuts[b] / rate, c = cos(w), a = sin(w) / M_SQRT2;
        double *k = p->lowpass[b];
        k[0] = k[2] = (1 - c) / (2 * (1 + a));
        k[1] = 2 * k[0];
        k[3] = -2 * c / (1 + a);
        k[4] = (1 - a) / (1 + a);
    }
}

static double splitLow(const double *k, double *z, double x) {
    // Cascaded Butterworth sections form the fourth-order Linkwitz–Riley lowpass.
    for (unsigned s = 0; s < 4; s += 2) {
        double y = k[0] * x + z[s];
        z[s] = k[1] * x - k[3] * y + z[s+1];
        z[s+1] = k[2] * x - k[4] * y;
        x = y;
    }
    return x;
}

static void updateTargets(MaianPunch *p) {
    bool warming = p->primedBlocks < p->warmupBlocks;
    if (warming) p->primedBlocks++;
    for (unsigned b = 0; b < p->bands; b++) {
        if (p->power[b] < 1e-25) p->power[b] = 0;
        double db = 10 * log10(p->power[b] + 1e-12);
        if (warming) {
            if (p->primedBlocks > p->warmupBlocks / 2) p->primeSum[b] += db;
            if (p->primedBlocks < p->warmupBlocks) continue;
            p->average[b] = p->primeSum[b] / (p->warmupBlocks - p->warmupBlocks / 2);
        }
        p->average[b] += p->memory * (db - p->average[b]);
        double rise = fmax(0, db - fmax(p->average[b], p->params.floor));
        p->meter[b] = p->params.enabled ? fmax(-p->params.maxBoost, fmin(p->params.maxBoost, p->params.amounts[b] * rise)) : 0;
        p->target[b] = pow(10, p->meter[b] / 20);
    }
}

void MaianPunchFrame(MaianPunch *p, double *frame, unsigned channels) {
    if (!p->running) return;
    double parts[punchBands][punchChannels];
    for (unsigned c = 0; c < channels; c++) {
        double rest = fabs(frame[c]) <= 8 ? frame[c] : 0;
        for (unsigned b = 0; b + 1 < p->bands; b++) {
            parts[b][c] = splitLow(p->lowpass[b], p->delay[b][c], rest);
            rest -= parts[b][c];
        }
        parts[p->bands-1][c] = rest;
    }
    for (unsigned b = 0; b < p->bands; b++) {
        double power = 0;
        for (unsigned c = 0; c < channels; c++) power += parts[b][c] * parts[b][c];
        power /= channels;
        p->power[b] += (power > p->power[b] ? p->attack : p->release) * (power - p->power[b]);
    }
    if (++p->blockPos == blockFrames) {
        p->blockPos = 0;
        updateTargets(p);
    }
    p->trim += p->fade * (p->output - p->trim);
    bool settled = fabs(p->trim - 1) < 1e-3;
    for (unsigned b = 0; b < p->bands; b++) {
        p->gain[b] += p->smooth * (p->target[b] - p->gain[b]);
        settled = settled && fabs(p->gain[b] - 1) < 1e-3;
    }
    double peak = 0;
    for (unsigned c = 0; c < channels; c++) {
        double y = 0;
        for (unsigned b = 0; b < p->bands; b++) y += parts[b][c] * p->gain[b];
        frame[c] = y * p->trim;
        peak = fmax(peak, fabs(frame[c]));
    }
    if (peak * p->limiter > p->ceiling) p->limiter = p->ceiling / peak;
    else p->limiter = fmin(peak > 0 ? p->ceiling / peak : 1, p->limiter + p->limiterRelease * (1 - p->limiter));
    for (unsigned c = 0; c < channels; c++) frame[c] *= p->limiter;
    if (!p->params.enabled && settled && p->limiter > 0.999) p->running = false;
}

static os_unfair_lock meterLock = OS_UNFAIR_LOCK_INIT;
static double meter[punchBands], limiterDb;
static unsigned meterCount;
static uint64_t meterAt;

void MaianPublishPunchMeter(const MaianPunch *p) {
    if (!os_unfair_lock_trylock(&meterLock)) return;
    meterCount = p->running && p->params.enabled ? p->bands : 0;
    memcpy(meter, p->meter, meterCount * sizeof(double));
    limiterDb = 20 * log10(fmax(1e-6, p->limiter));
    meterAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_unlock(&meterLock);
}

NSDictionary *MaianPunchMeter(void) {
    double snapshot[punchBands];
    os_unfair_lock_lock(&meterLock);
    unsigned count = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - meterAt < 300000000 ? meterCount : 0;
    memcpy(snapshot, meter, count * sizeof(double));
    double reduction = count ? limiterDb : 0;
    os_unfair_lock_unlock(&meterLock);
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:count];
    for (unsigned b = 0; b < count; b++) [values addObject:@(snapshot[b])];
    return @{@"bands": values, @"limiter": @(reduction), @"active": @(count > 0)};
}
