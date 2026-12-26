#import "MaianEqualizer.h"
#import "MaianPunch.h"
#import <MediaToolbox/MediaToolbox.h>
#import <objc/runtime.h>
#import <os/lock.h>
#include <math.h>
#include <stdatomic.h>

enum { bands = 10, maxChannels = punchMaxChannels, maxRates = 16 };
static const double centres[bands] = {31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};

typedef struct {
    double b0, b1, b2, a1, a2;
} Biquad;

/** What the ten gains (and the boost) come to at one sample rate. */
typedef struct {
    bool flat; // nothing to do: the song passes as it is
    double gain;
    unsigned count;
    Biquad filters[bands];
} Design;

// ── The filters ──────────────────────────────────────────────────────────
// The Companion's (EQ_FILTERS and filterGains in ui/sound_graph.dart):
// shelves at the ends, bells between. Their gains are corrected until the
// ten together play the drawn curve at every band. Plain bells add up:
// every band at +6 would play near +9.

static double filterHz(unsigned k) {
    return k == 0 ? centres[0] * M_SQRT2 : k == bands - 1 ? centres[k] / M_SQRT2 : centres[k];
}

static Biquad filterFor(unsigned k, double db, double rate) {
    double A = pow(10, db / 40), w = 2 * M_PI * fmin(filterHz(k), rate * .49) / rate;
    double c = cos(w), s = sin(w), b0, b1, b2, a0, a1, a2;
    if (k > 0 && k < bands - 1) {
        double q = s / (2 * 1.41);
        b0 = 1 + q * A; b1 = a1 = -2 * c; b2 = 1 - q * A;
        a0 = 1 + q / A; a2 = 1 - q / A;
    } else {
        double q = s * M_SQRT2 * sqrt(A), d = k == 0 ? 1 : -1;
        b0 = A * (A + 1 - d * (A - 1) * c + q);
        b1 = d * 2 * A * (A - 1 - d * (A + 1) * c);
        b2 = A * (A + 1 - d * (A - 1) * c - q);
        a0 = A + 1 + d * (A - 1) * c + q;
        a1 = -d * 2 * (A - 1 + d * (A + 1) * c);
        a2 = A + 1 + d * (A - 1) * c - q;
    }
    return (Biquad){b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0};
}

static double filterDb(const Biquad *f, double hz, double rate) {
    double w = 2 * M_PI * fmin(hz, rate * .49) / rate;
    double c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);
    double nr = f->b0 + f->b1 * c1 + f->b2 * c2, ni = f->b1 * s1 + f->b2 * s2;
    double dr = 1 + f->a1 * c1 + f->a2 * c2, di = f->a1 * s1 + f->a2 * s2;
    return 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di));
}

/** Not on the audio thread (some thousand trigonometric calls). */
static Design designFor(const double *want, double boost, double rate) {
    Design d = {.flat = boost == 0, .gain = pow(10, boost / 20)};
    bool level = true;
    for (unsigned i = 0; i < bands; i++) {
        // Gains too small to hear count as none, as on Android.
        d.flat = d.flat && fabs(want[i]) < 0.05;
        level = level && want[i] == want[0];
    }
    if (d.flat) return d;
    if (level) { // Compare, for one: the same everywhere is a volume.
        d.gain *= pow(10, want[0] / 20);
        return d;
    }
    double g[bands];
    memcpy(g, want, sizeof(g));
    for (unsigned pass = 0; pass < 12; pass++) {
        for (unsigned k = 0; k < bands; k++) d.filters[k] = filterFor(k, g[k], rate);
        double off[bands];
        for (unsigned i = 0; i < bands; i++) {
            off[i] = want[i];
            for (unsigned k = 0; k < bands; k++) off[i] -= filterDb(&d.filters[k], centres[i], rate);
        }
        for (unsigned i = 0; i < bands; i++) g[i] = fmax(-24, fmin(24, g[i] + off[i]));
    }
    // Bands past what this rate can carry have nothing to shape.
    for (unsigned k = 0; k < bands; k++) if (filterHz(k) < rate * .49) d.filters[d.count++] = filterFor(k, g[k], rate);
    return d;
}

// ── Settings ─────────────────────────────────────────────────────────────

