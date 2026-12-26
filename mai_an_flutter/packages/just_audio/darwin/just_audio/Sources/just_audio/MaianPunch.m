#import "MaianPunch.h"
#import <os/lock.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// The JVM never fuses a multiply and an add; neither does this file, so it
// rounds as PunchProcessor.kt does.
#pragma clang fp contract(off)

// PunchProcessor's constants (see there for what each one is for).
enum { BLOCK = 32 };
static const float LOOK_MS = 20.f, FADE_MS = 15.f, PRIME_MS = 50.f;
static const float HEAD_FALL_MS = 300.f, HEAD_KEEP_MS = 20000.f;
static const float EASE_FROM_DB = 1.f, EASE_RAMP_DB = 10.f, METER_MS = 5.f;
static const double TINY = 1e-25;
/** The longest stretch one meter reading covers. */
static const double MAX_WINDOW_MS = 500;

static inline float maxf(float a, float b) { return a >= b ? a : b; }
static inline float minf(float a, float b) { return a <= b ? a : b; }
static inline float clampf(float v, float lo, float hi) { return v < lo ? lo : v > hi ? hi : v; }
static inline float toDb(float x) { return 20.f * (float)log10((double)maxf(x, 1e-6f)); }
static inline float toLin(float db) { return (float)pow(10.0, (double)(db / 20.f)); }

// ── Settings ─────────────────────────────────────────────────────────────

PunchParams MaianPunchDefaults(void) {
    return (PunchParams){
        .enabled = false,
        .cutCount = 3,
        .crossoversHz = {120.f, 500.f, 3000.f},
        .amounts = {0.6f, 0.3f, 0.1f, 0.f},
        .attackMs = 5.f, .releaseMs = 60.f, .memoryMs = 400.f, .maxBoostDb = 8.f,
        .floorDb = -50.f, .smoothMs = 3.f, .outputDb = -1.f, .ceilingDb = -0.3f,
        .limiterReleaseMs = 80.f, .headroomDb = 3.f, .ease = 1.f,
    };
}

static float number(NSDictionary *m, NSString *key, float def, float lo, float hi) {
    id n = m[key];
    if (![n isKindOfClass:NSNumber.class]) return def;
    float v = [n floatValue];
    return isfinite(v) ? clampf(v, lo, hi) : def;
}

static int floatsOf(id list, float *out, int max) {
    if (![list isKindOfClass:NSArray.class]) return -1;
    int n = 0;
    for (id v in (NSArray *)list) {
        if (n == max) break;
        out[n++] = [v isKindOfClass:NSNumber.class] ? [v floatValue] : NAN;
    }
    return n;
}

static int ascending(const void *a, const void *b) {
    float x = *(const float *)a, y = *(const float *)b;
    return x < y ? -1 : x > y;
}

