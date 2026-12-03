#import "VGCommandDispatcher.h"
#import "VGAgent.h"
#import "VGConfig.h"
#import "VGFiles.h"
#import "VGTransfers.h"
#import "VGDeviceInfo.h"
#import "VGSystem.h"
#import "VGFind.h"
#import "VGCrypto.h"
#import "VGKeepAlive.h"
#import "VGLog.h"
#import "VGSelfTest.h"
#import "VGBackground.h"

#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

static const NSInteger kVGWorkers = 8;

@protocol VGLSWorkspace <NSObject>
- (BOOL)openApplicationWithBundleID:(NSString *)bundleId;
@end

@interface VGCommandDispatcher ()
@property (nonatomic, weak, readwrite) VGLink *link;
@property (nonatomic, strong) VGTransfers *transfers;
@property (nonatomic, strong) dispatch_queue_t work;
@property (nonatomic, strong) dispatch_semaphore_t slots;
@property (nonatomic, assign) BOOL closed;
@end

@implementation VGCommandDispatcher

- (instancetype)initWithLink:(VGLink *)link {
    self = [super init];
    if (self) {
        _link = link;
        _transfers = [[VGTransfers alloc] initWithLink:link];
        _work = dispatch_queue_create("vncguard.cmd", DISPATCH_QUEUE_CONCURRENT);
        _slots = dispatch_semaphore_create(kVGWorkers);
    }
    return self;
}

- (void)shutdown {
    self.closed = YES;
    [self.transfers shutdown];
}

#pragma mark - intake

- (void)onJson:(NSDictionary *)json {
    if (self.closed || ![json isKindOfClass:[NSDictionary class]]) return;
    NSString *t = json[@"t"];
    if ([t isEqualToString:@"ping"]) {
        [self.link sendJson:@{@"t": @"pong",
                              @"ts": json[@"ts"] ?: @((long long)(NSDate.date.timeIntervalSince1970 * 1000))}];
        return;
    }
    if ([t isEqualToString:@"pong"]) return;
    if ([t isEqualToString:@"ack"] || [t isEqualToString:@"file_done"] || [t isEqualToString:@"file_error"]) {
        [self.transfers onJson:json];
        return;
    }
    NSString *cmd = json[@"cmd"];
    if (![cmd isKindOfClass:[NSString class]] || cmd.length == 0) return;
    NSDictionary *args = [json[@"args"] isKindOfClass:[NSDictionary class]] ? json[@"args"] : @{};
    NSString *rid = [json[@"id"] isKindOfClass:[NSString class]] ? json[@"id"] : @"";
    if (rid.length == 0) rid = [NSString stringWithFormat:@"req-%@", NSUUID.UUID.UUIDString.lowercaseString];

    // Fast path: these must not wait for a worker.
    if ([cmd isEqualToString:@"screen_ack"]) {
        [[VGAgent shared].screen ack:[args[@"seq"] longLongValue] forLink:self.link];
        return;
    }
    if ([cmd isEqualToString:@"file_put"]) {
        [self done:rid data:[self.transfers beginUpload:args]];
        return;
    }
    if ([cmd isEqualToString:@"file_get"]) {
        [self done:rid data:[self.transfers beginDownload:rid args:args]];
        return;
    }
    if ([cmd isEqualToString:@"file_end"]) {
        NSString *tid = args[@"tid"] ?: rid;
        [self done:rid data:[self.transfers endUpload:tid args:args]];
        return;
    }
    if ([cmd isEqualToString:@"file_cancel"]) {
        [self.transfers cancel:args[@"tid"] ?: rid];
        [self ok:rid data:@{@"ok": @YES}];
        return;
    }
    if ([cmd isEqualToString:@"cancel"]) {
        [self err:rid message:@"nothing to cancel"];
        return;
    }
    if ([cmd isEqualToString:@"ping"]) {
        [self ok:rid data:@{@"pong": @YES,
                            @"ts": @((long long)(NSDate.date.timeIntervalSince1970 * 1000))}];
        return;
    }

    if (dispatch_semaphore_wait(self.slots, DISPATCH_TIME_NOW) != 0) {
        [self err:rid message:@"busy: too many concurrent commands"];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.work, ^{
        typeof(self) self_ = weakSelf;
        if (self_ == nil) return;
        @try {
            NSDictionary *result = [self_ execute:cmd args:args];
            BOOL ok = result[@"ok"] ? [result[@"ok"] boolValue] : YES;
            if (!ok) {
                VGLOG(@"cmd %@ failed: %@", cmd, result[@"error"] ?: result[@"status"] ?: @"error");
            }
            [self_ done:rid data:result success:ok];
        } @catch (NSException *e) {
            VGLOG(@"cmd %@ raised: %@", cmd, e.reason ?: @"exception");
            [self_ err:rid message:e.reason ?: @"command failed"];
        } @finally {
            if (self_) dispatch_semaphore_signal(self_.slots);
        }
    });
}

