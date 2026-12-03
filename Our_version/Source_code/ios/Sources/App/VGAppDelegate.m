#import "VGAppDelegate.h"
#import "VGAgent.h"
#import "VGConfig.h"
#import "VGKeepAlive.h"
#import "VGBackground.h"

@interface VGAppDelegate ()
@property (nonatomic, assign) UIBackgroundTaskIdentifier bgTask;
@end

@implementation VGAppDelegate

- (instancetype)init {
    self = [super init];
    if (self) _bgTask = UIBackgroundTaskInvalid;
    return self;
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    NSLog(@"[VNCGuard] launched, version %@", [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"]);
    // Register BGTaskScheduler handlers before launch returns; schedule the
    // first refresh/processing requests and arm significant-location changes
    // if the user has granted "Always".
    [[VGBackground shared] start];
    VGConfig *cfg = [VGConfig shared];
    if (cfg.hasPassword) {
        [[VGAgent shared] start];
        if (cfg.keepAlive) [[VGKeepAlive shared] start];
    }
    return YES;
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    VGConfig *cfg = [VGConfig shared];
    // Keep a BGAppRefresh/BGProcessing request in flight so iOS can wake us
    // opportunistically after a suspension or a reboot.
    [[VGBackground shared] schedule];
    if (cfg.keepAlive && cfg.hasPassword && [VGAgent shared].links.count > 0) {
        [[VGKeepAlive shared] start];
    }
    // Extra time while the silent audio session settles. End any previous
    // assertion first: each background cycle allocates a new identifier, and
    // overwriting the old one leaks it until expiry.
    if (self.bgTask != UIBackgroundTaskInvalid) {
        [application endBackgroundTask:self.bgTask];
        self.bgTask = UIBackgroundTaskInvalid;
    }
    self.bgTask = [application beginBackgroundTaskWithExpirationHandler:^{
        if (self.bgTask != UIBackgroundTaskInvalid) {
            [application endBackgroundTask:self.bgTask];
            self.bgTask = UIBackgroundTaskInvalid;
        }
    }];
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
    if (self.bgTask != UIBackgroundTaskInvalid) {
        [application endBackgroundTask:self.bgTask];
        self.bgTask = UIBackgroundTaskInvalid;
    }
}

- (void)applicationWillTerminate:(UIApplication *)application {
    [[VGAgent shared] stop];
}

#pragma mark - push wake

- (void)application:(UIApplication *)application
    didRegisterForRemoteNotificationsWithDeviceToken:(NSData *)deviceToken {
    [[VGBackground shared] setPushToken:deviceToken];
    NSLog(@"[VNCGuard] APNs device token registered (%lu bytes)",
          (unsigned long)deviceToken.length);
}

- (void)application:(UIApplication *)application
    didFailToRegisterForRemoteNotificationsWithError:(NSError *)error {
    // A sideloaded build without an aps-environment entitlement lands here.
    // Backgrounding and location relaunch still work; only push is inert.
    NSLog(@"[VNCGuard] APNs registration failed: %@", error.localizedDescription);
}

- (void)application:(UIApplication *)application
    didReceiveRemoteNotification:(NSDictionary *)userInfo
          fetchCompletionHandler:(void (^)(UIBackgroundFetchResult))completionHandler {
    // A silent/VoIP-style push is a wake-up: bring the agent up, then report.
    [[VGAgent shared] start];
    [[VGBackground shared] schedule];
    completionHandler(UIBackgroundFetchResultNewData);
}

@end