PunchParams MaianPunchParams(NSDictionary *m) {
    PunchParams d = MaianPunchDefaults(), p = d;
    if (![m isKindOfClass:NSDictionary.class]) m = @{};
    // Edges: finite, sorted, 20 Hz–20 kHz, at least 5 % apart, at most seven.
    float raw[64], cross[punchMaxBands - 1];
    int n = floatsOf(m[@"crossoversHz"], raw, 64);
    if (n < 0) {
        n = (int)d.cutCount;
        memcpy(raw, d.crossoversHz, sizeof(float) * n);
    }
    int finite = 0;
    for (int i = 0; i < n; i++) if (isfinite(raw[i])) raw[finite++] = raw[i];
    qsort(raw, finite, sizeof(float), ascending);
    int cuts = 0;
    for (int i = 0; i < finite; i++) {
        float c = raw[i];
        if (c < 20.f || c > 20000.f || (cuts && c < cross[cuts - 1] * 1.05f)) continue;
        if (cuts < punchMaxBands - 1) cross[cuts++] = c;
    }
    float am[64];
    int na = floatsOf(m[@"amounts"], am, 64);
    if (na < 0) {
        na = (int)d.cutCount + 1;
        memcpy(am, d.amounts, sizeof(float) * na);
    }
    p.enabled = [m[@"enabled"] isEqual:@YES];
    p.cutCount = (unsigned)cuts;
    memcpy(p.crossoversHz, cross, sizeof(float) * cuts);
    for (int b = 0; b <= cuts; b++) {
        float a = b < na ? am[b] : 0.f;
        p.amounts[b] = isfinite(a) ? clampf(a, -4.f, 4.f) : 0.f;
    }
    p.attackMs = number(m, @"attackMs", d.attackMs, 0.05f, 1000.f);
    p.releaseMs = number(m, @"releaseMs", d.releaseMs, 1.f, 5000.f);
    p.memoryMs = number(m, @"memoryMs", d.memoryMs, 10.f, 60000.f);
    p.maxBoostDb = number(m, @"maxBoostDb", d.maxBoostDb, 0.f, 24.f);
    p.floorDb = number(m, @"floorDb", d.floorDb, -120.f, 0.f);
    p.smoothMs = number(m, @"smoothMs", d.smoothMs, 0.1f, 1000.f);
    p.outputDb = number(m, @"outputDb", d.outputDb, -24.f, 12.f);
    p.ceilingDb = number(m, @"ceilingDb", d.ceilingDb, -24.f, 0.f);
    p.limiterReleaseMs = number(m, @"limiterReleaseMs", d.limiterReleaseMs, 1.f, 5000.f);
    p.headroomDb = number(m, @"headroomDb", d.headroomDb, 0.f, 12.f);
    p.ease = number(m, @"ease", d.ease, 0.f, 1.f);
    return p;
}

static os_unfair_lock controlLock = OS_UNFAIR_LOCK_INIT;
static PunchParams controls = {.enabled = false};
static unsigned controlRevision = 1;

BOOL MaianSetPunch(NSDictionary *m) {
    if (![m isKindOfClass:NSDictionary.class]) return NO;
    PunchParams next = MaianPunchParams(m);
    os_unfair_lock_lock(&controlLock);
    controls = next;
    controlRevision++;
    os_unfair_lock_unlock(&controlLock);
    return YES;
}

static bool punchOn(void) {
    os_unfair_lock_lock(&controlLock);
    bool on = controls.enabled;
    os_unfair_lock_unlock(&controlLock);
    return on;
}

// ── Meter ────────────────────────────────────────────────────────────────
// The last two seconds or more of what Punch did, keyed by who did it and the
// moment of the song's timeline at which it is heard. The tap runs about half
// a second ahead of the speaker; the reader asks for the moment being heard.
//
// Songs that follow on share a tap. Once the next one is queued AVFoundation
// tells the time of the song before it from the next one's start, so below
// zero (as measured by tool/apple_audio/test_queue.sh, not documented): a
// moment is looked for both ways. Where the sound starts over, a reading of
// no bands is left: nothing before it can still be heard.

enum { KEPT = 512, B = punchMaxBands, WIDTH = 3 * B + 2 };
static os_unfair_lock meterLock = OS_UNFAIR_LOCK_INIT;
static int64_t meterTimes[KEPT];
static unsigned meterSources[KEPT];
static int meterCounts[KEPT];
static float meterValues[KEPT * WIDTH];
static int meterCount;
/** Asked for from the audio thread, done by whoever next holds the lock. */
static _Atomic unsigned clearsAsked;
static unsigned clearsDone;

static void meterClear(void) { atomic_fetch_add_explicit(&clearsAsked, 1, memory_order_relaxed); }

/** With meterLock held. */
static void meterCatchUp(void) {
    unsigned asked = atomic_load_explicit(&clearsAsked, memory_order_relaxed);
    if (asked == clearsDone) return;
    clearsDone = asked;
    meterCount = 0;
}

