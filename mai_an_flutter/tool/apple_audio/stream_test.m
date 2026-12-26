#import "include/just_audio/AudioPlayer.h"
#import "include/just_audio/JustAudioPlugin.h"
#import <MediaToolbox/MediaToolbox.h>
#include <stdatomic.h>

// The simulator binary links the production plugin. Only the tap factory in
// MaianEqualizer.o is redirected here so we can sample precisely the buffers
// that its process callback returns to AVPlayer's renderer, even muted.
static MTAudioProcessingTapCallbacks dsp;
static bool floatPCM;
static _Atomic(float) peak;
static atomic_uint blocks;
/// How far into the item the tap has worked.
static _Atomic(double) reached;
/// When (on the item's clock) the sound given to the renderer last rose
/// from the quiet tone to the loud one.
static _Atomic(double) rose;

static CMTimeRange sourceRange;
OSStatus ProbeSourceAudio(MTAudioProcessingTapRef tap, CMItemCount n, AudioBufferList *audio,
                          MTAudioProcessingTapFlags *flags, CMTimeRange *range, CMItemCount *got) {
    OSStatus status = MTAudioProcessingTapGetSourceAudio(tap, n, audio, flags, &sourceRange, got);
    if (range) *range = sourceRange;
    if (CMTIME_IS_NUMERIC(sourceRange.start)) atomic_store(&reached, CMTimeGetSeconds(CMTimeRangeGetEnd(sourceRange)));
    return status;
}

static void prepare(MTAudioProcessingTapRef tap, CMItemCount n, const AudioStreamBasicDescription *f) {
    floatPCM = (f->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    assert(f->mBitsPerChannel == (floatPCM ? 32 : 16));
    dsp.prepare(tap, n, f);
}

static void process(MTAudioProcessingTapRef tap, CMItemCount n, MTAudioProcessingTapFlags flags,
                    AudioBufferList *audio, CMItemCount *frames, MTAudioProcessingTapFlags *out) {
    dsp.process(tap, n, flags, audio, frames, out);
    if (*frames < 64) return;
    AudioBuffer buffer = audio->mBuffers[0];
    float max = 0;
    static size_t quiet;
    for (size_t i = 0; i < *frames; i++) {
        size_t j = i * buffer.mNumberChannels;
        float x = floatPCM ? ((float *)buffer.mData)[j] : ((int16_t *)buffer.mData)[j] / 32768.f;
        max = fmaxf(max, fabsf(x));
        if (fabsf(x) < 0.05f) quiet++;
        else {
            // A loud tone is never this low for as long as a tenth of a second.
            if (quiet > 4800) atomic_store(&rose, CMTimeGetSeconds(sourceRange.start) + i / 48000.);
            quiet = 0;
        }
    }
    atomic_store(&peak, max);
    atomic_fetch_add(&blocks, 1);
}

OSStatus ProbeCreateTap(CFAllocatorRef allocator, const MTAudioProcessingTapCallbacks *callbacks,
                        MTAudioProcessingTapCreationFlags flags, MTAudioProcessingTapRef *out) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ dsp = *callbacks; });
    MTAudioProcessingTapCallbacks probe = dsp;
    probe.prepare = prepare;
    probe.process = process;
    return MTAudioProcessingTapCreate(allocator, &probe, flags, out);
}

// Run the same Flutter method handlers as the app without a UI or Dart VM.
@interface Messenger : NSObject
@property(nonatomic, strong) NSMutableDictionary<NSString *, FlutterBinaryMessageHandler> *handlers;
@property(nonatomic, strong) id plugin;
@end
@implementation Messenger
- (id)messenger { return self; }
- (FlutterBinaryMessengerConnection)setMessageHandlerOnChannel:(NSString *)name
                                         binaryMessageHandler:(FlutterBinaryMessageHandler)handler {
    self.handlers[name] = handler;
    return 1;
}
- (void)cleanUpConnection:(FlutterBinaryMessengerConnection)connection {}
- (void)addMethodCallDelegate:(id)delegate channel:(FlutterMethodChannel *)channel {
    self.plugin = delegate;
    [channel setMethodCallHandler:^(FlutterMethodCall *call, FlutterResult result) {
        [delegate handleMethodCall:call result:result];
    }];
}
- (void)call:(NSString *)name method:(NSString *)method args:(id)args reply:(FlutterResult)reply {
    FlutterStandardMethodCodec *codec = FlutterStandardMethodCodec.sharedInstance;
    assert(self.handlers[name]);
    self.handlers[name]([codec encodeMethodCall:[FlutterMethodCall methodCallWithMethodName:method arguments:args]],
                        ^(NSData *data) {
        id result = [codec decodeEnvelope:data];
        if (reply) reply(result);
        else assert(![result isKindOfClass:FlutterError.class]);
    });
}
@end

