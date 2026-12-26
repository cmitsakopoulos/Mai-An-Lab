// The iPhone's effects on macOS: through the tap AVFoundation runs (render),
// and the tap's own steps on buffers made here. Synthetic sound only.
#import "MaianPunch.m"
#import "MaianEqualizer.m"
#include <assert.h>

enum { RATE = 48000, LOOK = 960, CH = 2 };
static NSArray *kFlat;

static NSArray *level(double db) {
    NSMutableArray *g = [NSMutableArray array];
    for (int i = 0; i < 10; i++) [g addObject:@(db)];
    return g;
}

static NSDictionary *punch(NSDictionary *more) {
    NSMutableDictionary *m = [@{@"enabled": @YES, @"crossoversHz": @[@120, @500, @3000],
                                @"amounts": @[@0.9, @0.5, @0.2, @0.05], @"maxBoostDb": @12} mutableCopy];
    [m addEntriesFromDictionary:more ?: @{}];
    return m;
}

/** Interleaved stereo floats of a file through the real tap. */
static NSData *render(NSURL *url, bool effects, unsigned *source) {
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    if (effects) {
        [MaianEqualizer attachToLocalItem:item];
        assert(item.audioMix.inputParameters.count == 1);
    }
    if (source) *source = [MaianEqualizer meterSourceOfItem:item];
    AVAssetReader *r = [[AVAssetReader alloc] initWithAsset:item.asset error:nil];
    NSDictionary *format = @{AVFormatIDKey: @(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: @32,
                             AVLinearPCMIsFloatKey:@YES, AVLinearPCMIsNonInterleaved:@NO};
    AVAssetReaderAudioMixOutput *output = [[AVAssetReaderAudioMixOutput alloc] initWithAudioTracks:
        [item.asset tracksWithMediaType:AVMediaTypeAudio] audioSettings:format];
    output.audioMix = item.audioMix;
    [r addOutput:output];
    BOOL started = [r startReading];
    assert(started);
    NSMutableData *all = [NSMutableData data];
    CMSampleBufferRef sample;
    while ((sample = [output copyNextSampleBuffer])) {
        CMBlockBufferRef b = CMSampleBufferGetDataBuffer(sample);
        size_t length = CMBlockBufferGetDataLength(b), at = all.length;
        all.length += length;
        assert(CMBlockBufferCopyDataBytes(b, 0, length, (char *)all.mutableBytes + at) == 0);
        CFRelease(sample);
    }
    assert(r.status == AVAssetReaderStatusCompleted && all.length);
    return all;
}

static double rms(const float *x, size_t from, size_t to) {
    double s = 0;
    for (size_t i = from * CH; i < to * CH; i++) s += x[i] * x[i];
    return sqrt(s / ((to - from) * CH));
}
static double peakOf(const float *x, size_t frames) {
    double p = 0;
    for (size_t i = 0; i < frames * CH; i++) { assert(isfinite(x[i])); p = fmax(p, fabs(x[i])); }
    return p;
}
static double db(double x) { return 20 * log10(x); }

static void testTap(NSURL *url) {
    NSData *plain = render(url, false, NULL);
    const float *x = plain.bytes;
    size_t n = plain.length / 8;
    // Nothing on: the song bit for bit, 20 ms late.
    NSData *off = render(url, true, NULL);
    const float *y = off.bytes;
    assert(off.length == plain.length);
    for (size_t i = 0; i < LOOK * CH; i++) assert(y[i] == 0);
    assert(!memcmp(y + LOOK * CH, x, (n - LOOK) * CH * sizeof(float)));
    printf("Off: bit-exact, 20 ms late\n");
    double dry = rms(x, n / 2, n - 100);
    assert(([MaianEqualizer setGains:@[@0,@0,@0,@0,@0,@6,@0,@0,@0,@0]]));
    double eq = db(rms(render(url, true, NULL).bytes, n / 2, n - 100) / dry);
    assert([MaianEqualizer setGains:level(6)]);
    double all = db(rms(render(url, true, NULL).bytes, n / 2, n - 100) / dry);
    printf("EQ at 1 kHz: one band %.3f dB, every band %.3f dB\n", eq, all);
    assert(fabs(eq - 6) < 0.01 && fabs(all - 6) < 0.01);
    [MaianEqualizer setGains:kFlat];
    // The meter: the moment asked for, through this tap only.
    MaianSetPunch(@{@"enabled":@YES, @"outputDb":@6, @"ceilingDb":@(-24)});
    unsigned tap;
    NSData *limited = render(url, true, &tap);
    double peak = db(peakOf(limited.bytes, n));
    printf("Punch ceiling: %.3f dBFS\n", peak);
    assert(fabs(peak + 24) < 0.05);
    NSDictionary *m = MaianPunchMeter(60, tap, 0.8, 1);
    printf("Meter: %s\n", [m.description stringByReplacingOccurrencesOfString:@"\n" withString:@""].UTF8String);
    assert([m[@"active"] boolValue] && [m[@"bands"] count] == 4 && [m[@"levels"] count] == 4 && [m[@"averages"] count] == 4);
    // The 1 kHz tone is in the third band.
    assert([m[@"levels"][2] doubleValue] > [m[@"levels"][0] doubleValue] + 20);
    assert([m[@"limiter"] doubleValue] < -3 && fabs([m[@"headroom"] doubleValue]) <= 3);
    assert(![MaianPunchMeter(60, tap + 1, 0.8, 1)[@"active"] boolValue]);
    assert(![MaianPunchMeter(60, tap, 5, 10)[@"active"] boolValue]);
    assert(![MaianPunchMeter(60, 0, 0.8, 1)[@"active"] boolValue]);
    MaianSetPunch(@{@"enabled":@NO});
    assert(![MaianPunchMeter(60, tap, 0.8, 1)[@"active"] boolValue]);
}

/** One tap's worth of the chain, as process() runs it. */
static void step(EqualizerState *s, float *x, unsigned frames, int64_t at) {
    refresh(s);
    MaianPunchRefresh(&s->punch);
    MaianPunchProcess(&s->punch, x, (int)frames, at);
    equalize(s, x, frames);
}

/** A loud, busy sound right up to full scale. */
static float loud(size_t i) {
    double t = (double)i / RATE, k = fmod(t, 0.5);
    double v = 0.7 * sin(2 * M_PI * 50 * t) * exp(-k / 0.15) + 0.5 * sin(2 * M_PI * 997 * t) + 0.3 * sin(2 * M_PI * 6000 * t);
    return (float)fmax(-1, fmin(1, 1.4 * v));
}

/** Everything that can happen to a loud song: nothing past full scale. */
static void testNeverClips(void) {
    unsigned sizes[] = {64, 480, 1024, 4096};
    for (int z = 0; z < 4; z++) {
        unsigned size = sizes[z];
        EqualizerState *s = calloc(1, sizeof(*s));
        [MaianEqualizer setGains:kFlat];
        MaianSetPunch(@{@"enabled": @NO});
        assert(configure(s, 4096, RATE, CH));
        float *x = malloc(size * CH * sizeof(float));
        double worst[8] = {0}, most = 0;
        size_t i = 0;
        for (int stage = 0; stage < 8; stage++) {
            NSArray *bass = @[@12,@12,@12,@6,@0,@0,@0,@6,@12,@12];
            if (stage == 0) MaianSetPunch(punch(nil));
            if (stage == 1) [MaianEqualizer setGains:bass];
            // Compare held: Punch off, the plain song up to 12 dB louder.
            if (stage == 2) { MaianSetPunch(punch(@{@"enabled": @NO})); [MaianEqualizer setGains:level(12)]; }
            if (stage == 3) startStream(s); // a seek or the next song meanwhile
            if (stage == 4) { MaianSetPunch(punch(nil)); [MaianEqualizer setGains:bass]; } // let go
            if (stage == 5) { MaianSetPunch(punch(@{@"enabled": @NO})); [MaianEqualizer setGains:level(3)]; startStream(s); }
            if (stage == 6) configure(s, 4096, RATE, CH); // a pause and resume
            for (unsigned k = 0; k < RATE / size; k++) {
                // The last second drags a band back and forth as it plays.
                if (stage == 7) [MaianEqualizer setGains:k % 2 ? level(12) : bass];
                for (unsigned f = 0; f < size; f++, i++) x[f * 2] = x[f * 2 + 1] = loud(i);
                step(s, x, size, (int64_t)i - size);
                worst[stage] = fmax(worst[stage], peakOf(x, size));
                most = fmax(most, 1 / s->limiter);
            }
            assert(worst[stage] <= 1);
        }
        printf("Buffers of %4u: peaks %.3f %.3f %.3f %.3f %.3f %.3f %.3f %.3f, the EQ's limiter took up to %.1f dB\n",
               size, worst[0], worst[1], worst[2], worst[3], worst[4], worst[5], worst[6], worst[7], db(most));
        assert(most > 2);
        MaianPunchFree(&s->punch);
        free(s->scratch);
        free(s);
        free(x);
    }
    [MaianEqualizer setGains:kFlat];
    MaianSetPunch(@{@"enabled": @NO});
}

/** Switching anything during a tone: no step that the tone doesn't have. */
static void testNoClicks(void) {
    EqualizerState *s = calloc(1, sizeof(*s));
    [MaianEqualizer setGains:kFlat];
    MaianSetPunch(@{@"enabled": @NO});
    assert(configure(s, 512, RATE, CH));
    float x[512 * CH], last = 0;
    double jump = 0;
    size_t i = 0;
    for (int b = 0; b < 1200; b++) {
        if (b == 200) [MaianEqualizer setGains:@[@6,@6,@4,@0,@0,@0,@0,@0,@0,@0]];
        if (b == 300) [MaianEqualizer setGains:level(3)];
        if (b == 400) [MaianEqualizer setGains:kFlat];
        if (b == 500) MaianSetPunch(punch(@{@"outputDb": @(-2)}));
        if (b == 700) MaianSetPunch(punch(@{@"outputDb": @(-2), @"crossoversHz": @[@200, @900, @5000]}));
        if (b == 900) MaianSetPunch(@{@"enabled": @NO});
        for (int f = 0; f < 512; f++, i++) x[f * 2] = x[f * 2 + 1] = (float)(0.2 * sin(2 * M_PI * 110 * i / RATE));
        step(s, x, 512, (int64_t)i - 512);
        for (int f = 0; f < 512; f++) {
            jump = fmax(jump, fabs(x[f * 2] - last));
            last = x[f * 2];
        }
        if (b == 499 || b == 1199) { // back to the song itself
            for (int f = 0; f < 512; f++) assert(x[f * 2] == (float)(0.2 * sin(2 * M_PI * 110 * (i - 512 + f - LOOK) / RATE)));
        }
    }
    double own = 0.2 * 2 * M_PI * 110 / RATE;
    printf("Switching during a tone: largest step %.5f, the tone's own %.5f\n", jump, own);
    assert(jump < own * 2.2); // +6 dB is twice the tone's own
    MaianPunchFree(&s->punch);
    free(s->scratch);
    free(s);
}

/** The lift is there when the hit is, and the end of the song comes out. */
static void testLookAheadAndTail(void) {
    MaianSetPunch(@{@"enabled":@YES, @"crossoversHz":@[], @"amounts":@[@1], @"outputDb":@0});
    MaianPunch p = {0};
    assert(MaianPunchPrepare(&p, RATE, 1));
    MaianPunchRefresh(&p);
    enum { N = 28800 };
    static float x[N + LOOK], y[N + LOOK];
    for (int i = 0; i < N; i++) y[i] = x[i] = (float)(sin(2 * M_PI * 1000 * i / RATE) * (i < 24000 ? 0.01 : 0.1));
    MaianPunchProcess(&p, y, N + LOOK, 0);
    double start = 0, song = 0, tail = 0;
    for (int i = 24000; i < 24048; i++) { start += y[i + LOOK] * y[i + LOOK]; song += x[i] * x[i]; }
    for (int i = N; i < N + LOOK; i++) tail = fmax(tail, fabs(y[i]));
    double lift = 10 * log10(start / song);
    printf("First millisecond of a hit: %+.2f dB. The last 20 ms: peak %.3f\n", lift, tail);
    assert(lift > 5 && tail > 0.1);
    MaianPunchFree(&p);
    MaianSetPunch(@{@"enabled": @NO});
}

/** Songs that follow on in one tap: when the time of a sound is told from the
 *  next song's start, when the sound starts over, and when a second audio
 *  queue gets the tap ready while the first still plays. */
static void testSharedTap(void) {
    MaianSetPunch(punch(nil));
    MTAudioProcessingTapCallbacks callbacks = {0};
    callbacks.init = initTap;
    callbacks.finalize = finalizeTap;
    callbacks.prepare = prepare;
    callbacks.unprepare = unprepare;
    callbacks.process = process;
    MTAudioProcessingTapRef tap;
    OSStatus made = MTAudioProcessingTapCreate(NULL, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap);
    assert(made == noErr);
    AudioStreamBasicDescription format = {.mSampleRate = RATE, .mFormatID = kAudioFormatLinearPCM, .mChannelsPerFrame = CH, .mBitsPerChannel = 32,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, .mBytesPerFrame = 4 * CH, .mFramesPerPacket = 1, .mBytesPerPacket = 4 * CH};
    prepare(tap, 4096, &format);
    EqualizerState *s = MTAudioProcessingTapGetStorage(tap);
    assert(s->supported);
    static float x[RATE * CH], y[RATE * CH];
    for (int i = 0; i < RATE * CH; i++) x[i] = y[i] = loud((size_t)i / CH);
    // The last second of a song of 200, told as the second before the next.
    step(s, x, RATE / 2, -RATE);
    prepare(tap, 4096, &format); // the second queue
    unprepare(tap); // and it is gone again: a queue edit
    step(s, x + RATE / 2 * CH, RATE / 2, -RATE / 2);
    EqualizerState *whole = calloc(1, sizeof(*whole));
    assert(configure(whole, 4096, RATE, CH));
    step(whole, y, RATE / 2, INT64_MIN);
    step(whole, y + RATE / 2 * CH, RATE / 2, INT64_MIN);
    assert(!memcmp(x, y, sizeof(x)));
    unsigned source = s->punch.source;
    assert([MaianPunchMeter(60, source, 199.5, 200)[@"active"] boolValue]);
    assert(![MaianPunchMeter(60, source, 198.5, 200)[@"active"] boolValue]);
    assert(![MaianPunchMeter(60, source, 0.5, 200)[@"active"] boolValue]);
    assert(![MaianPunchMeter(60, source, 199.5, NAN)[@"active"] boolValue]);
    // The next song, from its own start on.
    step(s, x, RATE / 2, 0);
    assert([MaianPunchMeter(60, source, 0.3, 180)[@"active"] boolValue]);
    // The song starts over: what was there before is not heard any more.
    unprepare(tap);
    prepare(tap, 4096, &format);
    assert(s->punch.held == 0);
    step(s, x, RATE / 10, 0);
    assert(![MaianPunchMeter(60, source, 0.3, 180)[@"active"] boolValue] && [MaianPunchMeter(60, source, 0.09, 180)[@"active"] boolValue]);
    printf("Shared tap: sound and meter go on, and start over, when they should\n");
    CFRelease(tap);
    MaianPunchFree(&whole->punch);
    free(whole->scratch);
    free(whole);
    MaianSetPunch(@{@"enabled": @NO});
}

/** Settings a hand-edited config.toml could hold, and junk. */
static void testSettings(void) {
    assert(!MaianSetPunch((id)@[]) && ![MaianEqualizer setGains:(id)@{}] && ![MaianEqualizer setGains:@[@1]]);
    PunchParams p = MaianPunchParams(@{@"enabled": @"yes", @"crossoversHz": @[@"x", @(NAN), @5, @300, @100, @101, @1e9],
                                       @"amounts": @[@99, NSNull.null], @"headroomDb": @(INFINITY), @"ease": @7});
    assert(!p.enabled && p.cutCount == 2 && p.crossoversHz[0] == 100 && p.crossoversHz[1] == 300);
    assert(p.amounts[0] == 4 && p.amounts[1] == 0 && p.amounts[2] == 0 && p.headroomDb == 3 && p.ease == 1);
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    @autoreleasepool {
        kFlat = level(0);
        testSettings();
        testTap([NSURL fileURLWithPath:@(argv[1])]);
        testLookAheadAndTail();
        testNeverClips();
        testNoClicks();
        testSharedTap();
        // What the audio thread pays for each second of sound, all on.
        [MaianEqualizer setGains:@[@6,@4,@2,@0,@0,@0,@0,@2,@4,@6]];
        MaianSetPunch(punch(nil));
        EqualizerState *s = calloc(1, sizeof(*s));
        assert(configure(s, 4096, RATE, CH));
        static float x[4096 * CH];
        for (int i = 0; i < 4096 * CH; i++) x[i] = loud((size_t)i / 2);
        uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        for (int i = 0; i < 300; i++) step(s, x, 4096, i * 4096);
        double took = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t) / 1e9;
        printf("Everything on: %.2f %% of real time here\n", took / (300 * 4096. / RATE) * 100);
    }
}