// Audio thread: a reading is dropped rather than waited for.
static bool meterAdd(unsigned source, int64_t timeUs, int bands, const float *gains,
                     const float *levels, const float *averages, float limiterDb, float headroomDb) {
    if (!os_unfair_lock_trylock(&meterLock)) return false;
    meterCatchUp();
    int i = meterCount++ % KEPT;
    if (meterCount == 2 * KEPT) meterCount = KEPT; // never overflows
    meterTimes[i] = timeUs;
    meterSources[i] = source;
    meterCounts[i] = bands;
    int o = i * WIDTH;
    for (int b = 0; b < bands; b++) {
        meterValues[o + b] = gains[b];
        meterValues[o + B + b] = levels[b];
        meterValues[o + 2 * B + b] = averages[b];
    }
    meterValues[o + 3 * B] = limiterDb;
    meterValues[o + 3 * B + 1] = headroomDb;
    os_unfair_lock_unlock(&meterLock);
    return true;
}

static NSDictionary *inactive(void) {
    return @{@"bands": @[], @"levels": @[], @"averages": @[], @"limiter": @0.0, @"headroom": @0.0, @"active": @NO};
}

NSDictionary *MaianPunchMeter(double windowMs, unsigned source, double heardSeconds, double songSeconds) {
    if (!source || !isfinite(heardSeconds) || !punchOn()) return inactive();
    if (!isfinite(windowMs)) windowMs = 60;
    int64_t windowUs = (int64_t)(fmin(MAX_WINDOW_MS, fmax(5, windowMs)) * 1000);
    float gains[B], levels[B], averages[B];
    float limiter = 0, headroom = 0;
    int bands = 0, last = -1;
    os_unfair_lock_lock(&meterLock);
    meterCatchUp();
    if (meterCount > 0) {
        int64_t now = (int64_t)llround(heardSeconds * 1e6);
        int64_t toNext = isfinite(songSeconds) ? now - (int64_t)llround(songSeconds * 1e6) : now;
        int oldest = meterCount > KEPT ? meterCount - KEPT : 0;
        for (int n = meterCount - 1; n >= oldest; n--) {
            int i = n % KEPT;
            if (meterSources[i] != source) continue;
            if (!meterCounts[i]) break; // the sound started over
            int64_t t = meterTimes[i];
            if (!(t <= now && t > now - windowUs) && !(t <= toNext && t > toNext - windowUs)) {
                if (last >= 0) break;
                continue;
            }
            if (last >= 0 && meterCounts[i] != meterCounts[last]) break;
            if (last < 0) {
                last = i;
                bands = meterCounts[i];
                for (int b = 0; b < bands; b++) gains[b] = 0;
            }
            for (int b = 0; b < bands; b++) {
                float v = meterValues[i * WIDTH + b];
                if (fabsf(v) > fabsf(gains[b])) gains[b] = v;
            }
            limiter = minf(limiter, meterValues[i * WIDTH + 3 * B]);
        }
        if (last >= 0) {
            int o = last * WIDTH;
            for (int b = 0; b < bands; b++) {
                levels[b] = meterValues[o + B + b];
                averages[b] = meterValues[o + 2 * B + b];
            }
            headroom = meterValues[o + 3 * B + 1];
        }
    }
    os_unfair_lock_unlock(&meterLock);
    if (last < 0) return inactive();
    NSMutableArray *g = [NSMutableArray arrayWithCapacity:bands];
    NSMutableArray *l = [NSMutableArray arrayWithCapacity:bands];
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:bands];
    for (int b = 0; b < bands; b++) {
        [g addObject:@((double)gains[b])];
        [l addObject:@((double)levels[b])];
        [a addObject:@((double)averages[b])];
    }
    return @{@"bands": g, @"levels": l, @"averages": a, @"limiter": @((double)limiter),
             @"headroom": @((double)headroom), @"active": @YES};
}

// ── Processor ────────────────────────────────────────────────────────────

static int lookFor(double rate) {
    int look = (int)floorf(LOOK_MS / 1000.f * (float)rate + 0.5f);
    return look < 1 ? 1 : look;
}

bool MaianPunchPrepare(MaianPunch *p, double rate, unsigned channels) {
    if (p->dry && p->rate == rate && p->channels == channels) {
        MaianPunchStart(p);
        return true;
    }
    MaianPunchFree(p);
    if (!(rate > 0) || channels == 0 || channels > punchMaxChannels) return false;
    int look = lookFor(rate);
    p->dry = calloc((size_t)look * channels, sizeof(float));
    p->wet = calloc((size_t)look * channels * punchMaxBands, sizeof(float));
    if (!p->dry || !p->wet) {
        MaianPunchFree(p);
        return false;
    }
    p->look = look;
    p->rate = rate;
    p->channels = channels;
    p->head = 1.f;
    return true;
}

