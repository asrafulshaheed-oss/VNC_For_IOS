#import "VGDeviceInfo.h"
#import "VGConfig.h"

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Photos/Photos.h>
#import <Contacts/Contacts.h>
#import <CoreLocation/CoreLocation.h>
#import <SystemConfiguration/SystemConfiguration.h>

#import <ifaddrs.h>
#import <arpa/inet.h>
#import <net/if.h>
#import <sys/sysctl.h>
#import <mach/mach.h>

@implementation VGDeviceInfo

+ (NSString *)modelIdentifier {
    size_t size = 0;
    sysctlbyname("hw.machine", NULL, &size, NULL, 0);
    if (size == 0) return @"iPhone";
    char *name = malloc(size);
    if (name == NULL) return @"iPhone";
    sysctlbyname("hw.machine", name, &size, NULL, 0);
    NSString *s = [NSString stringWithUTF8String:name] ?: @"iPhone";
    free(name);
    return s;
}

+ (NSString *)iosVersion {
    return UIDevice.currentDevice.systemVersion ?: @"";
}

+ (NSArray<NSString *> *)ipAddresses {
    NSMutableArray *out = [NSMutableArray array];
    struct ifaddrs *head = NULL;
    if (getifaddrs(&head) != 0 || head == NULL) return out;
    for (struct ifaddrs *ifa = head; ifa != NULL; ifa = ifa->ifa_next) {
        if (ifa->ifa_addr == NULL || ifa->ifa_addr->sa_family != AF_INET) continue;
        if (!(ifa->ifa_flags & IFF_UP) || (ifa->ifa_flags & IFF_LOOPBACK)) continue;
        char buf[INET_ADDRSTRLEN] = {0};
        struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
        if (inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf))) {
            [out addObject:[NSString stringWithUTF8String:buf]];
        }
    }
    freeifaddrs(head);
    return out;
}

+ (NSDictionary *)networkJson {
    BOOL connected = NO;
    NSString *type = @"none";
    struct ifaddrs *head = NULL;
    if (getifaddrs(&head) == 0 && head != NULL) {
        for (struct ifaddrs *ifa = head; ifa != NULL; ifa = ifa->ifa_next) {
            if (ifa->ifa_addr == NULL) continue;
            if (!(ifa->ifa_flags & IFF_UP) || (ifa->ifa_flags & IFF_LOOPBACK)) continue;
            NSString *name = [NSString stringWithUTF8String:ifa->ifa_name] ?: @"";
            if ([name isEqualToString:@"en0"]) { connected = YES; type = @"wifi"; }
            else if ([name hasPrefix:@"pdp_ip"]) { connected = YES; if ([type isEqualToString:@"none"]) type = @"cellular"; }
            else if (ifa->ifa_addr->sa_family == AF_INET) { connected = YES; if ([type isEqualToString:@"none"]) type = @"other"; }
        }
        freeifaddrs(head);
    }
    return @{@"connected": @(connected), @"type": type, @"metered": @([type isEqualToString:@"cellular"])};
}

