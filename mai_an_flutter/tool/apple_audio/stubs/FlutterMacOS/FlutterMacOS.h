// The few names of Flutter the plugin's player uses, enough to run it on a Mac
// without Flutter. A method channel here hands calls straight to its handler.
#import <Foundation/Foundation.h>

typedef void (^FlutterResult)(id result);
typedef void (^FlutterEventSink)(id event);
#define FlutterMethodNotImplemented (@"not implemented")
#define FlutterEndOfEventStream (@"end")

@protocol FlutterBinaryMessenger <NSObject>
@end

@interface FlutterError : NSObject
@property(nonatomic, copy) NSString *code, *message;
+ (instancetype)errorWithCode:(NSString *)code message:(NSString *)message details:(id)details;
@end

@interface FlutterMethodCall : NSObject
@property(nonatomic, copy) NSString *method;
@property(nonatomic, strong) id arguments;
@end

@interface FlutterMethodChannel : NSObject
+ (instancetype)methodChannelWithName:(NSString *)name binaryMessenger:(id)messenger;
- (void)setMethodCallHandler:(void (^)(FlutterMethodCall *call, FlutterResult result))handler;
/// The handler last set on the channel [name].
+ (void (^)(FlutterMethodCall *, FlutterResult))handlerOf:(NSString *)name;
@end

@protocol FlutterStreamHandler
- (FlutterError *)onListenWithArguments:(id)arguments eventSink:(FlutterEventSink)events;
- (FlutterError *)onCancelWithArguments:(id)arguments;
@end

@interface FlutterEventChannel : NSObject
+ (instancetype)eventChannelWithName:(NSString *)name binaryMessenger:(id)messenger;
- (void)setStreamHandler:(NSObject<FlutterStreamHandler> *)handler;
@end

@protocol FlutterPluginRegistrar <NSObject>
- (NSObject<FlutterBinaryMessenger> *)messenger;
@end
