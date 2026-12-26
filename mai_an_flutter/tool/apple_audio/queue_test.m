// queue_test <scenario> <songs> <http base>: the plugin and its player, driven
// over its method channels as Dart does. See test_queue.sh.
//
// Three things are checked: what the tap gave the renderer, against the same
// effects run by hand on the songs joined together; what reached the output;
// and, at every turn, Punch's meter against the song being heard.
#import <MediaToolbox/MediaToolbox.h>
OSStatus ProbeCreateTap(CFAllocatorRef, const MTAudioProcessingTapCallbacks *, MTAudioProcessingTapCreationFlags, MTAudioProcessingTapRef *);
#define MTAudioProcessingTapCreate ProbeCreateTap
#import "MaianEqualizer.m"
#undef MTAudioProcessingTapCreate
#import "include/just_audio/AudioPlayer.h"
#import "include/just_audio/JustAudioPlugin.h"

float *CapturedAudio(long *frames); // capture.m

#define CHECK(ok, ...) do { if (!(ok)) { if (failures++ < 12) { printf("  FAILED: " __VA_ARGS__); printf("\n"); } } } while (0)
static int failures;

// ── What the taps gave ───────────────────────────────────────────────────

enum { ROOM = 48000 * 30, STARTS = 64 };
static MTAudioProcessingTapCallbacks dsp;
static int tapsMade;
static float *given;
static long givenCount;
/** Where in [given] a stream started, and at what rate. */
static struct { long at; double rate; } starts[STARTS];
static int startCount;

static void probe(MTAudioProcessingTapRef tap, CMItemCount n, MTAudioProcessingTapFlags flags, AudioBufferList *audio,
                  CMItemCount *frames, MTAudioProcessingTapFlags *out) {
    dsp.process(tap, n, flags, audio, frames, out);
    EqualizerState *state = MTAudioProcessingTapGetStorage(tap);
    if (!state->floatPCM) return; // the MP3, only for its stall
    if ((*out & kMTAudioProcessingTapFlag_StartOfStream) && startCount < STARTS) {
        starts[startCount].at = givenCount;
        starts[startCount++].rate = state->rate;
    }
    AudioBuffer b = audio->mBuffers[0];
    for (long i = 0; i < *frames && givenCount < ROOM; i++) given[givenCount++] = ((float *)b.mData)[i * b.mNumberChannels];
}

OSStatus ProbeCreateTap(CFAllocatorRef allocator, const MTAudioProcessingTapCallbacks *callbacks,
                        MTAudioProcessingTapCreationFlags flags, MTAudioProcessingTapRef *out) {
    dsp = *callbacks;
    MTAudioProcessingTapCallbacks with = dsp;
    with.process = probe;
    tapsMade++;
    return MTAudioProcessingTapCreate(allocator, &with, flags, out);
}

// ── Flutter ──────────────────────────────────────────────────────────────

@implementation FlutterError
+ (instancetype)errorWithCode:(NSString *)code message:(NSString *)message details:(id)details {
    FlutterError *e = [self new];
    e.code = code;
    e.message = message;
    return e;
}
@end
@implementation FlutterMethodCall
@end
static NSMutableDictionary *handlers;
@implementation FlutterMethodChannel {
    NSString *_name;
}
+ (instancetype)methodChannelWithName:(NSString *)name binaryMessenger:(id)messenger {
    FlutterMethodChannel *c = [self new];
    c->_name = [name copy];
    return c;
}
- (void)setMethodCallHandler:(void (^)(FlutterMethodCall *, FlutterResult))handler { handlers[_name] = handler; }
+ (void (^)(FlutterMethodCall *, FlutterResult))handlerOf:(NSString *)name { return handlers[name]; }
@end
@implementation FlutterEventChannel
+ (instancetype)eventChannelWithName:(NSString *)name binaryMessenger:(id)messenger { return [self new]; }
- (void)setStreamHandler:(NSObject<FlutterStreamHandler> *)handler {}
@end

