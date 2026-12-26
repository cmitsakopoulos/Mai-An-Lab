#import <Foundation/Foundation.h>
#include <stdbool.h>
#include <stdint.h>

// Punch on iPhone: PunchProcessor.kt (Android) and punch_worklet.dart (the
// Companion), the same maths step for step. Change all three together.
//
// Settings are swapped whole from Dart at any time and picked up by the
// next audio buffer. Each MTAudioProcessingTap (MaianEqualizer.m) owns one
// MaianPunch; the meter is shared, as Mai An has one music player.
//
// A tap gives back as many frames as it takes, and can't read ahead of
// them, so as in the Companion the 20 ms look-ahead is a constant delay, on
// or off: switching Punch can't jump. The end of a song still comes out,
// because AVPlayer keeps the tap going past it.

enum { punchMaxBands = 8, punchMaxChannels = 8 };

typedef struct {
    bool enabled;
    unsigned cutCount;
    /** Band edges, Hz, rising. n edges make n + 1 bands. */
    float crossoversHz[punchMaxBands - 1];
    /** dB of extra gain per dB a band rises above its average. */
    float amounts[punchMaxBands];
    float attackMs, releaseMs, memoryMs, maxBoostDb, floorDb, smoothMs;
    float outputDb, ceilingDb, limiterReleaseMs, headroomDb, ease;
} PunchParams;

/** Settings from Dart, every value forced finite and into a range the
 *  processor is safe with (Punch.fromMap). */
PunchParams MaianPunchParams(NSDictionary *settings);
PunchParams MaianPunchDefaults(void);
/** Sets what every tap plays from its next buffer. NO only when the
 *  argument is not a map. */
BOOL MaianSetPunch(NSDictionary *settings);
/** Punch's meter over the [windowMs] up to the moment being heard
 *  (`punchMeter`, the same keys as Android): [heardSeconds] into a song of
 *  [songSeconds], through the MaianPunch numbered [source]; 0 when nothing is
 *  heard. */
NSDictionary *MaianPunchMeter(double windowMs, unsigned source, double heardSeconds, double songSeconds);

typedef struct MaianPunch {
    // Set by the tap; [source] never changes and is never used again.
    double rate;
    unsigned channels, source;
    /** Not said to the meter yet that the sound starts over here. */
    bool meterStart;

    // The last [look] frames, as they came and split, [held] of them real;
    // the next slot to write at [at]. Allocated by MaianPunchPrepare, never
    // on the audio thread.
    float *dry, *wet;
    int look, held, at;
    /** How many of the next frames out went in before the bands were made
     *  (they were never split), and whether Punch was off then: those come
     *  out as they went in. */
    int unsplit;
    bool unsplitPlain;

    PunchParams params;
    unsigned revision, builtRevision;
    bool built; // false = bypassing (the next enabled buffer starts fresh)
    int bands;

    double coef[(punchMaxBands - 1) * 5];
    double state[punchMaxChannels * ((punchMaxBands - 1) * 4 + (punchMaxBands - 1) * punchMaxBands)];
    int perChannel;
    float cuts[punchMaxBands - 1], cutNow[punchMaxBands - 1];
    int cutCount;

    float fastPow[punchMaxBands], slowDb[punchMaxBands], fastDb[punchMaxBands];
    float gain[punchMaxBands], target[punchMaxBands], meter[punchMaxBands], primeSum[punchMaxBands];
    bool primed;
    int primeBlocks, blockPos, meterFrames;
    float limGain, limMin;
    float aAttack, aRelease, aMemory, aSmooth, aFade, aFadeBlock, aLimRelease, aHead, aKeep;
    float outLin, outCur, mix, ceiling;
    float over, need, headDb, head;

    float frame[punchMaxChannels], dryNow[punchMaxChannels], bandsNow[punchMaxChannels * punchMaxBands];
    double split[punchMaxBands * punchMaxChannels];
} MaianPunch;

/** Sizes the look-ahead for [rate] and [channels]. Not on the audio thread:
 *  it may allocate. A new format starts everything over; the same format
 *  (a pause and resume) keeps the headroom, like a seek. NO when the format
 *  can't be handled. */
bool MaianPunchPrepare(MaianPunch *p, double rate, unsigned channels);
void MaianPunchFree(MaianPunch *p);

/** A seek, a resume or a song that doesn't follow on from the last: the
 *  levels start over from the next audio, the headroom is kept (ExoPlayer's
 *  flush). */
void MaianPunchStart(MaianPunch *p);

/** Takes new settings if there are any. Audio thread: never waits. */
void MaianPunchRefresh(MaianPunch *p);

/** [frames] interleaved frames of p->channels, in place, 20 ms late; off,
 *  that delay is all it does, bit for bit. [startFrame] is the
 *  song-timeline frame of the first one (INT64_MIN when unknown: no meter
 *  readings then). Audio thread: no allocation, no waiting. */
void MaianPunchProcess(MaianPunch *p, float *audio, int frames, int64_t startFrame);
