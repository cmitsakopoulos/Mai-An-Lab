// Loaded into queue_test only. Keeps a copy of what its device callback was
// about to play, then blanks it: the test sees what is heard, the Mac is silent.
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#include <stdatomic.h>

enum { ROOM = 192000 * 20 };
static float *kept;
static _Atomic long count;
static AudioDeviceIOProc real;

float *CapturedAudio(long *frames) {
    *frames = MIN(count, ROOM);
    return kept;
}

static OSStatus play(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *inTime,
                     AudioBufferList *out, const AudioTimeStamp *outTime, void *client) {
    OSStatus status = real(device, now, in, inTime, out, outTime, client);
    if (!out || !out->mNumberBuffers) return status;
    AudioBuffer *b = &out->mBuffers[0];
    long n = b->mDataByteSize / sizeof(float) / b->mNumberChannels, at = atomic_fetch_add(&count, n);
    for (long i = 0; i < n && at + i < ROOM; i++) kept[at + i] = ((float *)b->mData)[i * b->mNumberChannels];
    for (UInt32 k = 0; k < out->mNumberBuffers; k++) memset(out->mBuffers[k].mData, 0, out->mBuffers[k].mDataByteSize);
    return status;
}

static OSStatus create(AudioObjectID device, AudioDeviceIOProc proc, void *client, AudioDeviceIOProcID *out) {
    if (!kept) kept = calloc(ROOM, sizeof(float));
    real = proc;
    return AudioDeviceCreateIOProcID(device, play, client, out);
}

__attribute__((used, section("__DATA,__interpose"))) static struct { const void *with, *instead; } swap[] = {
    {create, AudioDeviceCreateIOProcID}};