static id<FlutterPlugin> plugin;
@interface Registrar : NSObject <FlutterPluginRegistrar, FlutterBinaryMessenger>
@end
@implementation Registrar
- (NSObject<FlutterBinaryMessenger> *)messenger { return self; }
- (void)addMethodCallDelegate:(id<FlutterPlugin>)delegate channel:(FlutterMethodChannel *)channel {
    plugin = delegate;
    [channel setMethodCallHandler:^(FlutterMethodCall *call, FlutterResult result) { [delegate handleMethodCall:call result:result]; }];
}
@end

static id call(NSString *channel, NSString *method, id args) {
    FlutterMethodCall *c = [FlutterMethodCall new];
    c.method = method;
    c.arguments = args;
    __block id reply;
    [FlutterMethodChannel handlerOf:channel](c, ^(id r) { reply = r; });
    return reply;
}
static id onPlayer(NSString *player, NSString *method, id args) {
    return call([@"com.ryanheise.just_audio.methods." stringByAppendingString:player], method, args);
}
static void effects(NSString *method, id args) { call(@"mai_an/audio_effects", method, args); }

// ── The meter against what is heard ──────────────────────────────────────

static AVQueuePlayer *heard;
/** Where the clock was at the last look. */
static double last;
/** After a start, a seek, a pause or a queue edit the clock jumps about, then
 *  runs up to the place through a third of a second of silence. The meter may
 *  be dark until the sound has got going from there, but must not show
 *  another song, not even for a moment. */
static bool settling, inPlace;
static double place;
static void jump(double to) {
    settling = true;
    inPlace = isnan(to);
    place = inPlace ? last : to;
}
static id lastItem;
static int polls, active;
static double worstGap;
static int joins;
/** Silence the next join alone may have, after a late edit; never a song cut
 *  short. Every other join is held to [most] at the end of main. */
static double mayWait;

static NSString *nameOf(AVPlayerItem *item) { return ((AVURLAsset *)item.asset).URL.lastPathComponent; }
static int bandOf(AVPlayerItem *item) {
    NSString *name = nameOf(item);
    return [name hasPrefix:@"0"] ? 1 : [name isEqual:@"2.wav"] ? 3 : 2;
}
static NSDictionary *meter(void) {
    return call(@"mai_an/audio_effects", @"punchMeter", @{@"windowMs": @60});
}

static NSData *samples(NSString *name);

/** Where the songs just follow on, the meter must say what the same Punch,
 *  run by hand on them joined together, says of the same moment. */
static NSArray *joinedSongs;
static int compared, others;
static void compare(NSDictionary *m, NSString *name, double t, double after) {
    static MaianPunch p;
    static NSMutableData *joined;
    static long done;
    enum { HAND = 1000000 };
    if (!joined) {
        joined = [NSMutableData data];
        for (NSString *song in joinedSongs) [joined appendData:samples(song)];
        MaianPunchPrepare(&p, 48000, 2);
        p.source = HAND;
        MaianPunchRefresh(&p);
    }
    double start = [joinedSongs indexOfObject:name] * 1.2, now = start + after;
    // A little past the moment, so its last readings are there.
    for (long to = MIN((long)((now + 0.02) * 48000), (long)joined.length / 8); done < to; done += 64) {
        float x[128];
        memcpy(x, (float *)joined.bytes + done * 2, sizeof(x));
        MaianPunchProcess(&p, x, 64, done);
    }
    // The plugin looked at the clock between [t] and [after].
    bool same = [MaianPunchMeter(60, HAND, start + t, NAN) isEqual:m] || [MaianPunchMeter(60, HAND, now, NAN) isEqual:m];
    compared++;
    if (!same) others++;
}

