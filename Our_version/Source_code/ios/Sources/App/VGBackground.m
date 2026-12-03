#import "VGBackground.h"
#import "VGAgent.h"
#import "VGConfig.h"

#import <UIKit/UIKit.h>
#import <BackgroundTasks/BackgroundTasks.h>
#import <CoreLocation/CoreLocation.h>
#import <UserNotifications/UserNotifications.h>

static NSString *const kVGBGRefresh = @"com.vncguard.ios.refresh";
static NSString *const kVGBGProcessing = @"com.vncguard.ios.processing";
static NSString *const kVGPushTokenKey = @"push_token";

@interface VGBackground () <CLLocationManagerDelegate>
@property (nonatomic, strong) CLLocationManager *locManager;
@property (nonatomic, assign) BOOL registered;
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL significantMonitoring;
@property (nonatomic, assign) BOOL askedAlways;
@property (nonatomic, readwrite, copy, nullable) NSString *submitError;
@end

@implementation VGBackground

+ (instancetype)shared {
    static VGBackground *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [VGBackground new]; });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _locManager = [CLLocationManager new];
        _locManager.delegate = self;
        // Coarse fixes are enough: a significant change is only a relaunch
        // trigger, not a tracking feed. The `location` command uses its own
        // one-shot manager in VGSystem. Literal 3000 rather than
        // kCLLocationAccuracyThreeKilometers: on iOS 27 those constants live
        // in the private _LocationEssentials re-export, and a dyld bind failure
        // there aborts before main() (same workaround as VGSystem.m).
        _locManager.desiredAccuracy = 3000.0;
        _locManager.pausesLocationUpdatesAutomatically = NO;
    }
    return self;
}

#pragma mark - lifecycle

- (void)start {
    if (self.started) return;
    self.started = YES;
    [self registerTasks];
    [self startLocationIfAllowed];
    [self schedule];
    [self registerPushIfAuthorized];

    [NSNotificationCenter.defaultCenter addObserver:self
                                          selector:@selector(schedule)
                                              name:UIApplicationDidEnterBackgroundNotification
                                            object:nil];
}

- (void)registerTasks {
    if (self.registered) return;
    self.registered = YES;
    if (@available(iOS 13.0, *)) {
        __weak typeof(self) weakSelf = self;
        BGTaskScheduler *scheduler = [BGTaskScheduler sharedScheduler];
        [scheduler registerForTaskWithIdentifier:kVGBGRefresh
                                       usingQueue:nil
                                    launchHandler:^(BGTask *task) {
            [weakSelf runTask:task];
        }];
        [scheduler registerForTaskWithIdentifier:kVGBGProcessing
                                       usingQueue:nil
                                    launchHandler:^(BGTask *task) {
            [weakSelf runTask:task];
        }];
    }
}

- (void)runTask:(BGTask *)task API_AVAILABLE(ios(13.0)) {
    // The agent's 1 s retry loop does the actual work; this handler only needs
    // to bring it up and give it a short window before the system suspends us.
    // setTaskCompletedWithSuccess must run exactly once: the expiration handler
    // and the timer can race, so both go through one lock.
    NSLock *gate = [NSLock new];
    __block BOOL finished = NO;
    __weak BGTask *weakTask = task;
    task.expirationHandler = ^{
        [gate lock];
        BOOL alreadyDone = finished;
        finished = YES;
        [gate unlock];
        if (!alreadyDone) [weakTask setTaskCompletedWithSuccess:NO];
    };
    [[VGAgent shared] start];
    [self schedule];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [gate lock];
        BOOL alreadyDone = finished;
        finished = YES;
        [gate unlock];
        if (!alreadyDone) [weakTask setTaskCompletedWithSuccess:YES];
    });
}

- (void)schedule {
    if (@available(iOS 13.0, *)) {
        BGTaskScheduler *scheduler = [BGTaskScheduler sharedScheduler];
        [scheduler cancelTaskRequestWithIdentifier:kVGBGRefresh];
        [scheduler cancelTaskRequestWithIdentifier:kVGBGProcessing];

        self.submitError = nil;
        NSError *error = nil;

        BGAppRefreshTaskRequest *refresh =
            [[BGAppRefreshTaskRequest alloc] initWithIdentifier:kVGBGRefresh];
        refresh.earliestBeginDate = [NSDate dateWithTimeIntervalSinceNow:15 * 60];
        if (![scheduler submitTaskRequest:refresh error:&error]) {
            self.submitError = error.localizedDescription ?: @"refresh submit failed";
            NSLog(@"[VNCGuard] BG refresh submit failed: %@", error);
        }

        error = nil;
        BGProcessingTaskRequest *processing =
            [[BGProcessingTaskRequest alloc] initWithIdentifier:kVGBGProcessing];
        processing.earliestBeginDate = [NSDate dateWithTimeIntervalSinceNow:60 * 60];
        processing.requiresNetworkConnectivity = YES;
        processing.requiresExternalPower = NO;
        if (![scheduler submitTaskRequest:processing error:&error]) {
            self.submitError = error.localizedDescription ?: @"processing submit failed";
            NSLog(@"[VNCGuard] BG processing submit failed: %@", error);
        }
    }
}

