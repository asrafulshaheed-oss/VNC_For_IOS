#import "VGSystem.h"
#import "VGFiles.h"
#import "VGDeviceInfo.h"

#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>
#import <Contacts/Contacts.h>
#import <Photos/Photos.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#pragma mark - location

@interface VGLocationRequest : NSObject <CLLocationManagerDelegate>
@property (nonatomic, strong) CLLocationManager *manager;
@property (nonatomic, strong) dispatch_semaphore_t done;
@property (nonatomic, strong) CLLocation *best;
@property (nonatomic, strong) NSError *error;
@property (nonatomic, assign) BOOL finished;
@end

@implementation VGLocationRequest

- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
    CLLocation *loc = locations.lastObject;
    if (loc == nil) return;
    if (self.best == nil || loc.horizontalAccuracy < self.best.horizontalAccuracy) self.best = loc;
    // A coarse fix is enough for a "where is it" answer and returns fast.
    if (loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 100) {
        [self finish];
    }
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    self.error = error;
    if (error.code != kCLErrorLocationUnknown) [self finish];
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    if (manager.authorizationStatus == kCLAuthorizationStatusDenied ||
        manager.authorizationStatus == kCLAuthorizationStatusRestricted) {
        self.error = [NSError errorWithDomain:@"VGLocation" code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"location permission denied"}];
        [self finish];
    } else if (manager.authorizationStatus == kCLAuthorizationStatusAuthorizedWhenInUse ||
               manager.authorizationStatus == kCLAuthorizationStatusAuthorizedAlways) {
        [manager startUpdatingLocation];
    }
}

- (void)finish {
    if (self.finished) return;
    self.finished = YES;
    [self.manager stopUpdatingLocation];
    dispatch_semaphore_signal(self.done);
}

@end

// CLLocationManager must be created on a thread with a run loop; command
// handlers run on plain worker queues. Status reads are cheap, so hop to main.
static CLAuthorizationStatus VGLocationAuthorizationStatus(void) {
    if ([NSThread isMainThread]) return [CLLocationManager new].authorizationStatus;
    __block CLAuthorizationStatus status = kCLAuthorizationStatusNotDetermined;
    dispatch_sync(dispatch_get_main_queue(), ^{
        status = [CLLocationManager new].authorizationStatus;
    });
    return status;
}

@implementation VGSystem

+ (NSDictionary *)locationWithTimeout:(NSTimeInterval)timeout {
    if (timeout <= 0) timeout = 20;
    timeout = MIN(timeout, 120);
    CLAuthorizationStatus status = VGLocationAuthorizationStatus();
    if (status == kCLAuthorizationStatusDenied || status == kCLAuthorizationStatusRestricted) {
        return @{@"ok": @NO, @"error": @"location permission denied", @"permission": @NO};
    }

    VGLocationRequest *req = [VGLocationRequest new];
    req.done = dispatch_semaphore_create(0);

    // Core Location delivers delegate callbacks on the run loop of the
    // thread that owns the manager. Command handlers run on a background
    // queue with no run loop, so the manager is created on the main thread
    // and the caller waits here instead.
    BOOL onMain = [NSThread isMainThread];
    void (^setup)(void) = ^{
        req.manager = [CLLocationManager new];
        req.manager.delegate = req;
        // 100 m, the documented value of kCLLocationAccuracyHundredMeters.
        // The SDK's CoreLocation.tbd re-exports that constant from the private
        // _LocationEssentials.framework, and the linker turns the reference
        // into a strong bind.  On iOS 27 the symbol is no longer exported, so
        // dyld aborts the app before main().  A literal keeps the app free of
        // the private framework.
        req.manager.desiredAccuracy = 100.0;
        if (status == kCLAuthorizationStatusNotDetermined) {
            [req.manager requestWhenInUseAuthorization];
        } else {
            [req.manager startUpdatingLocation];
        }
    };
    if (onMain) setup(); else dispatch_sync(dispatch_get_main_queue(), setup);

    BOOL timedOut = NO;
    if (onMain) {
        NSDate *end = [NSDate dateWithTimeIntervalSinceNow:timeout];
        while (!req.finished && [end timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        timedOut = !req.finished;
        if (timedOut) [req finish];
    } else {
        long wait = dispatch_semaphore_wait(req.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)));
        timedOut = (wait != 0);
    }

    void (^teardown)(void) = ^{
        [req.manager stopUpdatingLocation];
        req.manager.delegate = nil;
    };
    if (onMain) teardown(); else dispatch_sync(dispatch_get_main_queue(), teardown);

    if (timedOut && req.best == nil) {
        return @{@"ok": @NO, @"error": @"no location fix (timeout)",
                 @"permission": @(status != kCLAuthorizationStatusDenied)};
    }
    if (req.best == nil) {
        return @{@"ok": @NO, @"error": req.error.localizedDescription ?: @"no location fix"};
    }
    CLLocation *loc = req.best;
    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    NSMutableDictionary *out = [@{
        @"ok": @YES,
        @"lat": @(loc.coordinate.latitude),
        @"lon": @(loc.coordinate.longitude),
        @"accuracy": @(loc.horizontalAccuracy),
        @"provider": @"ios",
        @"time": @((long long)(loc.timestamp.timeIntervalSince1970 * 1000)),
        @"age_ms": @(MAX(0, now - (long long)(loc.timestamp.timeIntervalSince1970 * 1000))),
        @"altitude": @(loc.altitude),
        @"speed": @(MAX(0, loc.speed)),
        @"bearing": @(MAX(0, loc.course)),
    } mutableCopy];
    if (@available(iOS 13.4, *)) {
        if (loc.courseAccuracy >= 0) out[@"bearing_accuracy"] = @(loc.courseAccuracy);
    }
    return out;
}

