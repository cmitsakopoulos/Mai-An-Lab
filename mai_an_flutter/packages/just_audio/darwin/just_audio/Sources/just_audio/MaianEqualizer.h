#import <AVFoundation/AVFoundation.h>

// Mai An has one music player. Queued and looping items share its latest
// settings, and each tap keeps a separate filter history for each channel.
@interface MaianEqualizer : NSObject
+ (BOOL)setGains:(NSArray<NSNumber *> *)gains;
+ (void)setBoostDb:(double)db;
+ (void)attachToLocalItem:(AVPlayerItem *)item;
+ (void)attachToReadyStreamItem:(AVPlayerItem *)item;
@end
