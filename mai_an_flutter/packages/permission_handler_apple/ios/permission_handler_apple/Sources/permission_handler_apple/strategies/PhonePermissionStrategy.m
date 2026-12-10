//
//  PhonePermissionStrategy.m
//  permission_handler
//
//  Created by Sebastian Roth on 5/20/19.
//

#import <CoreTelephony/CTTelephonyNetworkInfo.h>
#import <CoreTelephony/CTCarrier.h>

#import "PhonePermissionStrategy.h"

@implementation PhonePermissionStrategy

- (PermissionStatus)checkPermissionStatus:(PermissionGroup)permission {
  return PermissionStatusDenied;
}

- (void)checkServiceStatus:(PermissionGroup)permission completionHandler:(ServiceStatusHandler)completionHandler {
  UIApplication *app = [UIApplication sharedApplication];
  NSURL *telURL = [NSURL URLWithString:@"tel://"];
  if (![app canOpenURL:telURL]) {
      completionHandler(ServiceStatusNotApplicable);
  } else {
      completionHandler([self canDevicePlaceAPhoneCall] ? ServiceStatusEnabled : ServiceStatusDisabled);
  }
}

- (void)requestPermission:(PermissionGroup)permission completionHandler:(PermissionStatusHandler)completionHandler errorHandler:(PermissionErrorHandler)errorHandler {
  completionHandler(PermissionStatusPermanentlyDenied);
}


/**
 * Returns YES if the device can place a phone call.
 */
-(bool) canDevicePlaceAPhoneCall {
  CTTelephonyNetworkInfo *netInfo = [[CTTelephonyNetworkInfo alloc] init];
  
  for (CTCarrier *carrier in netInfo.serviceSubscriberCellularProviders.allValues) {
    if ([self canPlacePhoneCallWithCarrier:carrier]) {
      return YES;
    }
  }
  return NO;
}

-(bool)canPlacePhoneCallWithCarrier:(CTCarrier *)carrier {
  NSString *networkCode = [carrier mobileNetworkCode];
  if (networkCode.length == 0 || [networkCode isEqualToString:@"65535"]) {
    // Device is unable to initiate a call at this time. SIM might be missing.
    return NO;
  }

  // Mobile Network Code is valid and device can initiate a call
  return YES;
}

@end
