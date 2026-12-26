// Punch between Dart and the iPhone's engine: the plugin's own iOS channel
// handler (JustAudioPlugin.m) and the real tap, on a sound made here.
// AVAssetReader runs the tap over the whole file at once, so only the
// player and its clock are stand-ins; nothing is played.
// It uses no engine function directly, so it also builds against older
// sources (SRC in test_bridge.sh) and shows what they answer.
#import <AVFoundation/AVFoundation.h>
#import <FlutterMacOS/FlutterMacOS.h>
#import "include/just_audio/AudioPlayer.h"
#import "MaianEqualizer.h"
#include <TargetConditionals.h>
#undef TARGET_OS_IOS
#define TARGET_OS_IOS 1
#import "JustAudioPlugin.m"

enum { RATE = 48000, SECONDS = 2 };
static NSMutableDictionary<NSString *, FlutterMethodCallHandler> *handlers;
static int failed;

static void check(bool ok, NSString *what) {
    printf("%s  %s\n", ok ? "ok  " : "FAIL", what.UTF8String);
    if (!ok) failed++;
}

NSObject *const FlutterMethodNotImplemented = @"not implemented";
@implementation FlutterMethodCall
@end
@implementation FlutterError
+ (instancetype)errorWithCode:(NSString *)code message:(NSString *)message details:(id)details {
    FlutterError *e = [self new];
    e.code = code;
    return e;
}
@end
@implementation FlutterMethodChannel {
    NSString *_name;
}
+ (instancetype)methodChannelWithName:(NSString *)name binaryMessenger:(id)messenger {
    FlutterMethodChannel *c = [self new];
    c->_name = name;
    return c;
}
- (void)setMethodCallHandler:(FlutterMethodCallHandler)handler { handlers[_name] = handler; }
@end

@interface Registrar : NSObject <FlutterPluginRegistrar>
@property(nonatomic, strong) id plugin;
@end
@implementation Registrar
- (id)messenger { return self; }
- (void)addMethodCallDelegate:(id)delegate channel:(FlutterMethodChannel *)channel { self.plugin = delegate; }
@end

/** The song, and where the listener is in it. */
@interface HeardItem : AVPlayerItem
@property(nonatomic) double heard;
@end
@implementation HeardItem
- (CMTime)currentTime { return CMTimeMakeWithSeconds(self.heard, RATE); }
@end

/** What the meter asks an AVQueuePlayer. */
@interface FakeQueue : NSObject
@property(nonatomic, strong) AVPlayerItem *currentItem;
@property(nonatomic) float rate;
@property(nonatomic) AVPlayerTimeControlStatus timeControlStatus;
@end
@implementation FakeQueue
- (CMTime)currentTime { return self.currentItem.currentTime; }
@end
static FakeQueue *queue;
@implementation AudioPlayer
- (instancetype)initWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar playerId:(NSString *)idParam
                loadConfiguration:(NSDictionary *)loadConfiguration useLazyPreparation:(BOOL)useLazyPreparation {
    return [super init];
}
- (AVQueuePlayer *)player { return (id)queue; }
- (float)speed { return 1; }
- (void)dispose:(BOOL)calledFromDealloc {}
@end

static id call(NSString *method, id args) {
    FlutterMethodCall *c = [FlutterMethodCall new];
    c.method = method;
    c.arguments = args;
    __block id answer;
    handlers[@"mai_an/audio_effects"](c, ^(id r) { answer = r; });
    return answer;
}
static NSDictionary *meterAt(double seconds) {
    ((HeardItem *)queue.currentItem).heard = seconds;
    return call(@"punchMeter", @{@"windowMs": @45});
}
static double at(NSDictionary *m, NSString *key, NSUInteger band) {
    NSArray *list = m[key];
    return band < list.count ? [list[band] doubleValue] : NAN;
}

/** Runs the item's tap over all of its sound, as the player does ahead of
 *  the listener. */