+ (NSDictionary *)locationStatus {
    CLAuthorizationStatus status = VGLocationAuthorizationStatus();
    return @{@"ok": @YES, @"permission": @(status == kCLAuthorizationStatusAuthorizedWhenInUse ||
                                             status == kCLAuthorizationStatusAuthorizedAlways),
             @"enabled": @([CLLocationManager locationServicesEnabled]),
             @"status": @(status), @"provider": @"ios"};
}

#pragma mark - contacts

+ (NSDictionary *)contactsWithLimit:(NSInteger)limit query:(NSString *)query {
    CNAuthorizationStatus status = [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts];
    if (status == CNAuthorizationStatusDenied || status == CNAuthorizationStatusRestricted) {
        return @{@"ok": @NO, @"error": @"contacts permission not granted"};
    }
    if (status == CNAuthorizationStatusNotDetermined) {
        [[CNContactStore new] requestAccessForEntityType:CNEntityTypeContacts completionHandler:^(BOOL granted __unused, NSError *error __unused) {}];
        return @{@"ok": @NO, @"error": @"contacts permission requested; approve it on the device"};
    }

    NSInteger max = MAX(1, MIN(limit <= 0 ? 200 : limit, 5000));
    CNContactStore *store = [CNContactStore new];
    NSArray<id<CNKeyDescriptor>> *keys = @[
        CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey,
        CNContactMiddleNameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey,
    ];
    CNContactFetchRequest *req = [[CNContactFetchRequest alloc] initWithKeysToFetch:keys];
    NSString *q = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
    NSMutableArray *out = [NSMutableArray array];
    NSError *err = nil;
    BOOL ok = [store enumerateContactsWithFetchRequest:req error:&err usingBlock:^(CNContact *contact, BOOL *stop) {
        if ((NSInteger)out.count >= max) { *stop = YES; return; }
        NSString *name = [[NSString stringWithFormat:@"%@ %@", contact.givenName ?: @"", contact.familyName ?: @""]
                          stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (name.length == 0) name = contact.organizationName ?: @"";
        if (q.length && ![name.lowercaseString containsString:q] &&
            ![contact.organizationName.lowercaseString containsString:q]) return;
        for (CNLabeledValue<CNPhoneNumber *> *phone in contact.phoneNumbers) {
            if ((NSInteger)out.count >= max) { *stop = YES; break; }
            NSString *label = phone.label ?: @"";
            // Contacts stores built-in labels as _ $!<Name>!$_ (e.g. Main,
            // Mobile, iPhone). Normalize every one, not just three.
            if ([label hasPrefix:@"_$!<"] && [label hasSuffix:@">!$_"] && label.length > 8) {
                label = [[label substringWithRange:NSMakeRange(4, label.length - 8)] lowercaseString];
            }
            [out addObject:@{
                @"name": name,
                @"number": phone.value.stringValue ?: @"",
                @"type": @0,
                @"label": label,
                @"contact_id": contact.identifier ?: @"",
            }];
        }
    }];
    if (!ok) return @{@"ok": @NO, @"error": err.localizedDescription ?: @"contacts unavailable"};
    return @{@"ok": @YES, @"contacts": out, @"count": @(out.count)};
}

#pragma mark - apps

+ (NSDictionary *)appsWithLimit:(NSInteger)limit {
    NSInteger max = MAX(1, MIN(limit <= 0 ? 2000 : limit, 5000));
    NSMutableArray *apps = [NSMutableArray array];

    // Public API cannot enumerate installed apps.  On TrollStore/jailbroken
    // devices LSApplicationWorkspace is present and gives the real list.
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (workspaceClass != Nil) {
        id workspace = [workspaceClass performSelector:@selector(defaultWorkspace)];
        if ([workspace respondsToSelector:@selector(allInstalledApplications)]) {
            NSArray *installed = [workspace performSelector:@selector(allInstalledApplications)];
            for (id app in installed) {
                if ((NSInteger)apps.count >= max) break;
                NSString *bundleId = [app respondsToSelector:@selector(bundleIdentifier)]
                    ? [app performSelector:@selector(bundleIdentifier)] : @"";
                NSString *name = [app respondsToSelector:@selector(localizedName)]
                    ? [app performSelector:@selector(localizedName)] : bundleId;
                if (bundleId.length == 0) continue;
                [apps addObject:@{@"package": bundleId, @"label": name ?: bundleId,
                                  @"system": @NO, @"enabled": @YES}];
            }
        }
    }
    if (apps.count == 0) {
        NSDictionary *info = [NSBundle mainBundle].infoDictionary;
        [apps addObject:@{@"package": info[@"CFBundleIdentifier"] ?: @"com.vncguard.ios",
                          @"label": info[@"CFBundleDisplayName"] ?: @"VNC Guard",
                          @"system": @NO, @"enabled": @YES}];
    }
    return @{@"ok": @YES, @"apps": apps, @"count": @(apps.count),
             @"limited": @(workspaceClass == Nil)};
}

+ (NSDictionary *)appDetails:(NSString *)bundleId {
    if (bundleId.length == 0) return @{@"ok": @NO, @"error": @"bundle id required"};
    if ([bundleId isEqualToString:[NSBundle mainBundle].bundleIdentifier ?: @""]) {
        NSDictionary *info = [NSBundle mainBundle].infoDictionary;
        return @{@"ok": @YES, @"package": bundleId,
                 @"label": info[@"CFBundleDisplayName"] ?: @"VNC Guard",
                 @"version": info[@"CFBundleShortVersionString"] ?: @"",
                 @"version_code": info[@"CFBundleVersion"] ?: @"",
                 @"system": @NO, @"enabled": @YES,
                 @"data_dir": NSHomeDirectory()};
    }
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (workspaceClass != Nil) {
        id workspace = [workspaceClass performSelector:@selector(defaultWorkspace)];
        if ([workspace respondsToSelector:@selector(applicationForBundleIdentifier:)]) {
            id app = [workspace performSelector:@selector(applicationForBundleIdentifier:) withObject:bundleId];
            if (app != nil) {
                NSString *name = [app respondsToSelector:@selector(localizedName)]
                    ? [app performSelector:@selector(localizedName)] : bundleId;
                return @{@"ok": @YES, @"package": bundleId, @"label": name ?: bundleId,
                         @"system": @NO, @"enabled": @YES};
            }
        }
    }
    return @{@"ok": @NO, @"error": @"app not found or not enumerable on this iOS build"};
}

#pragma mark - clipboard / misc

+ (NSDictionary *)clipboardGet {
    if (![NSThread isMainThread]) {
        __block NSDictionary *out = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{ out = [self clipboardGet]; });
        return out ?: @{@"ok": @NO, @"error": @"clipboard unavailable"};
    }
    UIPasteboard *pb = UIPasteboard.generalPasteboard;
    NSString *text = pb.string ?: @"";
    return @{@"ok": @YES, @"text": text, @"length": @(text.length)};
}