- (void)refresh {
    [self startLocationIfAllowed];
    [self schedule];
    [self registerPushIfAuthorized];
}

#pragma mark - location relaunch

- (void)startLocationIfAllowed {
    if (![CLLocationManager locationServicesEnabled]) return;
    CLAuthorizationStatus status = self.locManager.authorizationStatus;
    if (status == kCLAuthorizationStatusAuthorizedAlways) {
        [self beginSignificantChanges];
        return;
    }
    if (![VGConfig shared].hasPassword) return;
    if (status == kCLAuthorizationStatusNotDetermined) {
        // iOS 13+ downgrades a direct Always request made from NotDetermined
        // to When-In-Use, so grant When-In-Use first; the delegate then asks
        // for the Always upgrade. Ask only after setup is complete.
        [self.locManager requestWhenInUseAuthorization];
    } else if (status == kCLAuthorizationStatusAuthorizedWhenInUse) {
        [self requestAlwaysUpgrade];
    }
}

- (void)requestAlwaysUpgrade {
    if (self.askedAlways) return;
    self.askedAlways = YES;
    [self.locManager requestAlwaysAuthorization];
}

- (void)beginSignificantChanges {
    if (self.significantMonitoring) return;
    self.significantMonitoring = YES;
    if (@available(iOS 9.0, *)) {
        self.locManager.allowsBackgroundLocationUpdates = YES;
    }
    [self.locManager startMonitoringSignificantLocationChanges];
    NSLog(@"[VNCGuard] significant-location relaunch enabled");
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    CLAuthorizationStatus status = manager.authorizationStatus;
    if (status == kCLAuthorizationStatusAuthorizedAlways) {
        [self beginSignificantChanges];
    } else if (status == kCLAuthorizationStatusAuthorizedWhenInUse) {
        [self requestAlwaysUpgrade];
    }
}

- (void)locationManager:(CLLocationManager *)manager
     didUpdateLocations:(NSArray<CLLocation *> *)locations {
    // We are being woken (possibly after a reboot) because the device moved.
    // Bring the agent up; its own retry loop reconnects.
    NSLog(@"[VNCGuard] significant location change: restarting agent");
    [[VGAgent shared] start];
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    // Permission changes and transient fixes are not fatal.
}

#pragma mark - push wake (APNs)

- (void)registerPushIfAuthorized API_AVAILABLE(ios(10.0)) {
    [[UNUserNotificationCenter currentNotificationCenter]
        getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus == UNAuthorizationStatusAuthorized) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [UIApplication.sharedApplication registerForRemoteNotifications];
            });
        }
    }];
}

- (void)setPushToken:(NSData *)token {
    const uint8_t *bytes = token.bytes;
    NSMutableString *hex = [NSMutableString stringWithCapacity:token.length * 2];
    for (NSUInteger i = 0; i < token.length; i++) {
        [hex appendFormat:@"%02x", bytes[i]];
    }
    [NSUserDefaults.standardUserDefaults setObject:hex forKey:kVGPushTokenKey];
}

- (NSString *)pushToken {
    return [NSUserDefaults.standardUserDefaults stringForKey:kVGPushTokenKey];
}

#pragma mark - diagnostics

- (NSString *)status {
    NSString *location = @"off";
    if ([CLLocationManager locationServicesEnabled]) {
        CLAuthorizationStatus status = self.locManager.authorizationStatus;
        if (status == kCLAuthorizationStatusAuthorizedAlways) {
            location = self.significantMonitoring ? @"significant" : @"always";
        } else if (status == kCLAuthorizationStatusAuthorizedWhenInUse) {
            location = @"when-in-use";
        } else if (status == kCLAuthorizationStatusDenied) {
            location = @"denied";
        } else {
            location = @"not-determined";
        }
    }
    NSString *tasks = @"off";
    if (self.registered) tasks = self.submitError ? @"failed" : @"on";
    return [NSString stringWithFormat:@"tasks=%@ location=%@ push=%@",
            tasks,
            location,
            self.pushToken.length ? @"token" : @"none"];
}

@end