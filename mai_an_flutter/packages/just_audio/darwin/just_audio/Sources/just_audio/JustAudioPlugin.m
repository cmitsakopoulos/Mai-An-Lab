#import "./include/just_audio/JustAudioPlugin.h"
#import "./include/just_audio/AudioPlayer.h"
#import <AVFoundation/AVFoundation.h>
#include <TargetConditionals.h>
#import "MaianEqualizer.h"
#import "MaianPunch.h"

@implementation JustAudioPlugin {
    NSObject<FlutterPluginRegistrar>* _registrar;
    NSMutableDictionary<NSString *, AudioPlayer *> *_players;
}

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
    FlutterMethodChannel* channel = [FlutterMethodChannel
        methodChannelWithName:@"com.ryanheise.just_audio.methods"
              binaryMessenger:[registrar messenger]];
    JustAudioPlugin* instance = [[JustAudioPlugin alloc] initWithRegistrar:registrar];
    [registrar addMethodCallDelegate:instance channel:channel];
#if TARGET_OS_IOS
    FlutterMethodChannel *eq = [FlutterMethodChannel methodChannelWithName:@"mai_an/audio_effects"
                                                         binaryMessenger:registrar.messenger];
    [eq setMethodCallHandler:^(FlutterMethodCall *call, FlutterResult result) {
        if ([call.method isEqualToString:@"setGains"]) {
            if ([MaianEqualizer setGains:call.arguments]) result(nil);
            else result([FlutterError errorWithCode:@"invalid_eq" message:@"Expected ten finite band gains" details:nil]);
        } else if ([call.method isEqualToString:@"setBoostDb"]) {
            [MaianEqualizer setBoostDb:[call.arguments doubleValue]];
            result(nil);
        } else if ([call.method isEqualToString:@"punchSet"]) {
            if (MaianSetPunch(call.arguments)) result(nil);
            else result([FlutterError errorWithCode:@"invalid_punch" message:@"Invalid Punch band configuration" details:nil]);
        } else if ([call.method isEqualToString:@"punchMeter"]) {
            result([instance punchMeter:call.arguments]);
        } else {
            result(FlutterMethodNotImplemented);
        }
    }];
#endif
}

#if TARGET_OS_IOS
/// Punch's meter for the moment being heard. The tap works about half a
/// second ahead of the speaker, so the player says where that is. Nothing is
/// heard while it waits for a stream's data, though its rate stays.
- (NSDictionary *)punchMeter:(id)args {
    NSNumber *window = [args isKindOfClass:NSDictionary.class] ? args[@"windowMs"] : nil;
    double ms = [window isKindOfClass:NSNumber.class] ? window.doubleValue : 60;
    for (AudioPlayer *player in _players.allValues) {
        AVPlayerItem *item = player.player.currentItem;
        if (!item || player.player.timeControlStatus != AVPlayerTimeControlStatusPlaying) continue;
        return MaianPunchMeter(ms, [MaianEqualizer meterSourceOfItem:item],
                               CMTimeGetSeconds(item.currentTime), CMTimeGetSeconds(item.duration));
    }
    return MaianPunchMeter(ms, 0, 0, 0);
}
#endif

- (instancetype)initWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
    self = [super init];
    NSAssert(self, @"super init cannot be nil");
    _registrar = registrar;
    _players = [[NSMutableDictionary alloc] init];
    return self;
}

- (void)handleMethodCall:(FlutterMethodCall*)call result:(FlutterResult)result {
    //NSLog(@"plugin method: %@", call.method);
    if ([@"init" isEqualToString:call.method]) {
        NSDictionary *request = (NSDictionary *)call.arguments;
        NSString *playerId = (NSString *)request[@"id"];
        NSDictionary *loadConfiguration = (NSDictionary *)request[@"audioLoadConfiguration"];
        BOOL useLazyPreparation = [((NSNumber *)request[@"useLazyPreparation"]) boolValue];
        if ([_players objectForKey:playerId] != nil) {
            FlutterError *flutterError = [FlutterError errorWithCode:@"error" message:@"Platform player already exists" details:nil];
            result(flutterError);
        } else {
            AudioPlayer* player = [[AudioPlayer alloc] initWithRegistrar:_registrar playerId:playerId loadConfiguration:loadConfiguration useLazyPreparation:useLazyPreparation];
            [_players setValue:player forKey:playerId];
            result(nil);
        }
    } else if ([@"disposePlayer" isEqualToString:call.method]) {
        NSDictionary *request = (NSDictionary *)call.arguments;
        NSString *playerId = request[@"id"];
        [_players[playerId] dispose:NO];
        [_players setValue:nil forKey:playerId];
        result(@{});
    } else if ([@"disposeAllPlayers" isEqualToString:call.method]) {
        for (NSString *playerId in _players) {
            [_players[playerId] dispose:NO];
        }
        [_players removeAllObjects];
        result(@{});
    } else {
        result(FlutterMethodNotImplemented);
    }
}

- (void)dealloc {
    for (NSString *playerId in _players) {
        [_players[playerId] dispose:YES];
    }
    [_players removeAllObjects];
}

@end
