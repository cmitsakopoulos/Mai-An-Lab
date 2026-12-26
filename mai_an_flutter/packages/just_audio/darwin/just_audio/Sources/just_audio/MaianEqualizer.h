#import <AVFoundation/AVFoundation.h>

// Mai An has one music player; every tap plays its latest settings.
//
// AVQueuePlayer goes from one song to the next without a gap only when both
// have the same audio tap. With one each, the next song's sound is not even
// asked for until the last one is over: 0.4 s of silence. So a player's songs
// share a tap, and the effects run on from one into the next as they do on
// Android. Songs stored in another format can't be played on by the same
// audio queue; each format has its own tap.
@interface MaianEqualizer : NSObject
+ (BOOL)setGains:(NSArray<NSNumber *> *)gains;
+ (void)setBoostDb:(double)db;
/// With the tap [player] uses for songs like this one.
+ (void)attachToLocalItem:(AVPlayerItem *)item player:(AVPlayer *)player;
/// A stream's format isn't known until it is ready, and a tap that comes to
/// the next song only then interrupts the one playing. So it goes into the
/// queue with the tap of the song before it, most likely the right one.
+ (void)attachToQueuedStreamItem:(AVPlayerItem *)item after:(AVPlayerItem *)before;
/// Now it is known: the right tap, if that wasn't it.
+ (void)attachToReadyStreamItem:(AVPlayerItem *)item player:(AVPlayer *)player;
/// With a tap of its own.
+ (void)attachToLocalItem:(AVPlayerItem *)item;
/// What Punch's meter knows the item's tap by; 0 without one.
+ (unsigned)meterSourceOfItem:(AVPlayerItem *)item;
@end