void MaianPunchFree(MaianPunch *p) {
    unsigned source = p->source;
    free(p->dry);
    free(p->wet);
    memset(p, 0, sizeof(*p));
    p->source = source;
}

void MaianPunchStart(MaianPunch *p) {
    p->built = false;
    p->held = 0;
    p->at = 0;
    p->meterStart = true;
}

void MaianPunchRefresh(MaianPunch *p) {
    if (!os_unfair_lock_trylock(&controlLock)) return;
    if (p->revision != controlRevision) {
        p->params = controls;
        p->revision = controlRevision;
    }
    os_unfair_lock_unlock(&controlLock);
}

static void setCut(MaianPunch *p, int k) {
    double w0 = 2.0 * M_PI * (double)p->cutNow[k] / p->rate;
    double alpha = sin(w0) / (2.0 * 0.7071067811865476);
    double cw = cos(w0);
    double a0 = 1.0 + alpha;
    double *c = p->coef + k * 5;
    c[0] = (1.0 - cw) / 2.0 / a0;
    c[1] = (1.0 - cw) / a0;
    c[2] = (1.0 - cw) / 2.0 / a0;
    c[3] = -2.0 * cw / a0;
    c[4] = (1.0 - alpha) / a0;
}

/** Levels, filters and gains from scratch, at unity. */
static void fresh(MaianPunch *p) {
    int nb = p->bands;
    memset(p->state, 0, sizeof(double) * p->perChannel * p->channels);
    for (int b = 0; b < nb; b++) {
        p->fastPow[b] = p->slowDb[b] = p->fastDb[b] = p->primeSum[b] = p->meter[b] = 0.f;
        p->gain[b] = p->target[b] = 1.f;
    }
    p->primed = false;
    p->primeBlocks = 0;
    p->limGain = 1.f;
    p->limMin = 1.f;
    p->outCur = 1.f;
    p->mix = 0.f;
    p->over = 0.f;
    p->blockPos = 0;
    p->meterFrames = 0;
    for (int k = 0; k < p->cutCount; k++) {
        p->cutNow[k] = p->cuts[k];
        setCut(p, k);
    }
}

static float coeff(double rate, float ms, int per, float minMs) {
    float t = isfinite(ms) ? maxf(ms, minMs) : minMs;
    return (float)(1.0 - exp(-(double)per / ((double)t / 1000.0 * rate)));
}

static void build(MaianPunch *p) {
    const PunchParams *q = &p->params;
    float nyq = (float)p->rate / 2.f;
    int cuts = 0;
    float next[punchMaxBands - 1];
    for (unsigned k = 0; k < q->cutCount && cuts < punchMaxBands - 1; k++) {
        float c = q->crossoversHz[k];
        if (isfinite(c) && c > 10.f && c < nyq * 0.9f) next[cuts++] = c;
    }
    memcpy(p->cuts, next, sizeof(float) * cuts);
    p->cutCount = cuts;
    int nb = cuts + 1, nc = (int)p->channels;
    // Changed settings keep the running levels; a new layout, a seek or
    // switching on start them over.
    if (nb != p->bands || !p->built) {
        p->bands = nb;
        p->perChannel = cuts * 4 + cuts * (cuts + 1);
        memset(p->split, 0, sizeof(p->split));
        // Switched on or a new layout mid-song: the frames held back were
        // not split this way. They stay, whole, in the lowest band.
        p->unsplit = p->held;
        p->unsplitPlain = !p->built;
        int look = p->look;
        memset(p->wet, 0, sizeof(float) * look * nc * nb);
        for (int n = 1; n <= p->held; n++) {
            int i = (p->at - n + look) % look;
            for (int ch = 0; ch < nc; ch++) {
                float *v = p->dry + i * nc + ch;
                if (!(*v >= -8.f && *v <= 8.f)) *v = 0.f; // came in while off
                p->wet[i * nc * nb + ch] = *v;
            }
        }
        fresh(p);
    }
    double rate = p->rate;
    p->aAttack = coeff(rate, q->attackMs, 1, 0.05f);
    p->aRelease = coeff(rate, q->releaseMs, 1, 0.05f);
    p->aMemory = coeff(rate, q->memoryMs, BLOCK, 1.f);
    p->aSmooth = coeff(rate, q->smoothMs, 1, 0.05f);
    p->aFade = coeff(rate, FADE_MS, 1, 1.f);
    p->aFadeBlock = coeff(rate, FADE_MS, BLOCK, 1.f);
    p->aLimRelease = coeff(rate, q->limiterReleaseMs, 1, 0.05f);
    p->aHead = coeff(rate, HEAD_FALL_MS, BLOCK, 1.f);
    p->aKeep = coeff(rate, HEAD_KEEP_MS, BLOCK, 1.f);
    float o = toLin(q->outputDb);
    p->outLin = !q->enabled ? 1.f : isfinite(o) ? clampf(o, 0.f, 16.f) : 1.f;
    // Off, full scale is the ceiling: a loud song settles into bypass too.
    float c = toLin(q->ceilingDb);
    p->ceiling = q->enabled && isfinite(c) && c > 0.01f ? minf(1.f, c) : 1.f;
    p->builtRevision = p->revision;
    p->built = true;
}

