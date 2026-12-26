#import "MaianBitrate.h"

static const double kWindow = 2, kLeast = 0.5;

@implementation MaianBitrate

+ (void)bitrateOfItem:(AVPlayerItem *)item
            heardFrom:(CMTime)heardFrom
           completion:(void (^)(int))completion {
    if (@available(iOS 16.0, macOS 13.0, *)) {
        AVAssetTrack *track = nil;
        for (AVPlayerItemTrack *t in item.tracks) {
            if ([t.assetTrack.mediaType isEqualToString:AVMediaTypeAudio]) {
                track = t.assetTrack;
                break;
            }
        }
        CMTime now = item.currentTime;
        double end = CMTimeGetSeconds(now), from = CMTimeGetSeconds(heardFrom);
        // Before where the sound began: the song has started over since.
        if (!isfinite(from) || from > end) from = 0;
        double start = MAX(end - kWindow, from);
        if (!track || item.status != AVPlayerItemStatusReadyToPlay || !isfinite(end) || end - start < kLeast) {
            completion(0);
            return;
        }
        static dispatch_queue_t queue;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            queue = dispatch_queue_create("mai_an.bitrate", dispatch_queue_attr_make_with_qos_class(
                DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        });
        dispatch_async(queue, ^{
            int rate = [self rateOfTrack:track from:CMTimeMakeWithSeconds(start, 1000000) to:now];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(rate); });
        });
    } else {
        completion(0);
    }
}

/// The packets are the ones just played, so on a stream they come from what
/// the player already fetched.
+ (int)rateOfTrack:(AVAssetTrack *)track from:(CMTime)from to:(CMTime)to API_AVAILABLE(ios(16.0), macos(13.0)) {
    // Without precise timing AVFoundation only guesses which bytes belong to a
    // time in an MP3, FLAC or ADTS file. The packets it hands out can then be
    // from many seconds away, so there is no true answer.
    if (!track.asset.providesPreciseDurationAndTiming) return 0;
    // PCM has a packet per sample, and only one bitrate.
    CMFormatDescriptionRef format = (__bridge CMFormatDescriptionRef)track.formatDescriptions.firstObject;
    if (!format || CMFormatDescriptionGetMediaSubType(format) == kAudioFormatLinearPCM) return 0;
    AVSampleCursor *first = [track makeSampleCursorWithPresentationTimeStamp:from];
    AVSampleCursor *last = [track makeSampleCursorWithPresentationTimeStamp:to];
    if (!first || !last) return 0;
    double span = CMTimeGetSeconds(CMTimeSubtract(last.presentationTimeStamp, first.presentationTimeStamp));
    if (!(span >= kLeast * 0.8)) return 0;
    AVSampleBufferRequest *request = [[AVSampleBufferRequest alloc] initWithStartCursor:first];
    request.limitCursor = last;
    request.direction = AVSampleBufferRequestDirectionForward;
    request.preferredMinSampleCount = request.maxSampleCount = 4096;
    AVSampleBufferGenerator *generator = [[AVSampleBufferGenerator alloc] initWithAsset:track.asset timebase:NULL];
    CMSampleBufferRef packets = [generator createSampleBufferForRequest:request error:NULL];
    if (!packets) return 0;
    double bytes = CMSampleBufferGetTotalSampleSize(packets);
    double seconds = CMTimeGetSeconds(CMSampleBufferGetDuration(packets));
    CFRelease(packets);
    // A part of the window would be a rate of some other moment.
    if (!(seconds >= span * 0.9) || bytes <= 0) return 0;
    return (int)lrint(bytes * 8 / seconds);
}

@end
