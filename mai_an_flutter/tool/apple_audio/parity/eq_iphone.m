// What the iPhone's EQ does (dB) at each frequency of eq.json's grid, for
// each of its curves and rates, one line per pair.
#import "MaianPunch.m"
#import "MaianEqualizer.m"

int main(int argc, char **argv) {
    @autoreleasepool {
        NSDictionary *in = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(argv[1])] options:0 error:nil];
        for (NSArray *curve in in[@"curves"]) for (NSNumber *rate in in[@"rates"]) {
            double want[bands];
            for (unsigned i = 0; i < bands; i++) want[i] = [curve[i] doubleValue];
            Design d = designFor(want, 0, rate.doubleValue);
            for (NSNumber *hz in in[@"grid"]) {
                double db = d.flat ? 0 : 20 * log10(d.gain);
                for (unsigned k = 0; k < d.count; k++) db += filterDb(&d.filters[k], hz.doubleValue, rate.doubleValue);
                printf("%.9g ", db);
            }
            printf("\n");
        }
    }
}