static void turn(void) {
    static double clock, length;
    static uint64_t clockAt;
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.004]];
    AVPlayerItem *item = heard.currentItem;
    CMTimebaseRef timebase = item.timebase;
    if (!item || !timebase) return;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    double t = CMTimeGetSeconds(CMTimebaseGetTime(timebase)), rate = CMTimebaseGetRate(timebase);
    double song = CMTimeGetSeconds(item.duration);
    NSDictionary *m = meter();
    double after = CMTimeGetSeconds(CMTimebaseGetTime(timebase));
    bool on = [m[@"active"] boolValue];
    static uint64_t lastAt;
    double ran = (now - lastAt) / 1e9;
    static id seen;
    bool ranOn = item == seen && fabs(t - last - ran) < 0.02;
    CHECK(settling || item != seen || last < 0.02 || last > song - 0.05 || fabs(t - last - ran) < 0.05, "%s was interrupted at %.3f s, for %.0f ms",
          nameOf(item).UTF8String, last, (last + ran - t) * 1000);
    // A queue edit stops the sound a moment later, and it goes on from there.
    if (settling && inPlace && rate == 0 && item == seen) place = fmax(place, CMTimeGetSeconds(item.currentTime));
    seen = item;
    lastAt = now;
    last = t;
    if (rate == 0) return;
    if (settling) {
        if (ranOn && t > place + 0.13 && t < place + 0.6) settling = false;
        lastItem = nil;
    } else {
        // Silence between the end of a song and the start of the next.
        if (lastItem && lastItem != item) {
            double gap = (now - clockAt) / 1e6 - (length - clock + t) * 1000;
            if (gap < 0 || gap > mayWait) worstGap = fmax(worstGap, fabs(gap));
            mayWait = 0;
            joins++;
            printf("  %s to %s: %+.1f ms\n", nameOf(lastItem).UTF8String, nameOf(item).UTF8String, gap);
        }
        lastItem = item;
        clock = t;
        clockAt = now;
        length = song;
        polls++;
        active += on;
    }
    if (!on) {
        CHECK(settling || t < 0.13 || t > song - 0.03, "no reading at %.3f s of %s", t, nameOf(item).UTF8String);
        return;
    }
    int top = 0;
    NSArray *levels = m[@"levels"];
    for (int b = 1; b < (int)levels.count; b++) if ([levels[b] doubleValue] > [levels[top] doubleValue]) top = b;
    double level = [levels[top] doubleValue];
    if (settling) {
        CHECK(top == bandOf(item), "after a jump to %.3f s of %s the meter shows band %d", place, nameOf(item).UTF8String, top);
        return;
    }
    if (joinedSongs) compare(m, nameOf(item), t, after);
    // At a join the last song's level takes a moment to fall.
    if (t > 0.4) CHECK(top == bandOf(item), "at %.3f s of %s the meter shows band %d", t, nameOf(item).UTF8String, top);
    // Its own quiet and loud halves, at the right moment.
    if (t > 0.3 && t < song / 2 - 0.04) CHECK(level < -20, "%.3f s of %s is quiet, the meter says %.1f dB", t, nameOf(item).UTF8String, level);
    if (t > song / 2 + 0.06 && t < song - 0.04) CHECK(level > -20, "%.3f s of %s is loud, the meter says %.1f dB", t, nameOf(item).UTF8String, level);
}

static void hearFor(double seconds) {
    uint64_t end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)(seconds * 1e9);
    while (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < end) turn();
}
static void until(NSString *what, BOOL (^condition)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:12];
    while (!condition() && deadline.timeIntervalSinceNow > 0) turn();
    CHECK(condition(), "timed out waiting for %s", what.UTF8String);
}
static double at(void) { return CMTimeGetSeconds(heard.currentItem.currentTime); }
static void hear(NSString *song, double seconds) {
    until([NSString stringWithFormat:@"%.1f s of %@", seconds, song], ^BOOL{
        return [nameOf(heard.currentItem) isEqual:song] && at() >= seconds;
    });
}
/** [hear] is content with a clock that has not jumped yet. */
static void land(void) { until(@"the sound to go on", ^BOOL{ return !settling; }); }
static void finish(void) {
    until(@"the end", ^BOOL{ return heard.timeControlStatus == AVPlayerTimeControlStatusPaused; });
    hearFor(0.2);
}

// ── A queue ──────────────────────────────────────────────────────────────