static os_unfair_lock settingsLock = OS_UNFAIR_LOCK_INIT;
static double settings[bands];
static double boostDb;
static unsigned revision = 1;
/** The current settings worked out for every rate a tap has asked for. */
static struct { double rate; unsigned revision; Design design; } designs[maxRates];
static unsigned rateCount;

/** Works out what is missing, without holding the lock meanwhile. */
static void updateDesigns(void) {
    for (;;) {
        double want[bands], rate = 0;
        os_unfair_lock_lock(&settingsLock);
        unsigned now = revision, i = 0;
        while (i < rateCount && designs[i].revision == now) i++;
        if (i < rateCount) rate = designs[i].rate;
        memcpy(want, settings, sizeof(want));
        double boost = boostDb;
        os_unfair_lock_unlock(&settingsLock);
        if (rate == 0) return;
        Design next = designFor(want, boost, rate);
        os_unfair_lock_lock(&settingsLock);
        if (revision == now && designs[i].rate == rate) {
            designs[i].design = next;
            designs[i].revision = now;
        }
        os_unfair_lock_unlock(&settingsLock);
    }
}

static void addRate(double rate) {
    static unsigned oldest;
    os_unfair_lock_lock(&settingsLock);
    unsigned i = 0;
    while (i < rateCount && designs[i].rate != rate) i++;
    if (i == rateCount) {
        if (rateCount < maxRates) rateCount++;
        else i = oldest++ % maxRates;
        designs[i].rate = rate;
        designs[i].revision = 0;
    }
    os_unfair_lock_unlock(&settingsLock);
    updateDesigns();
}

// ── The tap ──────────────────────────────────────────────────────────────

/** One set of filters with its history for each channel. */
typedef struct {
    Design design;
    double delay[maxChannels][bands][2];
} Bank;

typedef struct {
    /** Audio queues that hold this tap ready. */
    atomic_int queues;
    double rate;
    unsigned channels, revision;
    MaianPunch punch;
    bool floatPCM, supported;
    // The EQ plays banks[0]; while fade counts down, banks[1] comes in.
    Bank banks[2];
    unsigned fade, fadeFrames;
    // After the EQ: the limiter's gain, and how fast it comes back.
    double limiter, limiterRelease;
    float *scratch;
    unsigned scratchFrames;
} EqualizerState;

/** New settings fade in, so moving a band is never heard as a click. One
 *  change at a time: the next is taken once this one is in. */
static void refresh(EqualizerState *state) {
    // The render thread never waits for a slider update.
    if (state->fade || !os_unfair_lock_trylock(&settingsLock)) return;
    if (state->revision != revision) {
        for (unsigned i = 0; i < rateCount; i++) {
            if (designs[i].rate != state->rate || designs[i].revision != revision) continue;
            // Filters that carry on keep their history.
            if (state->banks[0].design.count == designs[i].design.count) state->banks[1] = state->banks[0];
            else memset(&state->banks[1], 0, sizeof(Bank));
            state->banks[1].design = designs[i].design;
            state->revision = revision;
            state->fade = state->fadeFrames;
        }
    }
    os_unfair_lock_unlock(&settingsLock);
}

static double play(Bank *bank, unsigned channel, double x) {
    for (unsigned k = 0; k < bank->design.count; k++) {
        const Biquad *f = &bank->design.filters[k];
        double *z = bank->delay[channel][k];
        double y = f->b0 * x + z[0];
        z[0] = f->b1 * x - f->a1 * y + z[1];
        z[1] = f->b2 * x - f->a2 * y;
        x = y;
    }
    return x * bank->design.gain;
}

/** The EQ, then a limiter at full scale that only catches what the EQ's
 *  boosts push over it (Android's: 60 ms to come back). Flat, nothing. */
static void equalize(EqualizerState *state, float *audio, unsigned frames) {
    unsigned channels = state->channels;
    for (unsigned i = 0; i < frames; i++, audio += channels) {
        if (!state->fade && state->banks[0].design.flat && state->limiter == 1) return;
        double frame[maxChannels], peak = 0;
        double in = state->fade ? 1 - (double)state->fade / state->fadeFrames : 0;
        for (unsigned c = 0; c < channels; c++) {
            double x = isfinite(audio[c]) ? audio[c] : 0;
            double y = play(&state->banks[0], c, x);
            if (state->fade) y += in * (play(&state->banks[1], c, x) - y);
            frame[c] = y;
            peak = fmax(peak, fabs(y));
        }
        if (state->fade && --state->fade == 0) state->banks[0] = state->banks[1];
        state->limiter += state->limiterRelease * (1 - state->limiter);
        if (state->limiter > 0.99995) state->limiter = 1;
        if (peak * state->limiter > 1) state->limiter = 1 / peak;
        for (unsigned c = 0; c < channels; c++) audio[c] = (float)(frame[c] * state->limiter);
    }
}

