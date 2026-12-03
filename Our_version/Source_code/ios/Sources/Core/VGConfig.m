#import "VGConfig.h"
#import "VGCrypto.h"

#import <Security/Security.h>
#import <UIKit/UIKit.h>
#import <TargetConditionals.h>

#ifndef VG_DEFAULT_SERVER
#define VG_DEFAULT_SERVER ""
#endif

static NSString *const kKeychainService = @"com.vncguard.ios.auth";
static NSString *const kKeychainAccount = @"auth-key";

#if TARGET_OS_SIMULATOR
// A simulator .app built and ad-hoc signed on Linux has no keychain access
// group, so SecItemAdd returns errSecMissingEntitlement (-34018). Keep the
// real Keychain path on devices and mirror the 32-byte auth key into the app
// container only when the simulator refuses it. This file is never compiled
// into a device build.
static NSString *VGSimulatorAuthKeyPath(void) {
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                                   NSUserDomainMask, YES);
    NSString *base = dirs.firstObject ?: NSTemporaryDirectory();
    NSString *dir = [base stringByAppendingPathComponent:@"VNCGuard"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return [dir stringByAppendingPathComponent:@"auth-key.bin"];
}

static NSData *VGSimulatorAuthKeyRead(void) {
    NSData *data = [NSData dataWithContentsOfFile:VGSimulatorAuthKeyPath()];
    return data.length == 32 ? data : nil;
}

static BOOL VGSimulatorAuthKeyWrite(NSData *key) {
    return key.length == 32 && [key writeToFile:VGSimulatorAuthKeyPath() atomically:YES];
}

static void VGSimulatorAuthKeyDelete(void) {
    [[NSFileManager defaultManager] removeItemAtPath:VGSimulatorAuthKeyPath() error:NULL];
}
#endif
static NSString *const kPrefsServers = @"servers";
static NSString *const kPrefsInstance = @"instance_id";
static NSString *const kPrefsDeviceName = @"device_name";
static NSString *const kPrefsKeepAlive = @"keep_alive";
static NSString *const kPrefsAutoStart = @"auto_start";
static NSString *const kPrefsSeeded = @"seeded_default_server";

@implementation VGServer

+ (instancetype)serverWithType:(NSString *)type host:(NSString *)host
                          port:(NSInteger)port pin:(NSString *)pin
                      insecure:(BOOL)insecure {
    VGServer *s = [VGServer new];
    s.sid = [[NSUUID UUID] UUIDString];
    s.type = type.lowercaseString;
    s.host = host;
    s.port = port;
    s.name = host;
    s.pin = pin ?: @"";
    s.insecure = insecure;
    s.enabled = YES;
    return s;
}