static NSString *folder, *base;
static NSArray *order(NSUInteger n) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < n; i++) [all addObject:@(i)];
    return all;
}
static NSDictionary *source(NSString *name) {
    static int number;
    bool stream = [name hasPrefix:@"http:"];
    NSString *file = stream ? [name substringFromIndex:5] : name;
    NSString *url = stream ? [base stringByAppendingString:file]
        : [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:file]].absoluteString;
    return @{@"type": @"progressive", @"id": [NSString stringWithFormat:@"%d", number++], @"uri": url,
             @"headers": NSNull.null, @"options": NSNull.null};
}
static NSArray *sources(NSArray *names) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in names) [all addObject:source(name)];
    return all;
}

static AudioPlayer *newPlayer(NSString *name, NSArray *songs) {
    call(@"com.ryanheise.just_audio.methods", @"init",
         @{@"id": name, @"audioLoadConfiguration": NSNull.null, @"useLazyPreparation": @YES});
    AudioPlayer *audio = [(NSObject *)plugin valueForKey:@"_players"][name];
    onPlayer(name, @"load", @{@"audioSource": @{@"type": @"concatenating", @"id": @"queue", @"children": sources(songs),
                                                @"shuffleOrder": order(songs.count), @"useLazyPreparation": @YES},
                              @"initialIndex": @0, @"initialPosition": NSNull.null});
    audio.player.volume = 0.0005; // should capture.m ever miss
    return audio;
}
static void start(NSArray *songs) {
    heard = newPlayer(@"probe", songs).player;
    until(@"ready", ^BOOL{ return heard.currentItem.status == AVPlayerItemStatusReadyToPlay; });
    jump(0);
    onPlayer(@"probe", @"play", @{});
}
static void seekTo(double seconds, int index) {
    jump(seconds);
    onPlayer(@"probe", @"seek", @{@"index": @(index), @"position": @((long long)(seconds * 1e6))});
}

static NSData *samples(NSString *name) {
    NSData *file = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:name]];
    return [file subdataWithRange:NSMakeRange(44, file.length - 44)];
}

/** The effects run by hand on songs of one format, joined, against what the
 *  tap gave from the [n]th start on: the same numbers, in the same order. */
static void checkGiven(int n, NSArray *songs, double rate, EqualizerState *s) {
    NSMutableData *joined = [NSMutableData data];
    for (NSString *name in songs) [joined appendData:samples(name)];
    [joined increaseLengthBy:960 * 8]; // what is still in the look-ahead
    long frames = joined.length / 8;
    if (!s->channels) configure(s, 4096, rate, 2);
    else startStream(s);
    float *x = joined.mutableBytes;
    MaianPunchRefresh(&s->punch);
    for (long i = 0; i < frames; i += 4096) {
        unsigned size = (unsigned)MIN(4096, frames - i);
        MaianPunchProcess(&s->punch, x + i * 2, (int)size, INT64_MIN);
        equalize(s, x + i * 2, size);
    }
    CHECK(n < startCount && starts[n].rate == rate, "stream %d did not start at %.0f Hz", n, rate);
    if (n >= startCount) return;
    long from = starts[n].at, same = 0;
    CHECK(from + frames <= givenCount, "the tap gave %ld frames of %ld", givenCount - from, frames);
    while (same < frames && from + same < givenCount && given[from + same] == x[same * 2]) same++;
    CHECK(same == frames, "the tap's sound is another from frame %ld of %ld", same, frames);
    if (same == frames) printf("  %ld frames from the tap, all as they should be\n", frames);
}