+ (NSDictionary *)json {
    // UIScreen/UIApplication/UIDevice are main-thread API; `info` is also
    // called from the link's receive thread during the handshake.
    if (![NSThread isMainThread]) {
        __block NSDictionary *out = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{ out = [self json]; });
        return out ?: @{};
    }
    VGConfig *cfg = [VGConfig shared];
    UIDevice *dev = UIDevice.currentDevice;
    dev.batteryMonitoringEnabled = YES;
    UIScreen *screen = UIScreen.mainScreen;
    CGRect bounds = screen.bounds;
    CGFloat scale = screen.scale;

    unsigned long long totalMem = NSProcessInfo.processInfo.physicalMemory;
    unsigned long long freeMem = 0;
    mach_port_t host = mach_host_self();
    vm_size_t pageSize = 0;
    host_page_size(host, &pageSize);
    vm_statistics64_data_t vmstat;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vmstat, &count) == KERN_SUCCESS) {
        freeMem = (unsigned long long)vmstat.free_count * pageSize;
    }

    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfFileSystemForPath:NSHomeDirectory() error:NULL];
    unsigned long long totalDisk = [attrs[NSFileSystemSize] unsignedLongLongValue];
    unsigned long long freeDisk = [attrs[NSFileSystemFreeSize] unsignedLongLongValue];

    NSDictionary *bundle = [NSBundle mainBundle].infoDictionary;
    NSString *version = [NSString stringWithFormat:@"%@ (%@)",
                         bundle[@"CFBundleShortVersionString"] ?: @"1.0",
                         bundle[@"CFBundleVersion"] ?: @"1"];

    NSString *orientation = @"portrait";
    UIInterfaceOrientation o = UIInterfaceOrientationPortrait;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            o = ((UIWindowScene *)scene).interfaceOrientation;
            break;
        }
    }
    if (UIInterfaceOrientationIsLandscape(o)) orientation = @"landscape";

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"name"] = cfg.deviceName;
    d[@"instance"] = cfg.instanceId;
    d[@"platform"] = @"ios";
    d[@"model"] = [self modelIdentifier];
    d[@"manufacturer"] = @"Apple";
    d[@"brand"] = @"Apple";
    d[@"device"] = dev.model ?: @"iPhone";
    d[@"product"] = [self modelIdentifier];
    d[@"hardware"] = [self modelIdentifier];
    d[@"ios"] = [self iosVersion];
    d[@"os"] = [self iosVersion];
    d[@"sdk"] = @(NSProcessInfo.processInfo.operatingSystemVersion.majorVersion);
    d[@"app_version"] = version;
    d[@"bundle"] = bundle[@"CFBundleIdentifier"] ?: @"com.vncguard.ios";
    d[@"uptime"] = @((long long)NSProcessInfo.processInfo.systemUptime);
    d[@"time"] = @((long long)(NSDate.date.timeIntervalSince1970 * 1000));
    d[@"root"] = @NO;
    d[@"admin"] = @NO;
    d[@"accessibility"] = @NO;
    d[@"all_files"] = @NO;
    d[@"screen"] = @{
        @"w": @((NSInteger)(bounds.size.width * scale)),
        @"h": @((NSInteger)(bounds.size.height * scale)),
        @"dpi": @((NSInteger)(scale * 160)),
        @"scale": @(scale),
        @"rotation": orientation,
        @"locked": @NO,
    };
    d[@"battery"] = @{
        @"level": @(dev.batteryLevel < 0 ? -1 : (NSInteger)lroundf(dev.batteryLevel * 100)),
        @"status": @(dev.batteryState),
        @"plugged": @(dev.batteryState == UIDeviceBatteryStateCharging || dev.batteryState == UIDeviceBatteryStateFull),
    };
    d[@"storage"] = @{@"total": @(totalDisk), @"free": @(freeDisk), @"path": NSHomeDirectory()};
    d[@"memory"] = @{@"total": @(totalMem), @"avail": @(freeMem)};
    d[@"network"] = [self networkJson];
    d[@"ips"] = [self ipAddresses];

    NSMutableDictionary *perms = [NSMutableDictionary dictionary];
    perms[@"camera"] = @([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]);
    perms[@"mic"] = @([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]);
    perms[@"photos"] = @([PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite]);
    perms[@"contacts"] = @([CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts]);
    perms[@"location"] = @([CLLocationManager new].authorizationStatus);
    d[@"perms"] = perms;

    d[@"caps"] = [self capabilities];
    d[@"limits"] = [self limits];
    return d;
}

+ (NSArray<NSString *> *)capabilities {
    return @[@"screen", @"camera", @"mic", @"files", @"contacts", @"location",
             @"clipboard", @"find", @"apps", @"battery", @"open_url", @"screenshot"];
}

+ (NSDictionary *)limits {
    return @{
        @"platform": @"ios",
        @"screen": @"consent",
        @"camera": @"foreground",
        @"mic": @"background",
        @"shell": @"restricted",
        @"sms": @"no",
        @"calls": @"no",
        @"notifications": @"local",
        @"input": @"no",
        @"apps": @"limited",
        @"admin": @"no",
        @"device_owner": @"no",
        @"uninstall": @"no",
        @"boot": @"no",
        @"background": @"audio",
    };
}

@end