static void render(AVPlayerItem *item) {
    AVAssetReader *r = [[AVAssetReader alloc] initWithAsset:item.asset error:nil];
    AVAssetReaderAudioMixOutput *output = [[AVAssetReaderAudioMixOutput alloc]
        initWithAudioTracks:[item.asset tracksWithMediaType:AVMediaTypeAudio]
              audioSettings:@{AVFormatIDKey: @(kAudioFormatLinearPCM)}];
    output.audioMix = item.audioMix;
    [r addOutput:output];
    BOOL started = [r startReading];
    assert(started);
    CMSampleBufferRef sample;
    while ((sample = [output copyNextSampleBuffer])) CFRelease(sample);
    assert(r.status == AVAssetReaderStatusCompleted);
}

/** A 1 kHz tone at 0.01, and at [loud] while [on] says so. */
static NSURL *sound(NSString *name, float loud, bool (^on)(double t)) {
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:RATE channels:2];
    AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:RATE * SECONDS];
    b.frameLength = b.frameCapacity;
    for (int i = 0; i < RATE * SECONDS; i++) {
        float x = (on((double)i / RATE) ? loud : 0.01f) * (float)sin(2 * M_PI * 1000 * i / RATE);
        for (int c = 0; c < 2; c++) b.floatChannelData[c][i] = x;
    }
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
    AVAudioFile *file = [[AVAudioFile alloc] initForWriting:url settings:@{AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @(RATE),
        AVNumberOfChannelsKey: @2, AVLinearPCMBitDepthKey: @32, AVLinearPCMIsFloatKey: @YES} error:nil];
    BOOL written = [file writeFromBuffer:b error:nil];
    assert(written);
    return url;
}
static HeardItem *play(NSURL *url) {
    HeardItem *item = [HeardItem playerItemWithURL:url];
    [MaianEqualizer attachToLocalItem:item];
    queue.currentItem = item;
    render(item);
    return item;
}
static NSDictionary *punch(NSDictionary *more) {
    NSMutableDictionary *m = [@{@"enabled": @YES, @"crossoversHz": @[@120, @500, @3000],
                                @"amounts": @[@0.9, @0.5, @0.8, @0.05], @"maxBoostDb": @12} mutableCopy];
    [m addEntriesFromDictionary:more];
    return m;
}

