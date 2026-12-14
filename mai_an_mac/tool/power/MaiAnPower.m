// MaiAnPower: tells the Companion when this Mac sleeps, locks its screen or
// switches user (PLAN_5.2_SEARCH.md D21: Soulseek logs out then). Built by
// tool/make_app.sh with clang into "Mai An Companion.app/Contents/MacOS".
//
// The server (src/os/power_watch.dart) starts it and reads JSON lines:
//
//   out: {"event":"sleep"}   the Mac is about to sleep
//        {"event":"lock"}    the screen locked
//        {"event":"switch"}  another user took the screen (fast user switch)
//
// It quits when its input closes (the server stopped).
#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

static void say(NSString *event) {
  NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"event" : event}
                                              options:0
                                                error:nil];
  if (!d) return;
  @synchronized([NSFileHandle class]) {
    NSFileHandle *out = [NSFileHandle fileHandleWithStandardOutput];
    [out writeData:d];
    [out writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
  }
}

int main(void) {
  @autoreleasepool {
    NSNotificationCenter *ws = [[NSWorkspace sharedWorkspace] notificationCenter];
    [ws addObserverForName:NSWorkspaceWillSleepNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *n) { say(@"sleep"); }];
    [ws addObserverForName:NSWorkspaceSessionDidResignActiveNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *n) { say(@"switch"); }];
    [[NSDistributedNotificationCenter defaultCenter]
        addObserverForName:@"com.apple.screenIsLocked"
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *n) { say(@"lock"); }];
    // Quit when the server's end of stdin closes.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      char buf[256];
      while (fread(buf, 1, sizeof buf, stdin) > 0) {
      }
      exit(0);
    });
    [[NSRunLoop mainRunLoop] run];
  }
  return 0;
}