- (void)onBinary:(uint8_t)type payload:(NSData *)payload {
    if (type == 3) [self.transfers onChunk:payload];   // T_FILE_UP
}

#pragma mark - responses

- (void)ok:(NSString *)rid data:(NSDictionary *)data {
    NSMutableDictionary *o = [@{@"id": rid ?: @"", @"ok": @YES} mutableCopy];
    if (data) o[@"data"] = data;
    [self.link sendJson:o];
}

- (void)err:(NSString *)rid message:(NSString *)message {
    [self.link sendJson:@{@"id": rid ?: @"", @"ok": @NO,
                          @"error": message ?: @"error"}];
}

- (void)done:(NSString *)rid data:(NSDictionary *)data {
    BOOL ok = data[@"ok"] ? [data[@"ok"] boolValue] : YES;
    [self done:rid data:data success:ok];
}

- (void)done:(NSString *)rid data:(NSDictionary *)data success:(BOOL)success {
    NSMutableDictionary *o = [@{@"id": rid ?: @"", @"ok": @(success), @"done": @YES} mutableCopy];
    if (data) o[@"data"] = data;
    [self.link sendJson:o];
}

- (NSDictionary *)unsupported:(NSString *)what {
    return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@ is not available on iOS", what],
             @"unsupported": @YES};
}

#pragma mark - dispatch