int main(void) {
    @autoreleasepool {
        handlers = [NSMutableDictionary dictionary];
        queue = [FakeQueue new];
        queue.rate = 1;
        queue.timeControlStatus = AVPlayerTimeControlStatusPlaying;
        Registrar *registrar = [Registrar new];
        [JustAudioPlugin registerWithRegistrar:registrar];
        FlutterMethodCall *init = [FlutterMethodCall new];
        init.method = @"init";
        init.arguments = @{@"id": @"music"};
        [registrar.plugin handleMethodCall:init result:^(id r) { assert(!r); }];

        // Quiet for a second, then 34 dB louder: the third of four bands.
        NSURL *rise = sound(@"rise.caf", 0.5f, ^(double t) { return (bool)(t >= 1); });
        check(call(@"punchSet", punch(@{})) == nil, @"punchSet takes the settings Dart sends");
        HeardItem *item = play(rise);
        NSDictionary *quiet = meterAt(0.9), *loud = meterAt(1.5);
        NSSet *keys = [NSSet setWithArray:@[@"bands", @"levels", @"averages", @"limiter", @"headroom", @"active"]];
        check([[NSSet setWithArray:quiet.allKeys] isEqualToSet:keys], @"the meter answers the six keys Dart reads");
        check([quiet[@"bands"] count] == 4 && [quiet[@"levels"] count] == 4 && [quiet[@"averages"] count] == 4,
              @"four bands: gains, levels and averages");
        printf("      levels heard at 0.9 s %.1f, at 1.5 s %.1f dBFS; average at 1.05 s %.1f\n",
               at(quiet, @"levels", 2), at(loud, @"levels", 2), at(meterAt(1.05), @"averages", 2));
        // The level follows the loudest parts: between a tone's average (-43
        // and -9 dBFS here) and its peak (-40 and -6).
        check(at(quiet, @"levels", 2) > -43 && at(quiet, @"levels", 2) < -40 &&
              at(loud, @"levels", 2) > -9 && at(loud, @"levels", 2) < -6,
              @"each band's level is the heard moment's, not the newest one's");
        double soon = at(meterAt(1.05), @"averages", 2);
        check(soon > at(quiet, @"averages", 2) + 1 && soon < at(meterAt(1.05), @"levels", 2) - 3,
              @"the average follows behind the level");
        double shown = NAN;
        for (double t = 0.9; t < 1.1 && isnan(shown); t += 0.001) if (at(meterAt(t), @"levels", 2) > -25) shown = t;
        printf("      the rise at 1.000 s shows when the clock says %.3f s\n", shown);
        // Heard 20 ms after the file's time, and shown up to 20 ms before that.
        check(shown >= 0.995 && shown <= 1.025, @"a rise shows as it is heard");
        check(at(meterAt(1.03), @"bands", 2) > 3, @"the lift Punch gives the rise");

        meterAt(1.5);
        queue.rate = 0;
        queue.timeControlStatus = AVPlayerTimeControlStatusPaused;
        check(![call(@"punchMeter", @{@"windowMs": @45})[@"active"] boolValue], @"paused: nothing is heard");
        queue.rate = 1;
        queue.timeControlStatus = AVPlayerTimeControlStatusPlaying;
        queue.currentItem = [HeardItem playerItemWithURL:rise];
        check(![meterAt(1.5)[@"active"] boolValue], @"another song: not this one's readings");
        queue.currentItem = item;
        check([meterAt(1.5)[@"active"] boolValue], @"back on the first song");

        // The two settings the iPhone did not have, all the way to the sound.
        call(@"punchSet", punch(@{@"headroomDb": @0}));
        play(rise);
        double none = [meterAt(1.8)[@"headroom"] doubleValue];
        call(@"punchSet", punch(@{@"headroomDb": @6, @"maxBoostDb": @12}));
        NSURL *hits = sound(@"hits.caf", 0.9f, ^(double t) { return (bool)(fmod(t, 0.4) < 0.1); });
        play(hits);
        double turned = [meterAt(1.8)[@"headroom"] doubleValue];
        printf("      headroom 0 dB: %.2f dB, 6 dB: %.2f dB\n", none, turned);
        check(none == 0 && turned < -1 && turned >= -6.01, @"Headroom turns a loud song down");
        double dips[2];
        for (int e = 0; e < 2; e++) {
            call(@"punchSet", punch(@{@"ease": @(e)}));
            play(hits);
            dips[e] = 0;
            for (double t = 1.3; t < 1.6; t += 0.01) dips[e] = fmin(dips[e], at(meterAt(t), @"bands", 2));
        }
        printf("      lowest gain between hits: ease 0 %.2f dB, ease 1 %.2f dB\n", dips[0], dips[1]);
        check(dips[1] < dips[0] - 1, @"Between hits dips the band between hits");

        check(call(@"punchSet", punch(@{@"amounts": @[@0.9]})) == nil, @"settings that don't fit are corrected");
        check([call(@"punchSet", @"no") isKindOfClass:FlutterError.class], @"what isn't settings is refused");
        call(@"punchSet", punch(@{@"enabled": @NO}));
        check(![meterAt(1.5)[@"active"] boolValue], @"Punch off: inactive");

        // Known limit (docs/LOG_5.3_FIXES.md): shown, not checked.
        call(@"punchSet", punch(@{}));
        play(rise);
        meterAt(1.5);
        queue.timeControlStatus = AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate;
        [NSThread sleepForTimeInterval:0.7];
        printf("note  a stream that stalled 0.7 s ago: the meter is %s\n",
               [call(@"punchMeter", @{@"windowMs": @45})[@"active"] boolValue] ? "still active" : "inactive");
        printf("%d failed\n", failed);
        return failed ? 1 : 0;
    }
}