+ (NSDictionary *)clipboardSet:(NSString *)text {
    if (![NSThread isMainThread]) {
        __block NSDictionary *out = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{ out = [self clipboardSet:text]; });
        return out ?: @{@"ok": @NO, @"error": @"clipboard unavailable"};
    }
    UIPasteboard.generalPasteboard.string = text ?: @"";
    return @{@"ok": @YES, @"length": @((text ?: @"").length)};
}

+ (NSDictionary *)openURL:(NSString *)url {
    if (url.length == 0) return @{@"ok": @NO, @"error": @"url required"};
    NSURL *u = [NSURL URLWithString:url];
    if (u == nil) return @{@"ok": @NO, @"error": @"invalid url"};
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil];
    });
    return @{@"ok": @YES, @"url": url};
}

+ (NSDictionary *)battery {
    if (![NSThread isMainThread]) {
        __block NSDictionary *out = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{ out = [self battery]; });
        return out ?: @{@"ok": @NO, @"error": @"battery unavailable"};
    }
    UIDevice *dev = UIDevice.currentDevice;
    dev.batteryMonitoringEnabled = YES;
    return @{@"ok": @YES, @"battery": @{
                 @"level": @(dev.batteryLevel < 0 ? -1 : (NSInteger)lroundf(dev.batteryLevel * 100)),
                 @"status": @(dev.batteryState),
                 @"plugged": @(dev.batteryState == UIDeviceBatteryStateCharging ||
                               dev.batteryState == UIDeviceBatteryStateFull)}};
}

