#import <Foundation/Foundation.h>

// Render-side state is owned by a single tap. Controls and meters are shared
// by Mai An's one playback queue.
enum { punchBands = 8, punchChannels = 8 };
typedef struct {
    bool enabled;
    unsigned bands;
    double cuts[punchBands - 1], amounts[punchBands];
    double attack, release, memory, smooth, maxBoost, floor, output, ceiling, limiterRelease;
} PunchParams;
typedef struct {
    PunchParams params;
    unsigned revision, bands, blockPos, primedBlocks, warmupBlocks;
    bool running;
    double lowpass[punchBands - 1][5], delay[punchBands - 1][punchChannels][4];
    double power[punchBands], average[punchBands], primeSum[punchBands];
    double gain[punchBands], target[punchBands], meter[punchBands];
    double attack, release, memory, smooth, fade, limiterRelease;
    double output, trim, ceiling, limiter;
} MaianPunch;

BOOL MaianSetPunch(NSDictionary *settings);
NSDictionary *MaianPunchMeter(void);
void MaianRefreshPunch(MaianPunch *p, double rate);
void MaianPunchFrame(MaianPunch *p, double *frame, unsigned channels);
void MaianPublishPunchMeter(const MaianPunch *p);
