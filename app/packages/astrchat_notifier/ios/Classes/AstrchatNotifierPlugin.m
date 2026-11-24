#import "AstrchatNotifierPlugin.h"
#import <UserNotifications/UserNotifications.h>

@interface AstrchatNotifierPlugin () <UNUserNotificationCenterDelegate>
@end

@implementation AstrchatNotifierPlugin

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
    FlutterMethodChannel *channel = [FlutterMethodChannel
        methodChannelWithName:@"com.astrchat/notifier"
              binaryMessenger:[registrar messenger]];
    AstrchatNotifierPlugin *instance = [[AstrchatNotifierPlugin alloc] init];
    [registrar addMethodCallDelegate:instance channel:channel];
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    if (center.delegate == nil) {
        center.delegate = instance;
    }
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];

    if ([@"isPermissionGranted" isEqualToString:call.method]) {
        [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
            BOOL ok = settings.authorizationStatus == UNAuthorizationStatusAuthorized ||
                      settings.authorizationStatus == UNAuthorizationStatusProvisional;
            dispatch_async(dispatch_get_main_queue(), ^{
                result(@(ok));
            });
        }];
        return;
    }

    if ([@"requestPermission" isEqualToString:call.method]) {
        UNAuthorizationOptions opts = UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge;
        [center requestAuthorizationWithOptions:opts completionHandler:^(BOOL granted, NSError * _Nullable error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                result(@(granted));
            });
        }];
        return;
    }

    if ([@"showNotification" isEqualToString:call.method]) {
        NSDictionary *args = [call.arguments isKindOfClass:[NSDictionary class]] ? call.arguments : @{};
        NSString *title = [args[@"title"] isKindOfClass:[NSString class]] ? args[@"title"] : @"AstrChat";
        NSString *body = [args[@"body"] isKindOfClass:[NSString class]] ? args[@"body"] : @"";
        NSNumber *rawId = [args[@"id"] isKindOfClass:[NSNumber class]] ? args[@"id"] : @(1001);
        NSString *identifier = [NSString stringWithFormat:@"astrchat_%@_%ld", rawId, (long)[[NSDate date] timeIntervalSince1970]];

        UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
        content.title = title;
        content.body = body;
        content.sound = [UNNotificationSound defaultSound];

        UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:identifier
                                                                          content:content
                                                                          trigger:nil];
        [center addNotificationRequest:req withCompletionHandler:^(NSError * _Nullable error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                result(@(error == nil));
            });
        }];
        return;
    }

    if ([@"cancelAll" isEqualToString:call.method]) {
        [center removeAllDeliveredNotifications];
        [center removeAllPendingNotificationRequests];
        result(nil);
        return;
    }

    result(FlutterMethodNotImplemented);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    if (@available(iOS 14.0, *)) {
        completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound | UNNotificationPresentationOptionBadge);
    } else {
        completionHandler(UNNotificationPresentationOptionAlert | UNNotificationPresentationOptionSound | UNNotificationPresentationOptionBadge);
    }
}

@end