/** The output itself: [ends] songs heard to their last 20 ms, and the longest silence. */
static void checkHeard(int ends, double mostSilence) {
    long n;
    float *x = CapturedAudio(&n);
    int marks = 0;
    long first = -1, last = -1, run = -1, loud = -1;
    double silence = 0;
    AudioObjectPropertyAddress where = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0};
    AudioDeviceID device;
    UInt32 size = sizeof(device);
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &where, 0, NULL, &size, &device);
    Float64 rate;
    size = sizeof(rate);
    where.mSelector = kAudioDevicePropertyNominalSampleRate;
    AudioObjectGetPropertyData(device, &where, 0, NULL, &size, &rate);
    for (long i = 0; i < n; i++) {
        double v = fabs(x[i]) / 0.0005;
        if (v > 0.65) {
            if (loud < 0 || i - loud > rate / 100) run = i;
            loud = i;
        }
        // The end of a mark: how long was it?
        if (loud >= 0 && run >= 0 && (i - loud > rate / 100 || i == n - 1)) {
            double ms = (loud - run + 1) * 1000 / rate;
            CHECK(ms > 18 && ms < 21, "the last 20 ms of a song were %.1f ms", ms);
            marks++;
            run = -1;
        }
        if (v > 1e-3) {
            if (first < 0) first = i;
            else silence = fmax(silence, (i - last - 1) * 1000 / rate);
            last = i;
        }
    }
    printf("  heard %.4f s, %d endings whole, longest silence %.1f ms\n", (last - first + 1) / rate, marks, silence);
    CHECK(marks == ends, "%d of %d endings heard", marks, ends);
    CHECK(silence <= mostSilence, "%.1f ms of silence", silence);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        NSString *name = @(argv[1]);
        folder = @(argv[2]);
        base = @(argv[3]);
        given = calloc(ROOM, sizeof(float));
        handlers = [NSMutableDictionary dictionary];
        [JustAudioPlugin registerWithRegistrar:(id)[Registrar new]];
        printf("%s\n", argv[1]);
        NSArray *three = @[@"0.wav", @"1.wav", @"2.wav"];
        NSDictionary *punch = @{@"enabled": @YES, @"crossoversHz": @[@120, @500, @3000], @"amounts": @[@0.9, @0.5, @0.2, @0.05]};
        effects(@"punchSet", punch);
        EqualizerState *hand = calloc(1, sizeof(EqualizerState)), *other = calloc(1, sizeof(EqualizerState));
        double most = 3;

        if ([name isEqual:@"plain"]) {
            // All off, so there is no meter to look at.
            effects(@"punchSet", @{@"enabled": @NO});
            heard = newPlayer(@"probe", three).player;
            onPlayer(@"probe", @"play", @{});
            NSDate *end = [NSDate dateWithTimeIntervalSinceNow:9];
            do [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
            while ((heard.timeControlStatus != AVPlayerTimeControlStatusPaused || ![nameOf(heard.currentItem) isEqual:@"2.wav"]) && end.timeIntervalSinceNow > 0);
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
            checkGiven(0, three, 48000, hand);
            checkHeard(3, 2);
        } else if ([name isEqual:@"effects"] || [name isEqual:@"loud"]) {
            if ([name isEqual:@"loud"]) { // headroom and both limiters at work across the joins
                NSMutableDictionary *p = [punch mutableCopy];
                p[@"outputDb"] = @9;
                p[@"headroomDb"] = @6;
                effects(@"punchSet", p);
            }
            effects(@"setGains", @[@0, @0, @0, @4, @2, @6, @0, @3, @5, @0]);
            joinedSongs = three;
            start(three);
            hear(@"0.wav", 1.1);
            double before = [meter()[@"headroom"] doubleValue];
            hear(@"1.wav", 0.15);
            double after = [meter()[@"headroom"] doubleValue];
            finish();
            checkGiven(0, three, 48000, hand);
            if ([name isEqual:@"loud"]) {
                printf("  headroom %.2f dB at the end of one song, %.2f dB into the next\n", before, after);
                CHECK(before < -1 && after < -1, "headroom started over");
            }
        } else if ([name hasPrefix:@"mixed"]) {
            // Another sample rate can't share: as it was, only not worse.
            // No gains, so that each song can be told from what is heard.
            effects(@"punchSet", @{@"enabled": @YES, @"crossoversHz": @[@120, @500, @3000], @"amounts": @[@0, @0, @0, @0], @"headroomDb": @0});
            // Nor may the song before be disturbed, when a stream turns out to be one.
            most = 600;
            start([name isEqual:@"mixed"] ? @[@"0.wav", @"other.wav", @"2.wav"] : @[@"http:0.wav", @"http:other.wav", @"http:2.wav"]);
            hear(@"2.wav", 0.5);
            finish();
            checkGiven(0, @[@"0.wav"], 48000, hand);
            checkGiven(1, @[@"other.wav"], 44100, other);
            checkGiven(2, @[@"2.wav"], 48000, hand);
            checkHeard(3, most);
        } else if ([name hasPrefix:@"aac"]) {
            // The tap's last 20 ms come after the song's own end. AVPlayer may
            // have stopped by then after ffmpeg's AAC, not after Apple's.
            effects(@"punchSet", @{@"enabled": @YES, @"crossoversHz": @[@120, @500, @3000], @"amounts": @[@0, @0, @0, @0], @"headroomDb": @0});
            bool atEnd = [name isEqual:@"aac-end"];
            most = 30; // by the clock: 25 with no tap too, and none of it is heard
            start(atEnd ? @[@"ffmpeg.m4a"] : @[@"ffmpeg.m4a", @"ffmpeg.m4a", @"apple.m4a"]);
            if (!atEnd) hear(@"apple.m4a", 0.5);
            finish();
            // Is it the effects that lose it, or the player?
            long from = givenCount, to = 0;
            for (long i = 0; i < givenCount; i++) if (fabsf(given[i]) > 0.65) {
                if (i - to > 441) from = i;
                to = i;
            }
            double ms = (to - from + 1) / 44.1;
            printf("  the tap gave %.1f ms of the last 20\n", ms);
            CHECK(ms > 18 && ms < 21, "the effects lost some of the end");
            checkHeard(atEnd ? 1 : 3, 3);
        } else if ([name isEqual:@"streams"] || [name isEqual:@"to-stream"] || [name isEqual:@"from-stream"]) {
            // The tap has to be on a stream before it is known what it is.
            joinedSongs = three;
            start([name isEqual:@"streams"] ? @[@"http:0.wav", @"http:1.wav", @"http:2.wav"] :
                  [name isEqual:@"to-stream"] ? @[@"0.wav", @"1.wav", @"http:2.wav"] : @[@"0.wav", @"http:1.wav", @"2.wav"]);
            hear(@"2.wav", 0.5);
            finish();
            checkGiven(0, three, 48000, hand);
        } else if ([name isEqual:@"stall"]) {
            start(@[@"http:stall.mp3"]);
            until(@"the stall", ^BOOL{
                if (heard.timeControlStatus != AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate || at() < 0.5) return NO;
                jump(NAN);
                return YES;
            });
            printf("  stalled at %.2f s, rate %.0f\n", at(), heard.rate);
            CHECK(heard.rate != 0, "not a stall");
            for (int i = 0; i < 5; i++) {
                hearFor(0.1);
                CHECK(![meter()[@"active"] boolValue], "the meter is live while the song is stalled");
            }
            double stalled = at();
            jump(NAN);
            [NSData dataWithContentsOfURL:[NSURL URLWithString:[base stringByAppendingString:@"go"]]];
            until(@"the rest", ^BOOL{ return at() > stalled + 1 && !settling; });
            CHECK([meter()[@"active"] boolValue], "the meter did not come back");
        } else if ([name isEqual:@"skip"]) {
            start(three);
            hear(@"0.wav", 0.8);
            seekTo(0, 2);
            hear(@"2.wav", 0.7);
            seekTo(0, 0); // back
            hear(@"0.wav", 0.4);
            seekTo(0, 1);
            hear(@"2.wav", 0.5);
            most = 3;
        } else if ([name isEqual:@"seek"]) {
            start(three);
            hear(@"0.wav", 0.9);
            seekTo(0.1, 0);
            land(); // two seeks at once are another matter
            hear(@"0.wav", 0.4);
            seekTo(1.0, 0);
            hear(@"1.wav", 0.8);
        } else if ([name isEqual:@"pause"]) {
            start(three);
            hear(@"0.wav", 0.9);
            jump(NAN);
            onPlayer(@"probe", @"pause", @{});
            for (int i = 0; i < 4; i++) {
                hearFor(0.1);
                CHECK(![meter()[@"active"] boolValue], "the meter is live while paused");
            }
            jump(NAN);
            onPlayer(@"probe", @"play", @{});
            hear(@"1.wav", 0.8);
        } else if ([name isEqual:@"repeat-one"]) {
            start(@[@"0.wav", @"1.wav"]);
            jump(NAN);
            onPlayer(@"probe", @"setLoopMode", @{@"loopMode": @1});
            for (int i = 0; i < 3; i++) {
                id item = heard.currentItem;
                until(@"the repeat", ^BOOL{ return heard.currentItem != item && at() > 0.5; });
                CHECK([nameOf(heard.currentItem) isEqual:@"0.wav"], "another song");
            }
        } else if ([name isEqual:@"repeat-all"]) {
            start(@[@"0.wav", @"1.wav"]);
            jump(NAN);
            onPlayer(@"probe", @"setLoopMode", @{@"loopMode": @2});
            hear(@"1.wav", 0.5);
            hear(@"0.wav", 0.5);
            hear(@"1.wav", 0.5);
            hear(@"0.wav", 0.5);
        } else if ([name hasSuffix:@"edit"]) {
            // An edit makes AVPlayer start the song over from where it is. In
            // the last second of a song it may also leave a gap before the
            // next, now and then with no tap either; the rest must be right.
            NSString *first = [name isEqual:@"edit"] ? @"0long.wav" : @"0.wav";
            effects(@"punchSet", @{@"enabled": @YES, @"crossoversHz": @[@120, @500, @3000], @"amounts": @[@0, @0, @0, @0], @"headroomDb": @0});
            start(@[first, @"1.wav", @"2.wav"]);
            hear(first, 0.3);
            jump(NAN);
            onPlayer(@"probe", @"concatenatingRemoveRange", @{@"id": @"queue", @"startIndex": @1, @"endIndex": @2, @"shuffleOrder": order(2)});
            hear(first, 0.8);
            jump(NAN);
            onPlayer(@"probe", @"concatenatingInsertAll", @{@"id": @"queue", @"index": @1, @"children": sources(@[@"1.wav"]), @"shuffleOrder": order(3)});
            if ([name isEqual:@"late-edit"]) mayWait = 600;
            hear(@"1.wav", 0.5);
            hear(@"2.wav", 0.8);
            CHECK(joins == 2, "%d of 2 joins measured", joins);
            finish();
            checkHeard(3, 600);
        } else if ([name isEqual:@"teardown"]) {
            start(three);
            hear(@"0.wav", 0.9);
            call(@"com.ryanheise.just_audio.methods", @"disposePlayer", @{@"id": @"probe"});
            CHECK(![meter()[@"active"] boolValue], "a reading without a player");
            // The next player, from the same place: nothing of the one before.
            jump(0);
            start(@[@"2.wav", @"1.wav"]);
            seekTo(0.7, 0);
            hear(@"1.wav", 0.8);
        } else if ([name isEqual:@"two-players"]) {
            // The app has one. Should there be two, each has its own sound.
            start(three);
            AudioPlayer *second = newPlayer(@"second", @[@"2.wav", @"1.wav"]);
            hear(@"0.wav", 0.5);
            AVAudioMix *one = heard.currentItem.audioMix, *two = second.player.currentItem.audioMix;
            CHECK(one.inputParameters.firstObject.audioTapProcessor != two.inputParameters.firstObject.audioTapProcessor, "two players share a tap");
            hear(@"0.wav", 0.8);
            onPlayer(@"probe", @"pause", @{});
            jump(0);
            heard = second.player;
            onPlayer(@"second", @"play", @{});
            hear(@"1.wav", 0.8);
        } else return 2;

        if (compared) {
            printf("  %d of %d readings are those of Punch run by hand\n", compared - others, compared);
            CHECK(others * 50 <= compared, "%d readings of another moment", others); // a busy lock drops a few
        }
        CHECK(worstGap <= most, "%.1f ms between songs", worstGap);
        if (polls) {
            printf("  a reading in %d of %d looks, none of them wrong unless said above; %d taps made\n", active, polls, tapsMade);
            CHECK(active > polls / 2, "mostly no reading");
        }
        call(@"com.ryanheise.just_audio.methods", @"disposeAllPlayers", @{});
        if (failures) printf("  %d failures\n", failures);
        return failures != 0;
    }
}