+ (NSDictionary *)permissions {
    return @{@"ok": @YES, @"perms": [VGDeviceInfo json][@"perms"] ?: @{}};
}

+ (NSDictionary *)vibrate:(NSInteger)milliseconds {
    AudioServicesPlaySystemSound(kSystemSoundID_Vibrate);
    return @{@"ok": @YES, @"ms": @(MAX(50, MIN(milliseconds, 10000)))};
}

#pragma mark - photos

+ (NSDictionary *)photoLibrarySummary {
    PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
    if (status == PHAuthorizationStatusDenied || status == PHAuthorizationStatusRestricted) {
        return @{@"ok": @NO, @"error": @"photos permission not granted"};
    }
    if (status == PHAuthorizationStatusNotDetermined) {
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus s __unused) {}];
        return @{@"ok": @NO, @"error": @"photos permission requested; approve it on the device"};
    }
    PHFetchOptions *opts = [PHFetchOptions new];
    opts.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"creationDate" ascending:NO]];
    opts.fetchLimit = 200;
    PHFetchResult<PHAsset *> *assets = [PHAsset fetchAssetsWithOptions:opts];
    NSMutableArray *items = [NSMutableArray array];
    [assets enumerateObjectsUsingBlock:^(PHAsset *asset, NSUInteger idx __unused, BOOL *stop __unused) {
        [items addObject:@{
            @"id": asset.localIdentifier ?: @"",
            @"w": @(asset.pixelWidth), @"h": @(asset.pixelHeight),
            @"type": @(asset.mediaType),
            @"created": @((long long)([asset.creationDate timeIntervalSince1970] * 1000)),
            @"favorite": @(asset.isFavorite),
        }];
    }];
    return @{@"ok": @YES, @"assets": items, @"count": @(items.count),
             @"total": @(assets.count)};
}

+ (NSDictionary *)exportPhoto:(NSString *)identifier toPath:(NSString *)path {
    if (identifier.length == 0) return @{@"ok": @NO, @"error": @"asset id required"};
    PHFetchResult<PHAsset *> *result = [PHAsset fetchAssetsWithLocalIdentifiers:@[identifier] options:nil];
    PHAsset *asset = result.firstObject;
    if (asset == nil) return @{@"ok": @NO, @"error": @"asset not found"};
    NSError *err = nil;
    NSString *dest = [VGFiles resolve:path forWrite:YES error:&err];
    if (dest == nil) return @{@"ok": @NO, @"error": err.localizedDescription ?: @"bad path"};

    __block NSDictionary *out = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    PHImageRequestOptions *opts = [PHImageRequestOptions new];
    opts.networkAccessAllowed = YES;
    opts.synchronous = NO;
    // One callback with the original bytes: the default opportunistic mode
    // delivers a degraded image first and then a second, full-size one.
    opts.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
    opts.resizeMode = PHImageRequestOptionsResizeModeNone;
    [[PHImageManager defaultManager] requestImageDataAndOrientationForAsset:asset
                                                                   options:opts
                                                             resultHandler:^(NSData *data, NSString *uti, CGImagePropertyOrientation orientation, NSDictionary *info) {
        if (data.length) {
            if ([data writeToFile:dest atomically:YES]) {
                // The bytes are the asset's original encoding (often HEIC even
                // when the caller guessed .jpg): report what it really is so
                // the controller can name the download correctly.
                UTType *type = uti.length ? [UTType typeWithIdentifier:uti] : nil;
                NSString *ext = type.preferredFilenameExtension ?: dest.pathExtension ?: @"";
                out = @{@"ok": @YES, @"path": dest, @"size": @(data.length),
                        @"uti": uti ?: @"", @"ext": ext};
            } else {
                out = @{@"ok": @NO, @"error": @"cannot write photo"};
            }
        } else {
            out = @{@"ok": @NO, @"error": @"cannot read photo"};
        }
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
    return out ?: @{@"ok": @NO, @"error": @"photo export timed out"};
}

@end