static void until(NSString *description, BOOL (^condition)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15];
    while (!condition() && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    if (!condition()) {
        NSLog(@"Timed out waiting for %@ (blocks=%u, peak=%.4f)", description, atomic_load(&blocks), atomic_load(&peak));
        exit(1);
    }
}

static void expectPeak(NSString *stage, double db) {
    unsigned start = atomic_load(&blocks);
    until(stage, ^BOOL{
        return atomic_load(&blocks) > start + 2 && fabs(20 * log10(atomic_load(&peak)) - db) < 0.2;
    });
    NSLog(@"%@: %.2f dBFS", stage, 20 * log10(atomic_load(&peak)));
}

/// The meter against what is heard. The tone rises 20 dB once a second. The
/// tap gives that rise to the renderer some 400 ms before the player's clock
/// gets there; the meter must show it when the clock does. (The sound's own
/// rise is the measure, not the file's: AVFoundation can land a quarter of a
/// second off when it seeks in a FLAC without a seek table.)
static void expectMeterOnTime(Messenger *messenger, NSString *effects, AVPlayer *player) {
    double most = -1, least = 1, before = 0, lead = 0;
    unsigned rises = 0;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
    while (rises < 4 && deadline.timeIntervalSinceNow > 0) {
        __block NSDictionary *m;
        double t = CMTimeGetSeconds(player.currentItem.currentTime);
        [messenger call:effects method:@"punchMeter" args:@{@"windowMs": @45} reply:^(id r) { m = r; }];
        assert([m[@"levels"] count] == [m[@"bands"] count] && [m[@"averages"] count] == [m[@"bands"] count]);
        if ([m[@"active"] boolValue]) {
            double level = [m[@"levels"][0] doubleValue];
            if (before < -35 && level >= -35) {
                double late = t - atomic_load(&rose);
                most = fmax(most, late);
                least = fmin(least, late);
                rises++;
            }
            before = level;
        }
        lead = fmax(lead, atomic_load(&reached) - t);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.003]];
    }
    NSLog(@"Meter: %u rises shown %+.0f to %+.0f ms from the sound's own; the tap was up to %.0f ms ahead",
          rises, least * 1000, most * 1000, lead * 1000);
    // The level is read 20 ms ahead of the sound, for the look-ahead.
    assert(rises == 4 && least > -0.03 && most < 0.02 && lead > 0.1);
}

