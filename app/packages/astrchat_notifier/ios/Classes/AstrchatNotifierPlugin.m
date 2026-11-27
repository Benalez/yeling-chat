#import "AstrchatNotifierPlugin.h"
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

static NSString *const kPersistentBgKey = @"astrchat_ios_persistent_bg_keepalive";

@interface AstrchatNotifierPlugin () <UNUserNotificationCenterDelegate>
@property (nonatomic, strong) FlutterMethodChannel *channel;
@property (nonatomic, assign) UIBackgroundTaskIdentifier bgTaskId;
@property (nonatomic, assign) BOOL persistentBgAudioEnabled;
@property (nonatomic, strong, nullable) AVAudioPlayer *silentPlayer;
@end

@implementation AstrchatNotifierPlugin

- (instancetype)initWithChannel:(FlutterMethodChannel *)channel {
    self = [super init];
    if (self) {
        _channel = channel;
        _bgTaskId = UIBackgroundTaskInvalid;
        _persistentBgAudioEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:kPersistentBgKey];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self
               selector:@selector(handleDidEnterBackground:)
                   name:UIApplicationDidEnterBackgroundNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleWillEnterForeground:)
                   name:UIApplicationWillEnterForegroundNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleAudioInterruption:)
                   name:AVAudioSessionInterruptionNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleAudioRouteChange:)
                   name:AVAudioSessionRouteChangeNotification
                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stopSilentAudioInternal];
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

- (BOOL)startSilentAudioInternal {
    if (!self.persistentBgAudioEnabled) {
        return NO;
    }
    if (self.silentPlayer != nil && self.silentPlayer.isPlaying) {
        return YES;
    }
    NSURL *soundURL = [[NSBundle mainBundle] URLForResource:@"silence" withExtension:@"wav"];
    if (soundURL == nil) {
        return NO;
    }
    NSError *sessionErr = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:AVAudioSessionCategoryOptionMixWithOthers
                   error:&sessionErr];
    [session setActive:YES error:&sessionErr];

    NSError *playerErr = nil;
    AVAudioPlayer *player = [[AVAudioPlayer alloc] initWithContentsOfURL:soundURL error:&playerErr];
    if (player == nil || playerErr != nil) {
        return NO;
    }
    player.numberOfLoops = -1;
    player.volume = 0.0;
    [player prepareToPlay];
    BOOL started = [player play];
    if (started) {
        self.silentPlayer = player;
    }
    return started;
}

- (void)stopSilentAudioInternal {
    if (self.silentPlayer != nil) {
        if (self.silentPlayer.isPlaying) {
            [self.silentPlayer stop];
        }
        self.silentPlayer = nil;
        NSError *err = nil;
        [[AVAudioSession sharedInstance] setActive:NO
                                       withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                             error:&err];
    }
}

- (BOOL)beginBackgroundKeepAliveInternal {
    if (self.persistentBgAudioEnabled) {
        [self startSilentAudioInternal];
    }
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
        BOOL keptAliveByAudio = strongSelf.persistentBgAudioEnabled &&
                                strongSelf.silentPlayer != nil &&
                                strongSelf.silentPlayer.isPlaying;
        if (!keptAliveByAudio && strongSelf.channel != nil) {
            [strongSelf.channel invokeMethod:@"onBackgroundExpiring" arguments:nil];
        }
        if (expiringId != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:expiringId];
        }
    }];
    return self.bgTaskId != UIBackgroundTaskInvalid || (self.silentPlayer != nil && self.silentPlayer.isPlaying);
}

- (void)endBackgroundKeepAliveInternal {
    [self stopSilentAudioInternal];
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

- (void)handleAudioInterruption:(NSNotification *)notification {
    if (!self.persistentBgAudioEnabled) {
        return;
    }
    NSNumber *typeNum = notification.userInfo[AVAudioSessionInterruptionTypeKey];
    if (typeNum == nil) {
        return;
    }
    AVAudioSessionInterruptionType type = (AVAudioSessionInterruptionType)[typeNum unsignedIntegerValue];
    if (type == AVAudioSessionInterruptionTypeEnded) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.persistentBgAudioEnabled &&
                [UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
                [self startSilentAudioInternal];
            }
        });
    }
}

- (void)handleAudioRouteChange:(NSNotification *)notification {
    if (!self.persistentBgAudioEnabled) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.persistentBgAudioEnabled &&
            [UIApplication sharedApplication].applicationState == UIApplicationStateBackground &&
            (self.silentPlayer == nil || !self.silentPlayer.isPlaying)) {
            [self startSilentAudioInternal];
        }
    });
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

    if ([@"setPersistentBackgroundKeepAlive" isEqualToString:call.method]) {
        NSDictionary *args = [call.arguments isKindOfClass:[NSDictionary class]] ? call.arguments : @{};
        BOOL enabled = [args[@"enabled"] boolValue];
        self.persistentBgAudioEnabled = enabled;
        [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kPersistentBgKey];
        if (!enabled) {
            [self stopSilentAudioInternal];
        } else if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
            [self startSilentAudioInternal];
        }
        BOOL hasAudioAsset = [[NSBundle mainBundle] URLForResource:@"silence" withExtension:@"wav"] != nil;
        result(@(enabled ? hasAudioAsset : YES));
        return;
    }

    if ([@"isPersistentBackgroundKeepAliveActive" isEqualToString:call.method]) {
        BOOL active = self.persistentBgAudioEnabled &&
                      self.silentPlayer != nil &&
                      self.silentPlayer.isPlaying;
        result(@(active));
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

    if ([@"setAndroidBackgroundKeepAlive" isEqualToString:call.method]) {
        result(@NO);
        return;
    }

    if ([@"isAndroidBackgroundKeepAliveActive" isEqualToString:call.method]) {
        result(@NO);
        return;
    }

    if ([@"isAndroidBatteryOptimizationIgnored" isEqualToString:call.method]) {
        result(@YES);
        return;
    }

    if ([@"requestIgnoreAndroidBatteryOptimization" isEqualToString:call.method]) {
        result(@NO);
        return;
    }

    if ([@"getAndroidNotificationDiagnostics" isEqualToString:call.method]) {
        result(@{@"isXiaomi": @NO, @"keepAliveRunning": @NO, @"batteryOptimizationIgnored": @YES});
        return;
    }

    if ([@"openAndroidNotificationSettings" isEqualToString:call.method] ||
        [@"openAndroidAutoStartSettings" isEqualToString:call.method] ||
        [@"openAndroidBatterySettings" isEqualToString:call.method]) {
        result(@NO);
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
