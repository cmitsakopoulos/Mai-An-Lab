#import "MaianEqualizer.h"
#import "MaianPunch.h"
#include <assert.h>

static double render(NSURL *url, double *peak) {
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    [MaianEqualizer attachToLocalItem:item];
    assert(item.audioMix.inputParameters.count == 1);
    AVAssetReader *r = [[AVAssetReader alloc] initWithAsset:item.asset error:nil];
    NSDictionary *format = @{AVFormatIDKey: @(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: @32,
                             AVLinearPCMIsFloatKey:@YES, AVLinearPCMIsNonInterleaved:@NO};
    AVAssetReaderAudioMixOutput *output = [[AVAssetReaderAudioMixOutput alloc] initWithAudioTracks:
        [item.asset tracksWithMediaType:AVMediaTypeAudio] audioSettings:format];
    output.audioMix = item.audioMix;
    [r addOutput:output];
    BOOL started = [r startReading];
    assert(started);
    CMSampleBufferRef sample;
    double sum = 0;
    size_t count = 0;
    *peak = 0;
    while ((sample = [output copyNextSampleBuffer])) {
        CMBlockBufferRef b = CMSampleBufferGetDataBuffer(sample);
        size_t length = CMBlockBufferGetDataLength(b);
        float *buf = malloc(length);
        assert(CMBlockBufferCopyDataBytes(b, 0, length, buf) == 0);
        for (size_t i = 0; i < length/4; i++) {
            sum += buf[i] * buf[i]; count++; *peak = fmax(*peak, fabs(buf[i]));
        }
        free(buf); CFRelease(sample);
    }
    assert(r.status == AVAssetReaderStatusCompleted && count);
    return sqrt(sum / count);
}

// A rise after the detector has primed must boost a transient. Steady
// tones alone would also pass if Punch only implemented output trim.
static void testTransient(void) {
    BOOL valid = MaianSetPunch(@{@"enabled":@YES, @"crossoversHz":@[], @"amounts":@[@1],
                                 @"outputDb":@0, @"attackMs":@1, @"smoothMs":@1});
    assert(valid);
    MaianPunch processor = {0};
    MaianRefreshPunch(&processor, 48000);
    double maxRatio = 0;
    for (unsigned i = 0; i < 28800; i++) {
        double x = sin(2 * M_PI * 1000 * i / 48000) * (i < 24000 ? 0.01 : 0.1);
        double frame[] = {x, -x};
        MaianPunchFrame(&processor, frame, 2);
        assert(fabs(frame[0] + frame[1]) < 1e-10);
        if (i > 24000 && fabs(x) > 0.01) maxRatio = fmax(maxRatio, frame[0] / x);
    }
    printf("Transient gain: %.3f dB\n", 20 * log10(maxRatio));
    assert(maxRatio > 1.5 && maxRatio <= pow(10, 8.0 / 20) + 1e-6);
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithPath:@(argv[1])];
        double peak;
        double flat = render(url, &peak);
        assert(([MaianEqualizer setGains:@[@0,@0,@0,@0,@0,@6,@0,@0,@0,@0]]));
        double eq = render(url, &peak);
        printf("EQ at 1 kHz: %.3f dB\n", 20*log10(eq/flat));
        assert(fabs(20*log10(eq/flat)-6) < 0.1);
        assert(([MaianEqualizer setGains:@[@0,@0,@0,@0,@0,@0,@0,@0,@0,@0]]));
        assert(MaianSetPunch(@{@"enabled":@YES, @"crossoversHz":@[@120,@500,@3000],
                              @"amounts":@[@0,@0,@0,@0], @"outputDb":@6, @"ceilingDb":@(-24)}));
        double punch = render(url, &peak);
        printf("Punch peak: %.3f dBFS, RMS %.6f\n", 20*log10(peak), punch);
        assert(fabs(20*log10(peak)+24)<0.05 && [MaianPunchMeter()[@"bands"] count]==4);
        testTransient();
    }
}