- (NSDictionary *)execute:(NSString *)cmd args:(NSDictionary *)args {
    VGAgent *agent = [VGAgent shared];

    if ([cmd isEqualToString:@"info"]) return [VGDeviceInfo json];
    if ([cmd isEqualToString:@"log"]) {
        NSArray<NSString *> *lines = [VGLog recent];
        return @{@"ok": @YES, @"log": [lines componentsJoinedByString:@"\n"],
                 @"lines": lines, @"count": @(lines.count)};
    }
    if ([cmd isEqualToString:@"selftest"] || [cmd isEqualToString:@"diag"] ||
        [cmd isEqualToString:@"diagnostics"]) {
        return [VGSelfTest run];
    }
    if ([cmd isEqualToString:@"ping2"]) {
        return @{@"ok": @YES, @"ts": @((long long)(NSDate.date.timeIntervalSince1970 * 1000))};
    }

    if ([cmd isEqualToString:@"bg_status"]) {
        // Background/reboot-survival diagnostics: BGTaskScheduler registration,
        // location relaunch state, and the APNs token (empty without push).
        return @{@"ok": @YES,
                 @"status": [[VGBackground shared] status],
                 @"task_error": [VGBackground shared].submitError ?: @"",
                 @"push_token": [[VGBackground shared] pushToken] ?: @""};
    }

    // screen
    if ([cmd isEqualToString:@"screen_start"]) {
        [agent.camera stopAll];
        return [agent.screen start:args forLink:self.link];
    }
    if ([cmd isEqualToString:@"screen_stop"]) {
        return [agent.screen stopForLink:self.link];
    }
    if ([cmd isEqualToString:@"render_start"]) {
        [agent.camera stopAll];
        return [agent.screen startRender:args forLink:self.link];
    }
    if ([cmd isEqualToString:@"render_stop"]) {
        return [agent.screen stopRenderForLink:self.link];
    }
    if ([cmd isEqualToString:@"screen_info"]) return [agent.screen info];
    if ([cmd isEqualToString:@"screenshot"]) {
        NSInteger q = args[@"quality"] ? [args[@"quality"] integerValue] : 70;
        return [agent.screen screenshot:q];
    }

    // camera
    if ([cmd isEqualToString:@"camera_render_start"] || [cmd isEqualToString:@"camera-render"]) {
        [agent.screen stopAll];
        return [agent.camera start:args forLink:self.link];
    }
    if ([cmd isEqualToString:@"camera_render_stop"] || [cmd isEqualToString:@"camera-renderstop"]) {
        return [agent.camera stopForLink:self.link];
    }
    if ([cmd isEqualToString:@"camera"]) {
        NSInteger q = args[@"quality"] ? [args[@"quality"] integerValue] : 80;
        return [agent.camera capture:args[@"facing"] ?: @"back" quality:q];
    }

    // microphone and A/V
    if ([cmd isEqualToString:@"mic_live_start"]) {
        NSDictionary *r = [agent.audio startLiveForLink:self.link];
        if ([r[@"ok"] boolValue]) [[VGKeepAlive shared] ensure];
        return r;
    }
    if ([cmd isEqualToString:@"mic_stop"]) {
        return [agent.audio stopForLink:self.link];
    }
    if ([cmd isEqualToString:@"mic_record"]) {
        double seconds = args[@"seconds"] ? [args[@"seconds"] doubleValue] : 5;
        return [agent.audio recordForSeconds:seconds];
    }
    if ([cmd isEqualToString:@"mic_video_start"] || [cmd isEqualToString:@"mic_video_record"]) {
        double seconds = args[@"seconds"] ? [args[@"seconds"] doubleValue] : 0;
        // "record" without a duration means a short clip; "start" without a
        // duration means a live stream.
        if (seconds <= 0 && [cmd isEqualToString:@"mic_video_record"]) seconds = 5;
        if (seconds > 0) {
            [agent.camera stopAll];
            [agent.audio stopAll];
            return [agent.video recordForSeconds:seconds args:args];
        }
        [agent.screen stopAll];
        NSDictionary *cam = [agent.camera start:args forLink:self.link];
        if (![cam[@"ok"] boolValue]) return cam;
        NSDictionary *mic = [agent.audio startLiveForLink:self.link];
        if (![mic[@"ok"] boolValue]) {
            [agent.camera stopForLink:self.link];
            return mic;
        }
        [[VGKeepAlive shared] ensure];
        return @{@"ok": @YES, @"live": @YES, @"camera": cam, @"audio": mic,
                 @"facing": cam[@"facing"] ?: @"back"};
    }
    if ([cmd isEqualToString:@"mic_video_stop"]) {
        [agent.video stop];
        [agent.camera stopAll];
        [agent.audio stopAll];
        return @{@"ok": @YES};
    }

    // files
    if ([cmd isEqualToString:@"file_list"]) {
        NSInteger limit = args[@"limit"] ? [args[@"limit"] integerValue] : 1000;
        return [VGFiles list:args[@"path"] ?: @"" limit:limit];
    }
    if ([cmd isEqualToString:@"file_stat"]) return [VGFiles stat:args[@"path"] ?: @""];
    if ([cmd isEqualToString:@"file_read"]) {
        NSInteger length = args[@"length"] ? [args[@"length"] integerValue] : 256 * 1024;
        return [VGFiles read:args[@"path"] ?: @""
                     offset:[args[@"offset"] longLongValue]
                     length:length];
    }
    if ([cmd isEqualToString:@"file_write"]) {
        NSData *data = [VGCrypto dataFromBase64:args[@"data_b64"] ?: @""] ?: [NSData data];
        return [VGFiles write:args[@"path"] ?: @"" offset:[args[@"offset"] longLongValue] data:data];
    }
    if ([cmd isEqualToString:@"file_delete"]) {
        return [VGFiles deletePath:args[@"path"] ?: @""
                         recursive:[args[@"recursive"] boolValue]
                           confirm:[args[@"confirm"] boolValue]];
    }
    if ([cmd isEqualToString:@"file_mkdir"]) return [VGFiles mkdirs:args[@"path"] ?: @""];
    if ([cmd isEqualToString:@"file_rename"]) {
        return [VGFiles rename:args[@"from"] ?: @"" to:args[@"to"] ?: @""];
    }
    if ([cmd isEqualToString:@"file_zip"]) {
        return [VGFiles zip:args[@"path"] ?: @"" dest:args[@"dest"] ?: @""];
    }
    if ([cmd isEqualToString:@"file_search"]) {
        NSInteger limit = args[@"limit"] ? [args[@"limit"] integerValue] : 300;
        return [VGFiles search:args[@"root"] ?: @""
                         query:args[@"query"] ?: @""
                       content:[args[@"content"] boolValue]
                         limit:limit
                    ignoreCase:args[@"ignore_case"] ? [args[@"ignore_case"] boolValue] : YES
                       maxSize:[args[@"max_size"] integerValue]];
    }

    // system information and permissions
    if ([cmd isEqualToString:@"battery"]) return [VGSystem battery];
    if ([cmd isEqualToString:@"permissions"]) return [VGSystem permissions];
    if ([cmd isEqualToString:@"contacts"]) {
        NSInteger limit = args[@"limit"] ? [args[@"limit"] integerValue] : 200;
        return [VGSystem contactsWithLimit:limit query:args[@"query"] ?: @""];
    }
    if ([cmd isEqualToString:@"location"]) {
        double timeout = args[@"timeout"] ? [args[@"timeout"] doubleValue] : 20;
        return [VGSystem locationWithTimeout:timeout];
    }
    if ([cmd isEqualToString:@"location_status"]) return [VGSystem locationStatus];
    if ([cmd isEqualToString:@"apps"]) {
        NSInteger limit = args[@"limit"] ? [args[@"limit"] integerValue] : 2000;
        return [VGSystem appsWithLimit:limit];
    }
    if ([cmd isEqualToString:@"app_details"]) return [VGSystem appDetails:args[@"package"] ?: @""];
    if ([cmd isEqualToString:@"app_open"]) {
        NSString *bundleId = args[@"package"] ?: @"";
        if (bundleId.length == 0) return @{@"ok": @NO, @"error": @"package required"};
        Class ws = NSClassFromString(@"LSApplicationWorkspace");
        if (ws != Nil) {
            id workspace = [ws performSelector:@selector(defaultWorkspace)];
            if ([workspace respondsToSelector:@selector(openApplicationWithBundleID:)]) {
                BOOL ok = [(id<VGLSWorkspace>)workspace openApplicationWithBundleID:bundleId];
                return @{@"ok": @(ok), @"error": ok ? @"" : @"cannot open app"};
            }
        }
        return @{@"ok": @NO, @"error": @"opening other apps is not available on this iOS build"};
    }
    if ([cmd isEqualToString:@"clipboard_get"]) return [VGSystem clipboardGet];
    if ([cmd isEqualToString:@"clipboard_set"]) return [VGSystem clipboardSet:args[@"text"] ?: @""];
    if ([cmd isEqualToString:@"open_url"]) return [VGSystem openURL:args[@"url"] ?: @""];
    if ([cmd isEqualToString:@"vibrate"]) {
        NSInteger ms = args[@"ms"] ? [args[@"ms"] integerValue] : 800;
        return [VGSystem vibrate:ms];
    }
    if ([cmd isEqualToString:@"find"]) {
        NSInteger secs = args[@"seconds"] ? [args[@"seconds"] integerValue] : 10;
        NSMutableDictionary *out = [[VGFind startForSeconds:secs] mutableCopy];
        NSDictionary *loc = [VGSystem locationWithTimeout:10];
        if (loc[@"ok"]) out[@"location"] = loc;
        return out;
    }
    if ([cmd isEqualToString:@"find_stop"]) return [VGFind stop];
    if ([cmd isEqualToString:@"notification_send"]) {
        [self postLocalNotification:args[@"title"] ?: @"VNC Guard" body:args[@"text"] ?: @""];
        return @{@"ok": @YES};
    }
    if ([cmd isEqualToString:@"photos"]) return [VGSystem photoLibrarySummary];
    if ([cmd isEqualToString:@"photo_export"]) {
        return [VGSystem exportPhoto:args[@"id"] ?: @"" toPath:args[@"path"] ?: @""];
    }
    if ([cmd isEqualToString:@"brightness"]) {
        NSInteger v = args[@"value"] ? [args[@"value"] integerValue] : 128;
        v = MAX(1, MIN(v, 255));
        dispatch_async(dispatch_get_main_queue(), ^{
            UIScreen.mainScreen.brightness = (CGFloat)v / 255.0;
        });
        return @{@"ok": @YES, @"value": @(v)};
    }
    if ([cmd isEqualToString:@"wifi"]) {
        NSDictionary *net = [VGDeviceInfo networkJson];
        return @{@"ok": @YES, @"enabled": net[@"connected"] ?: @NO,
                 @"ssid": @"", @"type": net[@"type"] ?: @"none",
                 @"note": @"iOS does not expose the Wi-Fi SSID to apps"};
    }

    // configuration
    if ([cmd isEqualToString:@"servers"]) return [self serversJson];
    if ([cmd isEqualToString:@"server_add"]) return [self serverAdd:args];
    if ([cmd isEqualToString:@"server_remove"]) return [self serverRemove:args];
    if ([cmd isEqualToString:@"server_toggle"]) return [self serverToggle:args];
    if ([cmd isEqualToString:@"password"]) return [self password:args];
    if ([cmd isEqualToString:@"restart"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [[VGAgent shared] reload]; });
        return @{@"ok": @YES};
    }
    if ([cmd isEqualToString:@"stop"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [[VGAgent shared] stop]; });
        return @{@"ok": @YES,
                 @"note": @"iOS cannot restart the app remotely; open VNC Guard on the device to start it again"};
    }
    if ([cmd isEqualToString:@"open_settings"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSURL *url = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
            if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        });
        return @{@"ok": @YES};
    }

    // Explicitly unsupported on iOS: say why instead of pretending.
    if ([cmd hasPrefix:@"shell"] || [cmd isEqualToString:@"exec"] || [cmd isEqualToString:@"upex"]) {
        return @{@"ok": @NO, @"unsupported": @YES,
                 @"error": @"iOS does not allow apps to run shell commands or other executables"};
    }
    if ([cmd hasPrefix:@"sms"] || [cmd isEqualToString:@"calls"] ||
        [cmd isEqualToString:@"notifications"] || [cmd isEqualToString:@"notification_dismiss"]) {
        return @{@"ok": @NO, @"unsupported": @YES,
                 @"error": @"iOS does not give apps access to SMS, call logs or other apps' notifications"};
    }
    if ([cmd isEqualToString:@"input"] || [cmd isEqualToString:@"ime_text"] || [cmd isEqualToString:@"ime_key"]) {
        return @{@"ok": @NO, @"unsupported": @YES,
                 @"error": @"iOS does not allow apps to inject touches or keystrokes into other apps"};
    }
    if ([cmd isEqualToString:@"icon"] || [cmd isEqualToString:@"stealth"] || [cmd isEqualToString:@"guard"]) {
        return @{@"ok": @NO, @"unsupported": @YES,
                 @"error": @"iOS apps cannot hide their icon, silence their notification or block uninstall"};
    }
    if ([cmd hasPrefix:@"app_install"] || [cmd isEqualToString:@"app_uninstall"] ||
        [cmd isEqualToString:@"app_force_stop"] || [cmd isEqualToString:@"app_enable"] ||
        [cmd isEqualToString:@"app_disable"]) {
        return @{@"ok": @NO, @"unsupported": @YES,
                 @"error": @"iOS does not allow one app to install, uninstall or stop another"};
    }
    if ([cmd isEqualToString:@"volume"]) {
        return @{@"ok": @NO, @"unsupported": @YES,
                 @"error": @"iOS does not allow apps to change the system volume"};
    }
    if ([cmd isEqualToString:@"toast"] || [cmd isEqualToString:@"wake"] || [cmd isEqualToString:@"lock"] ||
        [cmd isEqualToString:@"reboot"] || [cmd isEqualToString:@"wipe"] || [cmd isEqualToString:@"logcat"] ||
        [cmd isEqualToString:@"settings_get"] || [cmd isEqualToString:@"mobile_data"] ||
        [cmd isEqualToString:@"admin_status"] || [cmd isEqualToString:@"add_admin"] ||
        [cmd isEqualToString:@"device_owner"] || [cmd isEqualToString:@"device_owner_set"] ||
        [cmd isEqualToString:@"device_owner_clear"] || [cmd isEqualToString:@"camera_disabled"] ||
        [cmd isEqualToString:@"uninstall_blocked"]) {
        return [self unsupported:cmd];
    }
    return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"unknown command: %@", cmd]};
}