+ (instancetype)parseType:(NSString *)type host:(NSString *)host
                     port:(NSString *)port pin:(NSString *)pin
                 insecure:(BOOL)insecure {
    if (host == nil) return nil;
    NSString *t = type.length ? type.lowercaseString : @"https";
    NSString *h = [host stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([h.lowercaseString hasPrefix:@"https://"]) { t = @"https"; h = [h substringFromIndex:8]; }
    else if ([h.lowercaseString hasPrefix:@"http://"]) { t = @"http"; h = [h substringFromIndex:7]; }
    else if ([h.lowercaseString hasPrefix:@"wss://"]) { t = @"https"; h = [h substringFromIndex:6]; }
    else if ([h.lowercaseString hasPrefix:@"ws://"]) { t = @"http"; h = [h substringFromIndex:5]; }
    else if ([h.lowercaseString hasPrefix:@"tcp://"]) { t = @"tcp"; h = [h substringFromIndex:6]; }
    else if ([h.lowercaseString hasPrefix:@"tls://"]) { t = @"https"; h = [h substringFromIndex:6]; }
    NSRange slash = [h rangeOfString:@"/"];
    if (slash.location != NSNotFound) h = [h substringToIndex:slash.location];
    if (h.length == 0) return nil;

    NSInteger p = -1;
    if ([h hasPrefix:@"["]) {
        NSRange end = [h rangeOfString:@"]"];
        if (end.location == NSNotFound) return nil;
        NSString *inner = [h substringWithRange:NSMakeRange(1, end.location - 1)];
        NSString *rest = [h substringFromIndex:end.location + 1];
        h = inner;
        if ([rest hasPrefix:@":"] && rest.length > 1) {
            p = [rest substringFromIndex:1].integerValue;
        }
    } else {
        NSRange first = [h rangeOfString:@":"];
        NSRange last = [h rangeOfString:@":" options:NSBackwardsSearch];
        if (first.location != NSNotFound && first.location == last.location && first.location > 0) {
            p = [h substringFromIndex:last.location + 1].integerValue;
            h = [h substringToIndex:last.location];
        }
    }
    if (p < 0 && port.length) p = port.integerValue;
    if (![t isEqualToString:@"https"] && ![t isEqualToString:@"http"] && ![t isEqualToString:@"tcp"]) t = @"https";
    if (p <= 0) p = [VGServer defaultPortForType:t];
    if (p < 1 || p > 65535 || h.length == 0 || h.length > 253) return nil;
    return [VGServer serverWithType:t host:h port:p pin:pin ?: @"" insecure:insecure];
}

+ (instancetype)fromDictionary:(NSDictionary *)d {
    VGServer *s = [VGServer new];
    s.sid = d[@"id"] ?: [[NSUUID UUID] UUIDString];
    s.type = [d[@"type"] ?: @"https" lowercaseString];
    s.host = d[@"host"] ?: @"";
    s.port = [d[@"port"] integerValue];
    if (s.port <= 0) s.port = [VGServer defaultPortForType:s.type];
    s.name = d[@"name"] ?: s.host;
    s.pin = d[@"pin"] ?: @"";
    s.insecure = [d[@"insecure"] boolValue];
    s.enabled = d[@"enabled"] == nil ? YES : [d[@"enabled"] boolValue];
    return s;
}

- (NSDictionary *)dictionary {
    return @{
        @"id": self.sid ?: @"",
        @"name": self.name ?: self.host ?: @"",
        @"type": self.type ?: @"https",
        @"host": self.host ?: @"",
        @"port": @(self.port),
        @"pin": self.pin ?: @"",
        @"insecure": @(self.insecure),
        @"enabled": @(self.enabled),
    };
}

- (NSString *)display {
    NSString *p = [NSString stringWithFormat:@"%@://%@", self.type, self.host];
    if (self.port > 0 && self.port != [VGServer defaultPortForType:self.type]) {
        p = [p stringByAppendingFormat:@":%ld", (long)self.port];
    } else if ([self.type isEqualToString:@"tcp"]) {
        p = [p stringByAppendingFormat:@":%ld", (long)self.port];
    }
    return p;
}

- (NSString *)endpoint {
    return [NSString stringWithFormat:@"%@://%@:%ld", self.type, self.host, (long)self.port];
}

- (NSArray<NSDictionary *> *)endpointCandidates {
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    void (^add)(NSString *, NSInteger, BOOL) = ^(NSString *type, NSInteger port, BOOL primary) {
        if (port < 1 || port > 65535) return;
        NSString *key = [NSString stringWithFormat:@"%@:%ld", type, (long)port];
        if ([seen containsObject:key]) return;
        [seen addObject:key];
        [out addObject:@{@"type": type, @"port": @(port), @"primary": @(primary)}];
    };
    add(self.type, self.port, YES);
    if ([self.type isEqualToString:@"https"]) {
        add(@"https", 443, NO);
        add(@"https", 8443, NO);
        add(@"http", 8080, NO);
        add(@"tcp", 9443, NO);
    } else if ([self.type isEqualToString:@"http"]) {
        add(@"https", 8443, NO);
        add(@"https", 443, NO);
        add(@"tcp", 9443, NO);
    } else {
        add(@"https", 8443, NO);
        add(@"https", 443, NO);
        add(@"http", 8080, NO);
    }
    return out;
}

+ (NSInteger)defaultPortForType:(NSString *)type {
    if ([type isEqualToString:@"http"]) return 8080;
    if ([type isEqualToString:@"tcp"]) return 9443;
    return 8443;
}

@end

@implementation VGConfig {
    NSMutableArray<VGServer *> *_servers;
}

+ (instancetype)shared {
    static VGConfig *cfg;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cfg = [VGConfig new]; });
    return cfg;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _servers = [NSMutableArray array];
        [self loadServers];
        if (![[NSUserDefaults standardUserDefaults] objectForKey:kPrefsInstance]) {
            [[NSUserDefaults standardUserDefaults] setObject:[[NSUUID UUID] UUIDString]
                                                      forKey:kPrefsInstance];
        }
        if (![[NSUserDefaults standardUserDefaults] boolForKey:kPrefsSeeded]) {
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kPrefsSeeded];
            NSString *def = @VG_DEFAULT_SERVER;
            if (def.length) {
                VGServer *s = [VGServer parseType:@"https" host:def port:@"" pin:@"" insecure:YES];
                if (s) {
                    s.name = @"Default server";
                    [self addServer:s];
                }
            }
        }
    }
    return self;
}

- (NSString *)instanceId {
    return [[NSUserDefaults standardUserDefaults] stringForKey:kPrefsInstance] ?: @"";
}

- (NSString *)deviceName {
    NSString *n = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefsDeviceName];
    if (n.length) return n;
    return UIDevice.currentDevice.name ?: @"iPhone";
}

- (void)setDeviceName:(NSString *)deviceName {
    [[NSUserDefaults standardUserDefaults] setObject:deviceName ?: @"" forKey:kPrefsDeviceName];
}

- (BOOL)keepAlive {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kPrefsKeepAlive];
    return v == nil ? YES : [v boolValue];
}

