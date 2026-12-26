// bitrate_test <url> <precise 0|1> <seek seconds>: plays a song whose left
// channel is a chirp (1000 Hz + 15 Hz per second) and prints, for the start
// and for after the seek, the clock, the second really heard, and what
// MaianBitrate says. Silent: the tap empties the buffers it has measured.
#import "MaianBitrate.h"
#import <MediaToolbox/MediaToolbox.h>
#include <os/lock.h>

static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static double rate, blockAt[4096], blockHeard[4096];
static unsigned blocks;

static void prepare(MTAudioProcessingTapRef tap, CMItemCount n, const AudioStreamBasicDescription *f) {
    rate = f->mSampleRate;
    assert(f->mFormatFlags & kAudioFormatFlagIsFloat);
}

static void process(MTAudioProcessingTapRef tap, CMItemCount n, MTAudioProcessingTapFlags flags,
                    AudioBufferList *audio, CMItemCount *frames, MTAudioProcessingTapFlags *out) {
    CMTimeRange range;
    if (MTAudioProcessingTapGetSourceAudio(tap, n, audio, out, &range, frames) != noErr) { *frames = 0; return; }
    unsigned stride = audio->mBuffers[0].mNumberChannels;
    float *x = audio->mBuffers[0].mData;
    // The pitch of this block, from its first and last upward crossings.
    double first = -1, last = -1; unsigned waves = 0;
    for (CMItemCount i = 1; i < *frames; i++) {
        float a = x[(i - 1) * stride], b = x[i * stride];
        if (a >= 0 || b < 0) continue;
        double at = i - 1 + a / (a - b);
        if (first < 0) first = at; else waves++;
        last = at;
    }
    if (waves > 20) {
        os_unfair_lock_lock(&lock);
        blockAt[blocks % 4096] = CMTimeGetSeconds(range.start) + (first + last) / 2 / rate;
        blockHeard[blocks++ % 4096] = (waves * rate / (last - first) - 1000) / 15;
        os_unfair_lock_unlock(&lock);
    }
    for (unsigned b = 0; b < audio->mNumberBuffers; b++) memset(audio->mBuffers[b].mData, 0, audio->mBuffers[b].mDataByteSize);
}

static BOOL until(double seconds, BOOL (^condition)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!condition() && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return condition();
}

static void ask(const char *what, AVPlayerItem *item, double from) {
    __block int said = -1;
    double clock = CMTimeGetSeconds(item.currentTime);
    [MaianBitrate bitrateOfItem:item heardFrom:CMTimeMakeWithSeconds(from, 1000) completion:^(int r) { said = r; }];
    if (!until(10, ^BOOL{ return said >= 0; })) exit(3);
    double off = 0; unsigned n = 0;
    os_unfair_lock_lock(&lock);
    for (unsigned i = 0; i < MIN(blocks, 4096); i++)
        if (fabs(blockAt[i] - clock) < 0.3) { off += blockHeard[i] - blockAt[i]; n++; }
    os_unfair_lock_unlock(&lock);
    printf("%s %.3f %.3f %d\n", what, clock, n ? clock + off / n : -1, said);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *place = @(argv[1]);
        BOOL precise = atoi(argv[2]);
        static double seek; seek = atof(argv[3]);
        NSURL *url = [place hasPrefix:@"http"] ? [NSURL URLWithString:place] : [NSURL fileURLWithPath:place];
        AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:[AVURLAsset URLAssetWithURL:url
            options:precise ? @{AVURLAssetPreferPreciseDurationAndTimingKey: @YES} : @{}]];
        AVQueuePlayer *player = [AVQueuePlayer queuePlayerWithItems:@[item]];
        if (!until(20, ^BOOL{ return item.status != AVPlayerItemStatusUnknown; }) || item.status != 1) return 2;
        MTAudioProcessingTapCallbacks callbacks = {0};
        callbacks.prepare = prepare;
        callbacks.process = process;
        MTAudioProcessingTapRef tap;
        MTAudioProcessingTapCreate(NULL, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap);
        AVMutableAudioMixInputParameters *input = [AVMutableAudioMixInputParameters
            audioMixInputParametersWithTrack:item.tracks.firstObject.assetTrack];
        input.audioTapProcessor = tap;
        AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
        mix.inputParameters = @[input];
        item.audioMix = mix;
        BOOL (^reach)(double) = ^BOOL(double t) {
            return until(40, ^BOOL{ return CMTimeGetSeconds(item.currentTime) >= t; });
        };
        player.rate = 1;
        if (!reach(3)) return 4;
        ask("start", item, 0);
        player.rate = 0;
        // Twice, with some music between: AVFoundation then takes an MP3 for a
        // constant bitrate, where at first it may use the file's seek table.
        __block BOOL there;
        NSDate *asked;
        for (int i = 0; i < 2; i++) {
            there = NO;
            asked = NSDate.date;
            [item seekToTime:CMTimeMakeWithSeconds(i ? seek : 8, 1000) toleranceBefore:kCMTimeZero
              toleranceAfter:kCMTimeZero completionHandler:^(BOOL done) { there = YES; }];
            if (!until(40, ^BOOL{ return there; })) return 5;
            if (i == 0) {
                player.rate = 1;
                if (!reach(9)) return 8;
                player.rate = 0;
            }
        }
        player.rate = 1;
        if (!reach(seek + 0.2)) return 6;
        printf("wait %.3f\n", -asked.timeIntervalSinceNow - 0.2);
        ask("early", item, seek);
        if (!reach(seek + 2.5)) return 7;
        ask("after", item, seek);
        // What came before the place where the sound began was not heard.
        ask("again", item, CMTimeGetSeconds(item.currentTime) - 0.3);
        player.rate = 0;
    }
}
