#import <AVFoundation/AVFoundation.h>

/// Mai An: how many bits per second the song takes at the moment heard, as
/// BitrateRenderer does on Android: the stored size of the last two seconds of
/// packets. Never the network's speed, nor an average of the file.
@interface MaianBitrate : NSObject
/// Answers on the main thread; 0 when it isn't known. [heardFrom] is where the
/// sound began, by a seek or the song's start: nothing before it was heard.
+ (void)bitrateOfItem:(AVPlayerItem *)item
            heardFrom:(CMTime)heardFrom
           completion:(void (^)(int bitsPerSecond))completion;
@end