/** One sample of channel [ch] into its bands (split[b * nc + ch]): at each
 *  split a Linkwitz-Riley lowpass, and above it what is left of the allpass
 *  its two halves add up to. The bands below go through that allpass too,
 *  so all bands stay in step: boosting one never cancels its neighbour. */
static void splitFrame(MaianPunch *p, int ch, double x) {
    int nc = (int)p->channels, n = p->bands - 1;
    double *st = p->state, *split = p->split;
    int s = ch * p->perChannel;
    double rest = x;
    for (int k = 0; k < n; k++) {
        const double *c = p->coef + k * 5;
        double b0 = c[0], b1 = c[1], b2 = c[2], a1 = c[3], a2 = c[4];
        double y1 = b0 * rest + st[s];
        st[s] = b1 * rest - a1 * y1 + st[s + 1];
        st[s + 1] = b2 * rest - a2 * y1;
        double low = b0 * y1 + st[s + 2];
        st[s + 2] = b1 * y1 - a1 * low + st[s + 3];
        st[s + 3] = b2 * y1 - a2 * low;
        s += 4;
        for (int b = 0; b <= k; b++) {
            double u = b == k ? rest : split[b * nc + ch];
            double y = a2 * u + st[s];
            st[s] = a1 * u - a1 * y + st[s + 1];
            st[s + 1] = u - a2 * y;
            s += 2;
            if (b == k) rest = y - low;
            else split[b * nc + ch] = y;
        }
        split[k * nc + ch] = low;
    }
    split[n * nc + ch] = rest;
}

/** The splits move to where they were dragged over a few blocks, so the
 *  filters never jump. */
static void glideCuts(MaianPunch *p) {
    for (int k = 0; k < p->cutCount; k++) {
        if (p->cutNow[k] == p->cuts[k]) continue;
        float r = p->cuts[k] / p->cutNow[k];
        p->cutNow[k] = fabsf(r - 1.f) < 1e-3f ? p->cuts[k] : p->cutNow[k] * (float)pow((double)r, (double)0.05f);
        setCut(p, k);
    }
}

