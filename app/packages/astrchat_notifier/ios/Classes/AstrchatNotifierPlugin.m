#import "AstrchatNotifierPlugin.h"
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

@interface AstrchatNotifierPlugin () <UNUserNotificationCenterDelegate>
@property (nonatomic, strong) FlutterMethodChannel *channel;
@property (nonatomic, assign) UIBackgroundTaskIdentifier bgTaskId;
@end

@implementation AstrchatNotifierPlugin

- (instancetype)initWithChannel:(FlutterMethodChannel *)channel {
    self = [super init];
    if (self) {
        _channel = channel;
        _bgTaskId = UIBackgroundTaskInvalid;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleDidEnterBackground:)
                                                     name:UIApplicationDidEnterBackgroundNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleWillEnterForeground:)
                                                     name:UIApplicationWillEnterForegroundNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self endBackgroundKeepAliveInternal];
}

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
    FlutterMethodChannel *channel = [FlutterMethodChannel
        methodChannelWithName:@"com.astrchat/notifier"
              binaryMessenger:[registrar messenger]];
    AstrchatNotifierPlugin *instance = [[AstrchatNotifierPlugin alloc] initWithChannel:channel];
    [registrar addMethodCallDelegate:instance channel:channel];
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    if (center.delegate == nil) {
        center.delegate = instance;
    }
}

- (BOOL)beginBackgroundKeepAliveInternal {
    UIApplication *app = [UIApplication sharedApplication];
    if (self.bgTaskId != UIBackgroundTaskInvalid) {
        return YES;
    }
    __weak typeof(self) weakSelf = self;
    self.bgTaskId = [app beginBackgroundTaskWithName:@"AstrChatBackgroundKeepAlive"
                                   expirationHandler:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        UIBackgroundTaskIdentifier expiringId = strongSelf.bgTaskId;
        strongSelf.bgTaskId = UIBackgroundTaskInvalid;
        if (strongSelf.channel != nil) {
            [strongSelf.channel invokeMethod:@"onBackgroundExpiring" arguments:nil];
        }
        if (expiringId != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:expiringId];
        }
    }];
    return self.bgTaskId != UIBackgroundTaskInvalid;
}

- (void)endBackgroundKeepAliveInternal {
    if (self.bgTaskId != UIBackgroundTaskInvalid) {
        UIBackgroundTaskIdentifier taskId = self.bgTaskId;
        self.bgTaskId = UIBackgroundTaskInvalid;
        [[UIApplication sharedApplication] endBackgroundTask:taskId];
    }
}

- (void)handleDidEnterBackground:(NSNotification *)notification {
    [self beginBackgroundKeepAliveInternal];
}

- (void)handleWillEnterForeground:(NSNotification *)notification {
    [self endBackgroundKeepAliveInternal];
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

    if ([@"beginBackgroundKeepAlive" isEqualToString:call.method]) {
        BOOL started = [self beginBackgroundKeepAliveInternal];
        result(@(started));
        return;
    }

    if ([@"endBackgroundKeepAlive" isEqualToString:call.method]) {
        [self endBackgroundKeepAliveInternal];
        result(nil);
        return;
    }

    if ([@"getAndroidHealthEnv" isEqualToString:call.method]) {
        result(@{@"available": @NO});
        return;
    }

    if ([@"openAndroidApp" isEqualToString:call.method]) {
        result(@NO);
        return;
    }

    if ([@"readAndroidStepCounter" isEqualToString:call.method]) {
        result(nil);
        return;
    }

    if ([@"showNotification" isEqualToString:call.method]) {
        NSDictionary *args = [call.arguments isKindOfClass:[NSDictionary class]] ? call.arguments : @{};
        NSString *title = [args[@"title"] isKindOfClass:[NSString class]] ? args[@"title"] : @"AstrChat";
        NSString *body = [args[@"body"] isKindOfClass:[NSString class]] ? args[@"body"] : @"";
        NSNumber *rawId = [args[@"id"] isKindOfClass:[NSNumber class]] ? args[@"id"] : @(1001);
        NSString *identifier = [NSString stringWithFormat:@"astrchat_%@_%ld", rawId, (long)[[NSDate date] timeIntervalSince1970]];

        NSString *soundArg = [args[@"sound"] isKindOfClass:[NSString class]] ? args[@"sound"] : @"calypso";
        UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
        content.title = title;
        content.body = body;
        UNNotificationSound *notifSound = [UNNotificationSound defaultSound];
        if (soundArg.length > 0 && ![soundArg isEqualToString:@"default"]) {
            NSString *stem = [soundArg stringByDeletingPathExtension];
            NSString *ext = [soundArg pathExtension];
            NSString *resolvedName = nil;
            if (ext.length > 0 && [[NSBundle mainBundle] pathForResource:stem ofType:ext] != nil) {
                resolvedName = soundArg;
            } else if ([[NSBundle mainBundle] pathForResource:stem ofType:@"wav"] != nil) {
                resolvedName = [stem stringByAppendingString:@".wav"];
            } else if ([[NSBundle mainBundle] pathForResource:stem ofType:@"caf"] != nil) {
                resolvedName = [stem stringByAppendingString:@".caf"];
            }
            if (resolvedName != nil) {
                notifSound = [UNNotificationSound soundNamed:resolvedName];
            }
        }
        content.sound = notifSound;
        if (@available(iOS 15.0, *)) {
            content.interruptionLevel = UNNotificationInterruptionLevelActive;
        }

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
        completionHandler(UNNotificationPresentationOptionBanner |
                          UNNotificationPresentationOptionList |
                          UNNotificationPresentationOptionSound |
                          UNNotificationPresentationOptionBadge);
    } else {
        completionHandler(UNNotificationPresentationOptionAlert |
                          UNNotificationPresentationOptionSound |
                          UNNotificationPresentationOptionBadge);
    }
}

@end
