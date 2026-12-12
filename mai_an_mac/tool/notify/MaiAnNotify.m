// MaiAnNotify: the Companion's macOS notifications (PLAN_NOTIFICATIONS.md,
// M0). Built by tool/make_app.sh with clang into
// "Mai An Companion.app/Contents/MacOS", so the notifications carry the
// Companion's name and icon. (Objective-C, not Swift: it builds with the
// Command Line Tools alone, whatever their Swift and SDK versions.)
//
// The server (src/notices.dart) starts it once and talks JSON lines:
//
//   in:  {"op":"post","id":…,"thread":…,"title":…,"body":…,
//         "route":"#transfers","buttons":[{"id":…,"title":…}],"timeout":ms}
//        {"op":"remove","id":…}
//        {"op":"status"}
//   out: {"op":"status","status":"authorized|denied|notDetermined"}
//        {"op":"click","id":…,"route":…}
//        {"op":"press","id":…,"button":…}
//
// The same id replaces the notification before it. It quits when its input
// closes (the server stopped).
#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <UserNotifications/UserNotifications.h>

@interface Notifier : NSObject <UNUserNotificationCenterDelegate>
@property(strong) UNUserNotificationCenter *center;
@property(strong) NSMutableDictionary<NSString *, UNNotificationCategory *> *categories;
@end

@implementation Notifier

- (instancetype)init {
  if ((self = [super init])) {
    _center = [UNUserNotificationCenter currentNotificationCenter];
    _categories = [NSMutableDictionary dictionary];
  }
  return self;
}

- (void)start {
  self.center.delegate = self;
  [self.center requestAuthorizationWithOptions:UNAuthorizationOptionAlert
                             completionHandler:^(BOOL granted, NSError *e) {
                               [self status];
                             }];
}

- (void)send:(NSDictionary *)m {
  NSData *d = [NSJSONSerialization dataWithJSONObject:m options:0 error:nil];
  if (!d) return;
  @synchronized(self) {
    NSFileHandle *out = [NSFileHandle fileHandleWithStandardOutput];
    [out writeData:d];
    [out writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
  }
}

- (void)status {
  [self.center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s) {
    NSString *v = @"notDetermined";
    if (s.authorizationStatus == UNAuthorizationStatusAuthorized ||
        s.authorizationStatus == UNAuthorizationStatusProvisional)
      v = @"authorized";
    else if (s.authorizationStatus == UNAuthorizationStatusDenied)
      v = @"denied";
    [self send:@{@"op" : @"status", @"status" : v}];
  }];
}

static NSString *str(id v) { return [v isKindOfClass:[NSString class]] ? v : @""; }

/// One category per set of buttons.
- (NSString *)categoryFor:(NSArray *)buttons {
  if (![buttons isKindOfClass:[NSArray class]] || buttons.count == 0) return nil;
  NSMutableArray *parts = [NSMutableArray array];
  NSMutableArray *actions = [NSMutableArray array];
  for (NSDictionary *b in buttons) {
    if (![b isKindOfClass:[NSDictionary class]]) continue;
    [parts addObject:[NSString stringWithFormat:@"%@=%@", str(b[@"id"]), str(b[@"title"])]];
    [actions addObject:[UNNotificationAction actionWithIdentifier:str(b[@"id"])
                                                            title:str(b[@"title"])
                                                          options:0]];
  }
  NSString *key = [parts componentsJoinedByString:@"|"];
  if (!self.categories[key]) {
    self.categories[key] = [UNNotificationCategory categoryWithIdentifier:key
                                                                  actions:actions
                                                        intentIdentifiers:@[]
                                                                  options:0];
    [self.center setNotificationCategories:[NSSet setWithArray:self.categories.allValues]];
  }
  return key;
}

- (void)handle:(NSString *)line {
  NSData *d = [line dataUsingEncoding:NSUTF8StringEncoding];
  NSDictionary *m = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
  if (![m isKindOfClass:[NSDictionary class]]) return;
  NSString *op = str(m[@"op"]);
  NSString *ident = str(m[@"id"]);
  if ([op isEqualToString:@"status"]) {
    [self status];
  } else if ([op isEqualToString:@"remove"] && ident.length) {
    [self.center removeDeliveredNotificationsWithIdentifiers:@[ ident ]];
    [self.center removePendingNotificationRequestsWithIdentifiers:@[ ident ]];
  } else if ([op isEqualToString:@"post"] && ident.length) {
    UNMutableNotificationContent *c = [UNMutableNotificationContent new];
    c.title = str(m[@"title"]);
    c.body = str(m[@"body"]);
    NSString *thread = str(m[@"thread"]);
    if (thread.length) c.threadIdentifier = thread;
    c.userInfo = @{@"route" : str(m[@"route"])};
    NSString *cat = [self categoryFor:m[@"buttons"]];
    if (cat) c.categoryIdentifier = cat;
    // Replaces the one with the same id.
    [self.center removeDeliveredNotificationsWithIdentifiers:@[ ident ]];
    UNNotificationRequest *r = [UNNotificationRequest requestWithIdentifier:ident
                                                                    content:c
                                                                    trigger:nil];
    __weak Notifier *me = self;
    [self.center addNotificationRequest:r
                  withCompletionHandler:^(NSError *e) {
                    if (e) [me status];
                  }];
    NSNumber *ms = m[@"timeout"];
    if ([ms isKindOfClass:[NSNumber class]] && ms.longLongValue > 0) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms.longLongValue * NSEC_PER_MSEC),
                     dispatch_get_main_queue(), ^{
                       [self.center removeDeliveredNotificationsWithIdentifiers:@[ ident ]];
                     });
    }
  }
}

// Shown even while the page (a browser) is in front.
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))done {
  done(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))done {
  NSString *ident = response.notification.request.identifier;
  NSString *route = str(response.notification.request.content.userInfo[@"route"]);
  NSString *a = response.actionIdentifier;
  if ([a isEqualToString:UNNotificationDefaultActionIdentifier]) {
    [self send:@{@"op" : @"click", @"id" : ident, @"route" : route}];
  } else if (![a isEqualToString:UNNotificationDismissActionIdentifier]) {
    [self send:@{@"op" : @"press", @"id" : ident, @"button" : a}];
  }
  done();
}

@end

int main(void) {
  @autoreleasepool {
    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    Notifier *n = [Notifier new];
    [n start];
    [NSThread detachNewThreadWithBlock:^{
      char buf[65536];
      NSMutableData *acc = [NSMutableData data];
      ssize_t got;
      while ((got = read(0, buf, sizeof buf)) > 0) {
        [acc appendBytes:buf length:(NSUInteger)got];
        while (true) {
          NSRange nl = [acc rangeOfData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]
                                options:0
                                  range:NSMakeRange(0, acc.length)];
          if (nl.location == NSNotFound) break;
          NSData *lineData = [acc subdataWithRange:NSMakeRange(0, nl.location)];
          [acc replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
          NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
          if (line) dispatch_async(dispatch_get_main_queue(), ^{ [n handle:line]; });
        }
      }
      dispatch_async(dispatch_get_main_queue(), ^{ exit(0); });
    }];
    [app run];
  }
  return 0;
}