static void updateTargets(MaianPunch *p, bool fadingOut) {
    const PunchParams *q = &p->params;
    int nb = p->bands;
    // How far the peaks pass the ceiling, held for a long while: the output
    // is lowered by that much (up to headroomDb) so the limiter doesn't
    // have to take the boost back at every hit.
    float past = toDb(p->over / p->ceiling);
    p->over = 0.f;
    p->need = fadingOut ? 0.f : minf(q->headroomDb, maxf(past, p->need * (1.f - p->aKeep)));
    p->headDb += (fadingOut ? p->aFadeBlock : p->aHead) * (-p->need - p->headDb);
    p->head = toLin(p->headDb);
    glideCuts(p);
    for (int b = 0; b < nb; b++) {
        if (!isfinite(p->fastPow[b])) {
            // Can't happen with clean input; if it does, start over rather
            // than stay broken.
            fresh(p);
            return;
        }
        if (p->fastPow[b] < TINY) p->fastPow[b] = 0.f;
        p->fastDb[b] = 10.f * (float)log10((double)(p->fastPow[b] + 1e-12f));
    }
    if (!p->primed) {
        // Gains stay at unity while the detector settles; the average starts
        // at what it then reads.
        int need = (int)(PRIME_MS / 1000.f * (float)p->rate / (float)BLOCK);
        if (need < 2) need = 2;
        p->primeBlocks++;
        if (p->primeBlocks > need / 2) for (int b = 0; b < nb; b++) p->primeSum[b] += p->fastDb[b];
        if (p->primeBlocks < need) return;
        for (int b = 0; b < nb; b++) p->slowDb[b] = p->primeSum[b] / (float)(need - need / 2);
        p->primed = true;
    }
    float cap = maxf(0.f, q->maxBoostDb);
    for (int b = 0; b < nb; b++) {
        p->slowDb[b] += p->aMemory * (p->fastDb[b] - p->slowDb[b]);
        float amount = (unsigned)b <= q->cutCount ? q->amounts[b] : 0.f;
        float db = amount * maxf(0.f, p->fastDb[b] - maxf(p->slowDb[b], q->floorDb));
        float under = p->fastDb[b] - p->slowDb[b] + EASE_FROM_DB;
        if (amount > 0.f && under < 0.f) {
            float heard = clampf((p->slowDb[b] - q->floorDb) / EASE_RAMP_DB, 0.f, 1.f);
            db = maxf(-cap / 2.f, amount * q->ease * heard * under);
        }
        db = fadingOut ? 0.f : clampf(db, -cap, cap);
        p->target[b] = toLin(db);
        if (fabsf(db) > fabsf(p->meter[b])) p->meter[b] = db;
    }
    int n = p->perChannel * (int)p->channels;
    for (int i = 0; i < n; i++) if (fabs(p->state[i]) < TINY) p->state[i] = 0.0;
}

/** The frame in dryNow/bandsNow with the gains as they are now, into out. */
static void give(MaianPunch *p, float *out, bool fadingOut) {
    int nc = (int)p->channels, nb = p->bands;
    p->outCur += p->aFade * (p->outLin - p->outCur);
    // Not before the look-ahead gives split sound: whole and split are out
    // of phase, and changing over in one step would be heard.
    if (p->unsplit > 0) p->unsplit--;
    else p->mix += p->aFade * ((fadingOut ? 0.f : 1.f) - p->mix);
    if (!fadingOut && p->mix > 0.9999f) p->mix = 1.f;
    float peak = 0.f;
    for (int ch = 0; ch < nc; ch++) {
        float y = 0.f;
        for (int b = 0; b < nb; b++) y += p->gain[b] * p->bandsNow[b * nc + ch];
        y = (p->mix * y + (1.f - p->mix) * p->dryNow[ch]) * p->outCur;
        p->frame[ch] = y;
        peak = maxf(peak, fabsf(y));
    }
    p->over = maxf(p->over, peak);
    peak *= p->head;
    // Peak limiter: instant attack, smooth release.
    if (peak * p->limGain <= p->ceiling) {
        p->limGain += p->aLimRelease * (1.f - p->limGain);
        // Float steps this small stall short of 1: land there.
        if (p->limGain > 0.99995f) p->limGain = 1.f;
    }
    if (peak * p->limGain > p->ceiling) p->limGain = p->ceiling / peak;
    p->limMin = minf(p->limMin, p->limGain);
    float g = p->limGain * p->head;
    for (int ch = 0; ch < nc; ch++) out[ch] = p->frame[ch] * g;
}

/** Within 0.01 dB of the song as it is: the step into bypass is inaudible. */
static bool settled(const MaianPunch *p) {
    return p->mix < 1e-3f && fabsf(p->outCur - 1.f) < 1e-3f && p->limGain > 0.999f && p->head > 0.999f;
}

