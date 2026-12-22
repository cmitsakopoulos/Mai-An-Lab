// MaiAnNet: tells the Companion whether this Mac's network is metered
// (5.3 stream quality: a Personal Hotspot, or a network the system marks
// expensive or Low Data). Built by tool/make_app.sh with clang into
// "Mai An Companion.app/Contents/MacOS".
//
// The server (src/os/net_watch.dart) starts it and reads JSON lines:
//
//   out: {"event":"net","metered":false}   once at start, then on each change
//
// It quits when its input closes (the server stopped).
#import <Foundation/Foundation.h>
#import <Network/Network.h>

static void say(BOOL metered) {
  NSData *d = [NSJSONSerialization
      dataWithJSONObject:@{@"event" : @"net", @"metered" : @(metered)}
                 options:0
                   error:nil];
  if (!d) return;
  NSFileHandle *out = [NSFileHandle fileHandleWithStandardOutput];
  [out writeData:d];
  [out writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
}

int main(void) {
  @autoreleasepool {
    dispatch_queue_t q =
        dispatch_queue_create("maian.net", DISPATCH_QUEUE_SERIAL);
    nw_path_monitor_t m = nw_path_monitor_create();
    __block int last = -1;
    nw_path_monitor_set_queue(m, q);
    nw_path_monitor_set_update_handler(m, ^(nw_path_t path) {
      int now = (nw_path_is_expensive(path) || nw_path_is_constrained(path)) ? 1 : 0;
      if (now == last) return;
      last = now;
      say(now == 1);
    });
    nw_path_monitor_start(m);
    // Quit when the server's end of stdin closes.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      char buf[256];
      while (fread(buf, 1, sizeof buf, stdin) > 0) {
      }
      exit(0);
    });
    dispatch_main();
  }
  return 0;
}
