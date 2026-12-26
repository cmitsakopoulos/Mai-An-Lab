// What JustAudioPlugin.m uses of Flutter beyond stubs/FlutterMacOS.
#import <FlutterMacOS/FlutterMacOS.h>
@protocol FlutterPlugin <NSObject>
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar;
- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result;
@end
@interface NSObject (QueueTestRegistrar)
- (void)addMethodCallDelegate:(id)delegate channel:(FlutterMethodChannel *)channel;
@end