#pragma mark - configuration commands

- (NSDictionary *)serversJson {
    NSMutableArray *out = [NSMutableArray array];
    for (VGServer *s in [[VGConfig shared] servers]) {
        NSMutableDictionary *e = [[s dictionary] mutableCopy];
        VGLink *link = [[VGAgent shared] linkForServerId:s.sid];
        if (link) {
            e[@"state"] = [link stateName];
            e[@"session"] = link.session ?: @"";
            e[@"error"] = link.lastError ?: @"";
        } else {
            e[@"state"] = s.enabled ? @"not_started" : @"disabled";
        }
        [out addObject:e];
    }
    return @{@"ok": @YES, @"servers": out, @"max": @5};
}

- (NSDictionary *)serverAdd:(NSDictionary *)args {
    VGServer *server = [VGServer parseType:args[@"type"] ?: @"https"
                                     host:args[@"host"] ?: @""
                                     port:[NSString stringWithFormat:@"%@", args[@"port"] ?: @""]
                                      pin:args[@"pin"] ?: @""
                                 insecure:[args[@"insecure"] boolValue]];
    if (server == nil) return @{@"ok": @NO, @"error": @"invalid host/port"};
    if (args[@"name"]) server.name = args[@"name"];
    NSString *error = [[VGConfig shared] addServer:server];
    if (error.length) return @{@"ok": @NO, @"error": error};
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [[VGAgent shared] reload]; });
    return @{@"ok": @YES, @"server": [server dictionary]};
}