/** Off and faded out: the frames go through the look-ahead unchanged. */
static void delayOnly(MaianPunch *p, float *audio, int frames) {
    int nc = (int)p->channels, look = p->look;
    p->need = p->headDb = 0.f;
    p->head = 1.f;
    for (int f = 0; f < frames; f++) {
        float *x = audio + f * nc;
        float *slot = p->dry + p->at * nc;
        bool full = p->held == look;
        for (int ch = 0; ch < nc; ch++) {
            float in = x[ch];
            x[ch] = full ? slot[ch] : 0.f;
            slot[ch] = in;
        }
        if (++p->at == look) p->at = 0;
        if (!full) p->held++;
    }
}

void MaianPunchProcess(MaianPunch *p, float *audio, int frames, int64_t startFrame) {
    if (frames <= 0 || !p->channels) return;
    if (p->meterStart) p->meterStart = !meterAdd(p->source, 0, 0, NULL, NULL, NULL, 0.f, 0.f);
    const PunchParams *q = &p->params;
    if (!q->enabled && !p->built) {
        delayOnly(p, audio, frames);
        return;
    }
    if (!p->built || p->builtRevision != p->revision) build(p);
    // Switched off while running: gains glide back to unity first.
    bool fadingOut = !q->enabled;
    int nb = p->bands, nc = (int)p->channels, look = p->look;
    float meterEvery = METER_MS / 1000.f * (float)p->rate;
    for (int f = 0; f < frames; f++) {
        float *x = audio + f * nc;
        bool full = p->held == look;
        int at = p->at;
        if (full) {
            // The oldest frame leaves its slot to the one coming in.
            memcpy(p->dryNow, p->dry + at * nc, sizeof(float) * nc);
            memcpy(p->bandsNow, p->wet + at * nc * nb, sizeof(float) * nc * nb);
        }
        for (int ch = 0; ch < nc; ch++) {
            float v = x[ch];
            // NaN, infinities and absurd values from a broken decoder would
            // poison the filters for good.
            if (!(v >= -8.f && v <= 8.f)) v = 0.f;
            p->dry[at * nc + ch] = v;
            splitFrame(p, ch, (double)v);
        }
        // Short-term power per band (channels linked).
        for (int b = 0; b < nb; b++) {
            float pw = 0.f;
            for (int ch = 0; ch < nc; ch++) {
                float s = (float)p->split[b * nc + ch];
                p->wet[(at * nb + b) * nc + ch] = s;
                pw += s * s;
            }
            pw /= (float)nc;
            float a = pw > p->fastPow[b] ? p->aAttack : p->aRelease;
            p->fastPow[b] += a * (pw - p->fastPow[b]);
        }
        if (++p->at == look) p->at = 0;
        if (!full) p->held++;
        if (++p->blockPos >= BLOCK) {
            p->blockPos = 0;
            updateTargets(p, fadingOut);
            p->meterFrames += BLOCK;
            if (p->primed && (float)p->meterFrames >= meterEvery) {
                p->meterFrames = 0;
                if (startFrame != INT64_MIN && !p->meterStart) {
                    // The moment of the song's timeline this frame is heard at.
                    int64_t us = (int64_t)((double)(startFrame + f) * 1e6 / p->rate);
                    meterAdd(p->source, us, nb, p->meter, p->fastDb, p->slowDb, toDb(p->limMin), p->headDb);
                }
                for (int b = 0; b < nb; b++) p->meter[b] = 0.f;
                p->limMin = 1.f;
            }
        }
        for (int b = 0; b < nb; b++) p->gain[b] += p->aSmooth * (p->target[b] - p->gain[b]);
        if (!full) {
            memset(x, 0, sizeof(float) * nc); // the look-ahead fills
        } else if (p->unsplit > 0 && p->unsplitPlain) {
            p->unsplit--;
            memcpy(x, p->dryNow, sizeof(float) * nc);
        } else {
            give(p, x, fadingOut);
        }
    }
    if (fadingOut && settled(p)) {
        // Back at unity: from the next buffer on, a plain delay.
        p->built = false;
        meterClear();
    }
}
