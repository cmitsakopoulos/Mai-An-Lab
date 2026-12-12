#import "MaianEqualizer.h"
#import "MaianPunch.h"
#import <MediaToolbox/MediaToolbox.h>
#import <os/lock.h>
#include <math.h>

enum { bands = 10, maxChannels = 8 };
static const double centres[bands] = {31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
static os_unfair_lock settingsLock = OS_UNFAIR_LOCK_INIT;
static double settings[bands];
static unsigned revision = 1;
static double boostDb;

typedef struct {
    double b0, b1, b2, a1, a2;
} Biquad;

typedef struct {
    double rate, outputGain;
    MaianPunch punch;
    bool floatPCM, supported;
    unsigned revision, count;
    Biquad filters[bands];
    double delay[maxChannels][bands][2];
} EqualizerState;

static void refresh(EqualizerState *state) {
    // The render thread never waits for a slider update.
    if (!os_unfair_lock_trylock(&settingsLock)) return;
    if (state->revision == revision) {
        os_unfair_lock_unlock(&settingsLock);
        return;
    }
    double gains[bands];
    memcpy(gains, settings, sizeof(gains));
    double boost = boostDb;
    state->revision = revision;
    os_unfair_lock_unlock(&settingsLock);

    state->outputGain = pow(10, boost / 20);
    state->count = 0;
    memset(state->delay, 0, sizeof(state->delay));
    for (unsigned i = 0; i < bands; i++) {
        if (gains[i] == 0 || centres[i] >= state->rate / 2) continue;
        // Octave-spaced peaking filters (Q = sqrt(2)).
        double a = pow(10, gains[i] / 40);
        double w = 2 * M_PI * centres[i] / state->rate;
        double alpha = sin(w) / (2 * M_SQRT2);
        double a0 = 1 + alpha / a;
        double b1 = -2 * cos(w) / a0;
        state->filters[state->count++] = (Biquad){
            (1 + alpha * a) / a0, b1, (1 - alpha * a) / a0, b1, (1 - alpha / a) / a0
        };
    }
}

static void initTap(MTAudioProcessingTapRef tap, void *client, void **out) {
    *out = calloc(1, sizeof(EqualizerState));
}

static void finalizeTap(MTAudioProcessingTapRef tap) {
    free(MTAudioProcessingTapGetStorage(tap));
}

static void prepare(MTAudioProcessingTapRef tap, CMItemCount maxFrames,
                    const AudioStreamBasicDescription *format) {
    EqualizerState *state = MTAudioProcessingTapGetStorage(tap);
    if (!state) return;
    memset(state, 0, sizeof(*state));
    state->outputGain = 1;
    state->rate = format->mSampleRate;
    state->floatPCM = (format->mFormatFlags & kAudioFormatFlagIsFloat) && format->mBitsPerChannel == 32;
    bool int16 = (format->mFormatFlags & kAudioFormatFlagIsSignedInteger) && format->mBitsPerChannel == 16;
    state->supported = format->mFormatID == kAudioFormatLinearPCM && state->rate > 0 &&
        format->mChannelsPerFrame <= maxChannels && !(format->mFormatFlags & kAudioFormatFlagIsBigEndian) &&
        (format->mFormatFlags & kAudioFormatFlagIsPacked) && (state->floatPCM || int16);
}

static void process(MTAudioProcessingTapRef tap, CMItemCount requested,
                    MTAudioProcessingTapFlags flags, AudioBufferList *audio,
                    CMItemCount *frames, MTAudioProcessingTapFlags *flagsOut) {
    if (MTAudioProcessingTapGetSourceAudio(tap, requested, audio, flagsOut, NULL, frames) != noErr) {
        *frames = 0;
        return;
    }
    EqualizerState *state = MTAudioProcessingTapGetStorage(tap);
    if (!state || !state->supported) return;
    if (*flagsOut & kMTAudioProcessingTapFlag_StartOfStream) {
        memset(state->delay, 0, sizeof(state->delay));
        memset(&state->punch, 0, sizeof(state->punch));
    }
    refresh(state);
    MaianRefreshPunch(&state->punch, state->rate);
    if (!state->count && !state->punch.running && state->outputGain == 1) return;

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
    if (!channels) return;
    for (size_t i = 0; i < n; i++) {
        double frame[maxChannels];
        for (unsigned c = 0; c < channels; c++) {
            size_t j = i * stride[c];
            frame[c] = state->floatPCM ? ((float *)base[c])[j] : ((int16_t *)base[c])[j] / 32768.;
        }
        MaianPunchFrame(&state->punch, frame, channels);
        for (unsigned c = 0; c < channels; c++) {
            double x = isfinite(frame[c]) ? frame[c] : 0;
            for (unsigned band = 0; band < state->count; band++) {
                const Biquad *f = &state->filters[band];
                double *z = state->delay[c][band];
                double y = f->b0 * x + z[0];
                z[0] = f->b1 * x - f->a1 * y + z[1];
                z[1] = f->b2 * x - f->a2 * y;
                x = y;
            }
            x *= state->outputGain;
            size_t j = i * stride[c];
            if (state->floatPCM) ((float *)base[c])[j] = fmax(-1, fmin(1, x));
            else ((int16_t *)base[c])[j] = lrint(fmax(-32768, fmin(32767, x * 32768)));
        }
    }
    if (state->punch.running) MaianPublishPunchMeter(&state->punch);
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
}

+ (void)attachToLocalItem:(AVPlayerItem *)item {
    if (item.audioMix || ![item.asset isKindOfClass:AVURLAsset.class] ||
        !((AVURLAsset *)item.asset).URL.isFileURL) return;
    AVAssetTrack *track = [item.asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
    [self attachToItem:item track:track];
}

+ (void)attachToReadyStreamItem:(AVPlayerItem *)item {
    if (item.audioMix || ![item.asset isKindOfClass:AVURLAsset.class]) return;
    // StreamAudioSource serves a seekable file at this private proxy URL,
    // including when SongStreamer answers ranges from the offline cache.
    NSURL *url = ((AVURLAsset *)item.asset).URL;
    if (![url.scheme isEqualToString:@"http"] || ![url.host isEqualToString:@"127.0.0.1"] ||
        ![url.path hasPrefix:@"/id/"]) return;
    // Use the tracks AVPlayer has already prepared. Synchronously asking the
    // asset for tracks at enqueue would block the platform thread on a peer.
    for (AVPlayerItemTrack *input in item.tracks) {
        AVAssetTrack *track = input.assetTrack;
        if ([track.mediaType isEqualToString:AVMediaTypeAudio]) {
            [self attachToItem:item track:track];
            break;
        }
    }
}

+ (void)attachToItem:(AVPlayerItem *)item track:(AVAssetTrack *)track {
    if (!track) return;
    MTAudioProcessingTapCallbacks callbacks = {0};
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.init = initTap;
    callbacks.finalize = finalizeTap;
    callbacks.prepare = prepare;
    callbacks.process = process;
    MTAudioProcessingTapRef tap = NULL;
    if (MTAudioProcessingTapCreate(NULL, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) != noErr) return;
    AVMutableAudioMixInputParameters *input = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    input.audioTapProcessor = tap;
    CFRelease(tap);
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[input];
    item.audioMix = mix;
}
@end