static NSDictionary *source(NSString *url) {
    return @{@"audioSource": @{@"type": @"progressive", @"id": @"music", @"uri": url,
                               @"headers": NSNull.null, @"options": NSNull.null},
             @"initialIndex": @0, @"initialPosition": NSNull.null};
}

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        NSString *base = @(argv[1]);
        Messenger *messenger = [Messenger new];
        messenger.handlers = [NSMutableDictionary dictionary];
        [JustAudioPlugin registerWithRegistrar:(id)messenger];
        // As the app makes it, so the meter's side of the plugin knows it.
        [messenger call:@"com.ryanheise.just_audio.methods" method:@"init"
                   args:@{@"id": @"probe", @"audioLoadConfiguration": NSNull.null, @"useLazyPreparation": @YES} reply:nil];
        AudioPlayer *audio = [messenger.plugin valueForKey:@"_players"][@"probe"];
        assert(audio);
        NSString *player = @"com.ryanheise.just_audio.methods.probe";
        NSString *effects = @"mai_an/audio_effects";
        void (^call)(NSString *, id) = ^(NSString *method, id args) {
            [messenger call:player method:method args:args reply:nil];
        };
        void (^set)(NSString *, id) = ^(NSString *method, id args) {
            [messenger call:effects method:method args:args reply:nil];
        };
        __block id failed;
        [messenger call:player method:@"load" args:source([base stringByAppendingString:@"/id/missing"])
                  reply:^(id r) { failed = r; }];
        until(@"failed stream", ^BOOL{ return failed != nil; });
        assert([failed isKindOfClass:FlutterError.class]);

        __block FlutterError *cancelled;
        [messenger call:player method:@"load" args:source([base stringByAppendingString:@"/id/slow"])
                  reply:^(id r) { cancelled = r; }];
        __block id loaded;
        [messenger call:player method:@"load" args:source([base stringByAppendingString:@"/id/music"])
                  reply:^(id r) { loaded = r; }];
        audio.player.muted = YES;
        call(@"play", @{});
        until(@"ready", ^BOOL{ return loaded != nil; });
        assert([loaded isKindOfClass:NSDictionary.class]);
        expectPeak(@"Dry stream", -18.06);
        AVPlayerItem *item = audio.player.currentItem;
        AVAudioMix *mix = item.audioMix;
        assert(mix && CMTimeGetSeconds(item.duration) > 100);
        set(@"setGains", @[@0,@0,@0,@0,@0,@6,@0,@0,@0,@0]);
        expectPeak(@"1 kHz EQ", -12.06);
        set(@"setBoostDb", @3);
        expectPeak(@"EQ + boost", -9.06);
        set(@"setGains", @[@0,@0,@0,@0,@0,@0,@0,@0,@0,@0]);
        expectPeak(@"Boost alone", -15.06);
        set(@"setBoostDb", @0);
        NSDictionary *punch = @{@"enabled":@YES, @"crossoversHz":@[], @"amounts":@[@1],
                                @"outputDb":@6, @"ceilingDb":@(-24)};
        set(@"punchSet", punch);
        expectPeak(@"Punch limiter", -24);
        __block BOOL sought = NO;
        [messenger call:player method:@"seek" args:@{@"index":@0, @"position":@95000000}
                  reply:^(id r) { sought = [r isKindOfClass:NSDictionary.class]; }];
        until(@"seek across unfetched data", ^BOOL{ return sought && CMTimeGetSeconds(item.currentTime) >= 94.9; });
        expectPeak(@"Punch after seek", -24);
        NSDictionary *(^meter)(void) = ^{
            __block NSDictionary *m;
            [messenger call:effects method:@"punchMeter" args:@{@"windowMs": @60} reply:^(id r) { m = r; }];
            return m;
        };
        until(@"meter", ^BOOL{ return [meter()[@"active"] boolValue]; });
        call(@"pause", @{});
        assert(audio.player.rate == 0);
        assert(![meter()[@"active"] boolValue]); // nothing is heard
        call(@"play", @{});
        expectPeak(@"Punch after resume", -24);
        NSMutableDictionary *off = [punch mutableCopy];
        off[@"enabled"] = @NO;
        set(@"punchSet", off);
        expectPeak(@"Bypass", -18.06);
        // At the end the dry tone alternates between -38 and -18 dBFS. With
        // no output trim, only transient expansion can exceed the dry peak.
        set(@"punchSet", @{@"enabled":@YES, @"crossoversHz":@[], @"amounts":@[@1],
                           @"outputDb":@0, @"attackMs":@1, @"smoothMs":@1});
        call(@"seek", @{@"index":@0, @"position":@110000000});
        until(@"Punch expands a rise", ^BOOL{
            return CMTimeGetSeconds(item.currentTime) >= 110 && 20 * log10(atomic_load(&peak)) > -14;
        });
        NSLog(@"Punch transient: %.2f dBFS", 20 * log10(atomic_load(&peak)));
        expectMeterOnTime(messenger, effects, audio.player);
        assert(audio.player.currentItem == item && item.audioMix == mix);
        assert([cancelled isKindOfClass:FlutterError.class] && [[cancelled code] isEqualToString:@"10000000"]);
        call(@"pause", @{});
        __block FlutterError *disposed;
        [messenger call:player method:@"load" args:source([base stringByAppendingString:@"/id/slow"])
                  reply:^(id r) { disposed = r; }];
        [audio dispose:NO];
        assert([disposed isKindOfClass:FlutterError.class] && [[disposed code] isEqualToString:@"10000000"]);
    }
}