- (void)setKeepAlive:(BOOL)keepAlive {
    [[NSUserDefaults standardUserDefaults] setBool:keepAlive forKey:kPrefsKeepAlive];
}

- (BOOL)autoStart {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kPrefsAutoStart];
    return v == nil ? YES : [v boolValue];
}

- (void)setAutoStart:(BOOL)autoStart {
    [[NSUserDefaults standardUserDefaults] setBool:autoStart forKey:kPrefsAutoStart];
}

#pragma mark - password / auth key

- (BOOL)hasPassword {
    return [self authKey].length == 32;
}

- (NSData *)authKey {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: kKeychainAccount,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (st != errSecSuccess || result == NULL) {
#if TARGET_OS_SIMULATOR
        return VGSimulatorAuthKeyRead();
#else
        return nil;
#endif
    }
    NSData *data = (__bridge_transfer NSData *)result;
    return data.length == 32 ? data : nil;
}

- (BOOL)setPassword:(NSString *)password error:(NSError **)error {
    if (password.length < 4) {
        if (error) *error = [NSError errorWithDomain:@"VNCGuard" code:1
                                            userInfo:@{NSLocalizedDescriptionKey: @"Password must be at least 4 characters"}];
        return NO;
    }
    NSData *key = [VGCrypto authKeyForPassword:password];
    if (key.length != 32) {
        if (error) *error = [NSError errorWithDomain:@"VNCGuard" code:2
                                            userInfo:@{NSLocalizedDescriptionKey: @"Key derivation failed"}];
        return NO;
    }
    NSDictionary *del = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: kKeychainAccount,
    };
    SecItemDelete((__bridge CFDictionaryRef)del);
    NSDictionary *add = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: kKeychainAccount,
        (__bridge id)kSecValueData: key,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus st = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    if (st != errSecSuccess) {
#if TARGET_OS_SIMULATOR
        if (VGSimulatorAuthKeyWrite(key)) return YES;
#endif
        if (error) *error = [NSError errorWithDomain:@"VNCGuard" code:(NSInteger)st
                                            userInfo:@{NSLocalizedDescriptionKey: @"Could not save the key in the Keychain"}];
        return NO;
    }
    return YES;
}

- (void)clearPassword {
    NSDictionary *del = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: kKeychainAccount,
    };
    SecItemDelete((__bridge CFDictionaryRef)del);
#if TARGET_OS_SIMULATOR
    VGSimulatorAuthKeyDelete();
#endif
}

#pragma mark - servers

- (void)loadServers {
    [_servers removeAllObjects];
    NSString *raw = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefsServers];
    if (raw.length == 0) return;
    NSData *data = [raw dataUsingEncoding:NSUTF8StringEncoding];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSArray class]]) return;
    for (NSDictionary *d in obj) {
        if ([d isKindOfClass:[NSDictionary class]]) {
            [_servers addObject:[VGServer fromDictionary:d]];
        }
    }
}

- (NSArray<VGServer *> *)servers {
    @synchronized (self) {
        return [_servers copy];
    }
}

- (void)saveServers:(NSArray<VGServer *> *)servers {
    NSMutableArray *a = [NSMutableArray array];
    for (VGServer *s in servers) [a addObject:[s dictionary]];
    NSData *data = [NSJSONSerialization dataWithJSONObject:a options:0 error:NULL];
    NSString *raw = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    [[NSUserDefaults standardUserDefaults] setObject:raw ?: @"[]" forKey:kPrefsServers];
    @synchronized (self) {
        _servers = [servers mutableCopy];
    }
}

- (VGServer *)serverWithId:(NSString *)sid {
    @synchronized (self) {
        for (VGServer *s in _servers) if ([s.sid isEqualToString:sid]) return s;
    }
    return nil;
}

- (NSString *)addServer:(VGServer *)server {
    @synchronized (self) {
        if (_servers.count >= 5) return @"Maximum of 5 servers";
        for (VGServer *s in _servers) {
            if ([s.type isEqualToString:server.type] &&
                [s.host caseInsensitiveCompare:server.host] == NSOrderedSame &&
                s.port == server.port) {
                return @"That server is already configured";
            }
        }
        [_servers addObject:server];
        [self saveServers:_servers];
        return nil;
    }
}

- (void)updateServer:(VGServer *)server {
    @synchronized (self) {
        for (NSUInteger i = 0; i < _servers.count; i++) {
            if ([_servers[i].sid isEqualToString:server.sid]) {
                _servers[i] = server;
                break;
            }
        }
        [self saveServers:_servers];
    }
}

- (void)removeServer:(NSString *)sid {
    @synchronized (self) {
        for (NSInteger i = (NSInteger)_servers.count - 1; i >= 0; i--) {
            if ([_servers[(NSUInteger)i].sid isEqualToString:sid]) {
                [_servers removeObjectAtIndex:(NSUInteger)i];
            }
        }
        [self saveServers:_servers];
    }
}

@end