- (NSDictionary *)serverRemove:(NSDictionary *)args {
    NSString *sid = args[@"id"] ?: @"";
    if (sid.length == 0) return @{@"ok": @NO, @"error": @"id required"};
    if ([[VGConfig shared] serverWithId:sid] == nil) return @{@"ok": @NO, @"error": @"unknown server"};
    [[VGConfig shared] removeServer:sid];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [[VGAgent shared] reload]; });
    return @{@"ok": @YES};
}

- (NSDictionary *)serverToggle:(NSDictionary *)args {
    NSString *sid = args[@"id"] ?: @"";
    VGServer *server = [[VGConfig shared] serverWithId:sid];
    if (server == nil) return @{@"ok": @NO, @"error": @"unknown server"};
    server.enabled = [args[@"enabled"] boolValue];
    [[VGConfig shared] updateServer:server];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [[VGAgent shared] reload]; });
    return @{@"ok": @YES, @"enabled": @(server.enabled)};
}

- (NSDictionary *)password:(NSDictionary *)args {
    NSString *old = args[@"old"] ?: @"";
    NSString *fresh = args[@"new"] ?: @"";
    if (fresh.length < 4) return @{@"ok": @NO, @"error": @"new password must be at least 4 characters"};
    NSData *stored = [VGConfig shared].authKey;
    if (stored.length != 32) return @{@"ok": @NO, @"error": @"no password configured"};
    NSData *candidate = [VGCrypto authKeyForPassword:old];
    if (![VGCrypto constantTimeEqual:candidate b:stored]) {
        return @{@"ok": @NO, @"error": @"old password is wrong"};
    }
    NSError *err = nil;
    if (![[VGConfig shared] setPassword:fresh error:&err]) {
        return @{@"ok": @NO, @"error": err.localizedDescription ?: @"cannot save password"};
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [[VGAgent shared] reload]; });
    return @{@"ok": @YES, @"note": @"update the controller password too; links will reconnect"};
}

#pragma mark - notifications

- (void)postLocalNotification:(NSString *)title body:(NSString *)body {
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
                          completionHandler:^(BOOL granted, NSError *error __unused) {
        if (!granted) return;
        UNMutableNotificationContent *content = [UNMutableNotificationContent new];
        content.title = title ?: @"VNC Guard";
        content.body = body ?: @"";
        content.sound = [UNNotificationSound defaultSound];
        UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString
                                                                         content:content trigger:nil];
        [center addNotificationRequest:req withCompletionHandler:nil];
    }];
}

@end