static void initTap(MTAudioProcessingTapRef tap, void *client, void **out) {
    EqualizerState *state = calloc(1, sizeof(EqualizerState));
    static atomic_uint made;
    if (state) state->punch.source = atomic_fetch_add(&made, 1) + 1;
    *out = state;
}

static void finalizeTap(MTAudioProcessingTapRef tap) {
    EqualizerState *state = MTAudioProcessingTapGetStorage(tap);
    if (!state) return;
    MaianPunchFree(&state->punch);
    free(state->scratch);
    free(state);
}

/** A seek, a resume or a song that doesn't follow on from the last: no
 *  history, and the settings as they are now, without a fade. */
static void startStream(EqualizerState *state) {
    MaianPunchStart(&state->punch);
    memset(state->banks, 0, sizeof(state->banks));
    state->banks[0].design = (Design){.flat = true, .gain = 1};
    state->limiter = 1;
    state->fade = 0;
    state->revision = 0;
    refresh(state);
    if (state->fade) {
        state->banks[0] = state->banks[1];
        state->fade = 0;
    }
}

static bool configure(EqualizerState *state, unsigned maxFrames, double rate, unsigned channels) {
    if (!MaianPunchPrepare(&state->punch, rate, channels)) return false;
    if (state->scratchFrames < maxFrames || state->channels != channels) {
        free(state->scratch);
        state->scratch = calloc((size_t)maxFrames * channels, sizeof(float));
        state->scratchFrames = state->scratch ? maxFrames : 0;
        if (!state->scratch) return false;
    }
    state->rate = rate;
    state->channels = channels;
    state->fadeFrames = MAX(1u, (unsigned)(0.020 * rate));
    state->limiterRelease = -expm1(-1 / (0.060 * rate));
    addRate(rate);
    startStream(state);
    return true;
}

// Called when playback starts or resumes, before the audio thread needs it.
static void prepare(MTAudioProcessingTapRef tap, CMItemCount maxFrames,
                    const AudioStreamBasicDescription *format) {
    EqualizerState *state = MTAudioProcessingTapGetStorage(tap);
    if (!state) return;
    // A second queue for songs of this format, while the first still plays:
    // that one's sound goes on. The new one's begins with StartOfStream.
    if (atomic_fetch_add(&state->queues, 1) > 0) return;
    state->floatPCM = (format->mFormatFlags & kAudioFormatFlagIsFloat) && format->mBitsPerChannel == 32;
    bool int16 = (format->mFormatFlags & kAudioFormatFlagIsSignedInteger) && format->mBitsPerChannel == 16;
    state->supported = format->mFormatID == kAudioFormatLinearPCM && format->mSampleRate > 0 && maxFrames > 0 &&
        format->mChannelsPerFrame <= maxChannels && !(format->mFormatFlags & kAudioFormatFlagIsBigEndian) &&
        (format->mFormatFlags & kAudioFormatFlagIsPacked) && (state->floatPCM || int16) &&
        configure(state, (unsigned)maxFrames, format->mSampleRate, format->mChannelsPerFrame);
}

static void unprepare(MTAudioProcessingTapRef tap) {
    EqualizerState *state = MTAudioProcessingTapGetStorage(tap);
    if (state) atomic_fetch_sub(&state->queues, 1);
}

