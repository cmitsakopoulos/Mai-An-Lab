// The little of Flutter that JustAudioPlugin.m uses, for bridge_test.m: a
// channel here only keeps its handler, so the test can call it.
#import <Foundation/Foundation.h>

typedef void (^FlutterResult)(id result);
@interface FlutterMethodCall : NSObject
@property(nonatomic, copy) NSString *method;
@property(nonatomic, strong) id arguments;
@end
typedef void (^FlutterMethodCallHandler)(FlutterMethodCall *call, FlutterResult result);
@interface FlutterError : NSObject
@property(nonatomic, copy) NSString *code;
+ (instancetype)errorWithCode:(NSString *)code message:(NSString *)message details:(id)details;
@end
@interface FlutterMethodChannel : NSObject
+ (instancetype)methodChannelWithName:(NSString *)name binaryMessenger:(id)messenger;
- (void)setMethodCallHandler:(FlutterMethodCallHandler)handler;
@end
@protocol FlutterPluginRegistrar
- (id)messenger;
- (void)addMethodCallDelegate:(id)delegate channel:(FlutterMethodChannel *)channel;
@end
@protocol FlutterPlugin
@end
extern NSObject *const FlutterMethodNotImplemented;
