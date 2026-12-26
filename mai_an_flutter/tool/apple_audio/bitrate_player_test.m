// bitrate_player_test <one.mp3> <two.flac>: asks the plugin's own player for
// currentBitrate over its method channel, as Dart does, through a start, a
// seek, the change to the next song and a repeat. macOS build of the same code.
#import "include/just_audio/AudioPlayer.h"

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

@interface Registrar : NSObject <FlutterPluginRegistrar, FlutterBinaryMessenger>
@end
@implementation Registrar
- (NSObject<FlutterBinaryMessenger> *)messenger { return self; }
@end

static AudioPlayer *audio;

static void call(NSString *method, id args, FlutterResult reply) {
    FlutterMethodCall *c = [FlutterMethodCall new];
    c.method = method;
    c.arguments = args;
    [FlutterMethodChannel handlerOf:@"com.ryanheise.just_audio.methods.probe"](c, reply ?: ^(id r) {});
}

static void until(NSString *what, BOOL (^condition)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (!condition() && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
    if (!condition()) { NSLog(@"Timed out: %@", what); exit(1); }
}

static double at(void) { return CMTimeGetSeconds(audio.player.currentItem.currentTime); }

static int expect(NSString *what, BOOL known) {
    __block NSNumber *said;
    double clock = at();
    call(@"currentBitrate", nil, ^(id r) { said = r; });
    until(what, ^BOOL{ return said != nil; });
    printf("%-34s %6.2f s: %6.1f kbps\n", what.UTF8String, clock, said.intValue / 1000.);
    if ((said.intValue > 0) != known) { NSLog(@"Expected %@", known ? @"a bitrate" : @"unknown"); exit(1); }
    return said.intValue;
}

static NSDictionary *source(NSString *path, BOOL precise) {
    return @{@"type": @"progressive", @"id": path.lastPathComponent, @"uri": [NSURL fileURLWithPath:path].absoluteString,
             @"headers": NSNull.null,
             @"options": precise ? @{@"darwinAssetOptions": @{@"preferPreciseDurationAndTiming": @YES}} : (id)NSNull.null};
}

static void load(NSArray *children) {
    __block id loaded;
    call(@"load", @{@"audioSource": @{@"type": @"concatenating", @"id": @"queue", @"children": children,
                                      @"shuffleOrder": children.count == 2 ? @[@0, @1] : @[@0], @"useLazyPreparation": @YES},
                    @"initialIndex": @0, @"initialPosition": NSNull.null}, ^(id r) { loaded = r; });
    until(@"load", ^BOOL{ return loaded != nil; });
    assert([loaded isKindOfClass:NSDictionary.class]);
}

static void seek(double seconds, int index) {
    call(@"seek", @{@"index": @(index), @"position": @((long long)(seconds * 1e6))}, nil);
    expect(@"  while seeking", NO);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        handlers = [NSMutableDictionary dictionary];
        NSString *one = @(argv[1]), *two = @(argv[2]);
        audio = [[AudioPlayer alloc] initWithRegistrar:[Registrar new] playerId:@"probe"
                                     loadConfiguration:(id)NSNull.null useLazyPreparation:YES];
        load(@[source(one, YES), source(two, YES)]);
        audio.player.volume = 0;
        call(@"play", @{}, nil);
        expect(@"just started", NO);
        until(@"3 s", ^BOOL{ return at() >= 3; });
        int first = expect(@"mp3", YES);
        seek(45, 0);
        until(@"45 s", ^BOOL{ return at() >= 45.05; });
        expect(@"just after a seek", NO);
        until(@"47 s", ^BOOL{ return at() >= 47.3; });
        assert(expect(@"mp3, after a seek", YES) != first);

        double end = CMTimeGetSeconds(audio.player.currentItem.duration);
        seek(end - 1.5, 0);
        AVPlayerItem *old = audio.player.currentItem;
        until(@"the end", ^BOOL{ return audio.player.currentItem != old && at() > 0.02; });
        expect(@"just into the next song", NO);
        until(@"4 s", ^BOOL{ return at() >= 4; });
        assert(expect(@"flac", YES) > 300000);
        call(@"pause", @{}, nil);
        expect(@"paused", YES);

        call(@"setLoopMode", @{@"loopMode": @1}, nil);
        call(@"play", @{}, nil);
        seek(end - 1, 1);
        old = audio.player.currentItem;
        until(@"repeat", ^BOOL{ return audio.player.currentItem != old && at() > 0.02; });
        expect(@"just begun again", NO);
        until(@"2 s", ^BOOL{ return at() >= 2; });
        expect(@"flac, again", YES);

        call(@"setLoopMode", @{@"loopMode": @0}, nil);
        load(@[source(two, NO)]);
        until(@"2 s", ^BOOL{ return at() >= 2; });
        expect(@"flac, no exact timing", NO);
        [audio dispose:NO];
    }
}