static void process(MTAudioProcessingTapRef tap, CMItemCount requested,
                    MTAudioProcessingTapFlags flags, AudioBufferList *audio,
                    CMItemCount *frames, MTAudioProcessingTapFlags *flagsOut) {
    CMTimeRange range = kCMTimeRangeInvalid;
    if (MTAudioProcessingTapGetSourceAudio(tap, requested, audio, flagsOut, &range, frames) != noErr) {
        *frames = 0;
        return;
    }
    EqualizerState *state = MTAudioProcessingTapGetStorage(tap);
    if (!state || !state->supported) return;
    if (*flagsOut & kMTAudioProcessingTapFlag_StartOfStream) startStream(state);
    refresh(state);
    MaianPunchRefresh(&state->punch);

    // AVFoundation may supply planar or interleaved audio. Collect one
    // pointer/stride per channel so Punch links detectors across channels.
    void *base[maxChannels];
    unsigned stride[maxChannels], channels = 0;
    size_t sampleSize = state->floatPCM ? sizeof(float) : sizeof(int16_t);
    size_t n = (size_t)*frames;
    for (unsigned b = 0; b < audio->mNumberBuffers; b++) {
        AudioBuffer buf = audio->mBuffers[b];
        if (!buf.mData || !buf.mNumberChannels || buf.mNumberChannels > maxChannels - channels) return;
        n = MIN(n, buf.mDataByteSize / (sampleSize * buf.mNumberChannels));
        for (unsigned c = 0; c < buf.mNumberChannels; c++, channels++) {
            base[channels] = (uint8_t *)buf.mData + c * sampleSize;
            stride[channels] = buf.mNumberChannels;
        }
    }
    if (channels != state->channels) return;
    // Where on a song's timeline this buffer is, for the meter.
    int64_t start = CMTIME_IS_NUMERIC(range.start)
        ? llround(CMTimeGetSeconds(range.start) * state->rate) : INT64_MIN;
    for (size_t done = 0; done < n;) {
        unsigned count = (unsigned)MIN(n - done, state->scratchFrames);
        float *x = state->scratch;
        for (size_t i = done; i < done + count; i++) {
            for (unsigned c = 0; c < channels; c++) {
                size_t j = i * stride[c];
                *x++ = state->floatPCM ? ((float *)base[c])[j] : ((int16_t *)base[c])[j] / 32768.f;
            }
        }
        MaianPunchProcess(&state->punch, state->scratch, (int)count, start == INT64_MIN ? start : start + (int64_t)done);
        equalize(state, state->scratch, count);
        x = state->scratch;
        for (size_t i = done; i < done + count; i++) {
            for (unsigned c = 0; c < channels; c++, x++) {
                size_t j = i * stride[c];
                if (state->floatPCM) ((float *)base[c])[j] = *x;
                else ((int16_t *)base[c])[j] = (int16_t)lrintf(fmaxf(-32768, fminf(32767, *x * 32768)));
            }
        }
        done += count;
    }
}

@implementation MaianEqualizer
+ (BOOL)setGains:(NSArray<NSNumber *> *)gains {
    if (![gains isKindOfClass:NSArray.class] || gains.count != bands) return NO;
    double next[bands];
    for (unsigned i = 0; i < bands; i++) {
        if (![gains[i] isKindOfClass:NSNumber.class]) return NO;
        double db = gains[i].doubleValue;
        if (!isfinite(db)) return NO;
        next[i] = fmax(-12, fmin(12, db));
    }
    os_unfair_lock_lock(&settingsLock);
    if (memcmp(settings, next, sizeof(next)) != 0) {
        memcpy(settings, next, sizeof(next));
        revision++;
    }
    os_unfair_lock_unlock(&settingsLock);
    updateDesigns();
    return YES;
}

+ (void)setBoostDb:(double)db {
    if (!isfinite(db)) return;
    db = fmin(12, fmax(0, db));
    os_unfair_lock_lock(&settingsLock);
    if (boostDb != db) {
        boostDb = db;
        revision++;
    }
    os_unfair_lock_unlock(&settingsLock);
    updateDesigns();
}

+ (void)attachToLocalItem:(AVPlayerItem *)item {
    [self attachToLocalItem:item player:nil];
}

