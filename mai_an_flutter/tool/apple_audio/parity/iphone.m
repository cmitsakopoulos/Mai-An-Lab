// Runs every scenario of a folder through the iPhone's MaianPunch.m, which
// is included whole so its meter readings can be written out too.
#import "MaianPunch.m"
#include <stdio.h>

static NSDictionary *params(NSString *text) {
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    for (NSString *part in [text componentsSeparatedByString:@";"]) {
        NSRange eq = [part rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [part substringToIndex:eq.location], *v = [part substringFromIndex:eq.location + 1];
        if ([v isEqual:@"true"] || [v isEqual:@"false"]) m[k] = @([v isEqual:@"true"]);
        else if ([k isEqual:@"crossoversHz"] || [k isEqual:@"amounts"]) {
            NSMutableArray *l = [NSMutableArray array];
            for (NSString *n in [v componentsSeparatedByString:@","]) if (n.length) [l addObject:@(n.doubleValue)];
            m[k] = l;
        } else m[k] = @(v.doubleValue);
    }
    return m;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *dir = @(argv[1]);
        for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
            if (![name hasSuffix:@".scn"]) continue;
            @autoreleasepool {
                NSString *base = [dir stringByAppendingPathComponent:name.stringByDeletingPathExtension];
                NSMutableData *audio = [NSMutableData dataWithContentsOfFile:[base stringByAppendingString:@".in"]];
                float *x = audio.mutableBytes;
                FILE *readings = fopen([base stringByAppendingString:@".iosm"].UTF8String, "w");
                double rate = 0; int channels = 0, chunk = 4096, seen = meterCount = 0; int64_t pos = 0;
                MaianPunch p = {0};
                MaianSetPunch(@{});
                NSString *text = [NSString stringWithContentsOfFile:[base stringByAppendingString:@".scn"] encoding:NSUTF8StringEncoding error:nil];
                for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
                    NSRange sp = [line rangeOfString:@" "];
                    if (sp.location == NSNotFound) continue;
                    NSString *op = [line substringToIndex:sp.location], *arg = [line substringFromIndex:sp.location + 1];
                    if ([op isEqual:@"format"]) {
                        sscanf(arg.UTF8String, "%lf %d", &rate, &channels);
                        if (!MaianPunchPrepare(&p, rate, (unsigned)channels)) return 1;
                    } else if ([op isEqual:@"buffer"]) chunk = arg.intValue;
                    else if ([op isEqual:@"params"]) MaianSetPunch(params(arg));
                    else if ([op isEqual:@"seek"]) { MaianPunchStart(&p); pos = arg.longLongValue; }
                    else if ([op isEqual:@"feed"]) {
                        for (int left = arg.intValue; left > 0;) {
                            int n = MIN(chunk, left);
                            MaianPunchRefresh(&p);
                            MaianPunchProcess(&p, x, n, pos);
                            x += n * channels; pos += n; left -= n;
                            meterCatchUp(); // Android empties its meter at once
                            int now = meterCount, fresh = now >= seen ? now - seen : now >= KEPT && seen >= KEPT ? now + KEPT - seen : now;
                            for (int k = now - fresh; k < now; k++) {
                                int i = ((k % KEPT) + KEPT) % KEPT, nb = meterCounts[i];
                                fprintf(readings, "%lld %d", meterTimes[i], nb);
                                for (int s = 0; s < 3; s++) for (int b = 0; b < nb; b++) fprintf(readings, " %.9g", meterValues[i * WIDTH + s * B + b]);
                                fprintf(readings, " %.9g %.9g\n", meterValues[i * WIDTH + 3 * B], meterValues[i * WIDTH + 3 * B + 1]);
                            }
                            seen = now;
                        }
                    }
                }
                fclose(readings);
                MaianPunchFree(&p);
                [audio writeToFile:[base stringByAppendingString:@".ios.out"] atomically:NO];
            }
        }
    }
}