+ (void)attachToLocalItem:(AVPlayerItem *)item player:(AVPlayer *)player {
    if (item.audioMix || ![item.asset isKindOfClass:AVURLAsset.class] ||
        !((AVURLAsset *)item.asset).URL.isFileURL) return;
    AVAssetTrack *track = [item.asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
    [self attachToItem:item track:track player:player];
}

/// StreamAudioSource serves a seekable file at this private proxy URL,
/// including when SongStreamer answers ranges from the offline cache.
+ (BOOL)isStreamItem:(AVPlayerItem *)item {
    if (![item.asset isKindOfClass:AVURLAsset.class]) return NO;
    NSURL *url = ((AVURLAsset *)item.asset).URL;
    return [url.scheme isEqualToString:@"http"] && [url.host isEqualToString:@"127.0.0.1"] && [url.path hasPrefix:@"/id/"];
}

+ (void)attachToQueuedStreamItem:(AVPlayerItem *)item after:(AVPlayerItem *)before {
    MTAudioProcessingTapRef tap = [self tapOfItem:before];
    if (tap && !item.audioMix && [self isStreamItem:item]) [self setTap:tap track:1 item:item];
}

+ (void)attachToReadyStreamItem:(AVPlayerItem *)item player:(AVPlayer *)player {
    if (![self isStreamItem:item]) return;
    // Use the tracks AVPlayer has already prepared. Synchronously asking the
    // asset for tracks at enqueue would block the platform thread on a peer.
    for (AVPlayerItemTrack *input in item.tracks) {
        AVAssetTrack *track = input.assetTrack;
        if ([track.mediaType isEqualToString:AVMediaTypeAudio]) {
            [self attachToItem:item track:track player:player];
            break;
        }
    }
}

/// The tap [player] keeps for songs stored like [track], or a new one.
/// nil when there is none. The caller releases it.
+ (MTAudioProcessingTapRef)copyTapForTrack:(AVAssetTrack *)track player:(AVPlayer *)player CF_RETURNS_RETAINED {
    static char key;
    NSMutableDictionary<NSString *, id> *taps = objc_getAssociatedObject(player, &key);
    NSArray *formats = track.formatDescriptions;
    const AudioStreamBasicDescription *f = formats.count != 1 ? NULL :
        CMAudioFormatDescriptionGetStreamBasicDescription((__bridge CMAudioFormatDescriptionRef)formats[0]);
    NSString *format = !player || !f ? nil : [NSString stringWithFormat:@"%u %u %u %u %u %g", f->mFormatID, f->mFormatFlags,
                                              f->mChannelsPerFrame, f->mBitsPerChannel, f->mFramesPerPacket, f->mSampleRate];
    if (format && taps[format]) return (MTAudioProcessingTapRef)CFRetain((__bridge CFTypeRef)taps[format]);

    MTAudioProcessingTapCallbacks callbacks = {0};
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.init = initTap;
    callbacks.finalize = finalizeTap;
    callbacks.prepare = prepare;
    callbacks.unprepare = unprepare;
    callbacks.process = process;
    MTAudioProcessingTapRef tap = NULL;
    if (MTAudioProcessingTapCreate(NULL, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) != noErr) return NULL;
    if (format) {
        if (!taps) {
            taps = [NSMutableDictionary dictionary];
            objc_setAssociatedObject(player, &key, taps, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        taps[format] = (__bridge id)tap;
    }
    return tap;
}

+ (void)attachToItem:(AVPlayerItem *)item track:(AVAssetTrack *)track player:(AVPlayer *)player {
    MTAudioProcessingTapRef tap = track ? [self copyTapForTrack:track player:player] : NULL;
    if (!tap) return;
    [self setTap:tap track:track.trackID item:item];
    CFRelease(tap);
}

/// Leaves a mix alone that is as it should be: any change starts the audio
/// queue over, in the middle of a song if this one is next.
+ (void)setTap:(MTAudioProcessingTapRef)tap track:(CMPersistentTrackID)track item:(AVPlayerItem *)item {
    if ([self tapOfItem:item] == tap && item.audioMix.inputParameters.firstObject.trackID == track) return;
    AVMutableAudioMixInputParameters *input = [AVMutableAudioMixInputParameters audioMixInputParameters];
    input.trackID = track;
    input.audioTapProcessor = tap;
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[input];
    item.audioMix = mix;
}

+ (MTAudioProcessingTapRef)tapOfItem:(AVPlayerItem *)item {
    return item.audioMix.inputParameters.firstObject.audioTapProcessor;
}

+ (unsigned)meterSourceOfItem:(AVPlayerItem *)item {
    MTAudioProcessingTapRef tap = [self tapOfItem:item];
    EqualizerState *state = tap ? MTAudioProcessingTapGetStorage(tap) : NULL;
    return state ? state->punch.source : 0;
}
@end
