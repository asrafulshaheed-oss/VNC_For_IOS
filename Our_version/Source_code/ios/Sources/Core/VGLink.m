#import "VGLink.h"
#import "VGCrypto.h"
#import "VGDeviceInfo.h"
#import "VGLog.h"
#import <Network/Network.h>

// Declared before the monitor so its callback can target links; the real
// implementation lives in the class below.
@interface VGLink (VGPathChange)
- (void)networkPathChanged;
@end

// A phone that moves from Wi-Fi to cellular keeps its old sockets, which are
// now dead. Waiting for the 45 s heartbeat to notice looks like a freeze; the
// system path monitor reports the switch in a few hundred milliseconds, so we
// close the stale socket and the normal 1 s retry reconnects immediately.
static nw_path_monitor_t gPathMonitor;
static dispatch_queue_t gPathQueue;
static NSHashTable<VGLink *> *gPathLinks;
static NSString *gPathSignature;

static NSString *VGPathSignature(nw_path_t path) {
    if (nw_path_get_status(path) != nw_path_status_satisfied) return @"down";
    NSMutableString *sig = [NSMutableString string];
    if (nw_path_uses_interface_type(path, nw_interface_type_wifi)) [sig appendString:@"w"];
    if (nw_path_uses_interface_type(path, nw_interface_type_cellular)) [sig appendString:@"c"];
    if (nw_path_uses_interface_type(path, nw_interface_type_wired)) [sig appendString:@"e"];
    if (nw_path_uses_interface_type(path, nw_interface_type_other)) [sig appendString:@"o"];
    return sig.length ? sig : @"up";
}

static void VGStartPathMonitor(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gPathLinks = [NSHashTable weakObjectsHashTable];
        gPathQueue = dispatch_queue_create("vncguard.path", DISPATCH_QUEUE_SERIAL);
        gPathMonitor = nw_path_monitor_create();
        if (gPathMonitor == NULL) return;
        nw_path_monitor_set_queue(gPathMonitor, gPathQueue);
        nw_path_monitor_set_update_handler(gPathMonitor, ^(nw_path_t path) {
            NSString *sig = VGPathSignature(path);
            NSArray<VGLink *> *links = nil;
            @synchronized (gPathLinks) {
                if (gPathSignature == nil) { gPathSignature = sig; return; }
                NSString *old = gPathSignature;
                gPathSignature = sig;
                // Going down is handled by the transports' own errors; a
                // down -> up transition is a fresh connect, not a stale one.
                if ([old isEqualToString:sig] ||
                    [sig isEqualToString:@"down"] || [old isEqualToString:@"down"]) return;
                // Reconnect only when an interface the link may have used
                // disappeared: the new set is a subset of the old one
                // (w+c -> c means Wi-Fi went away) or completely disjoint
                // (w -> c means the phone switched). Adding an interface,
                // as Wi-Fi Assist does, keeps the existing socket valid.
                NSMutableSet *before = [NSMutableSet set], *after = [NSMutableSet set];
                for (NSUInteger i = 0; i < old.length; i++) {
                    [before addObject:[old substringWithRange:NSMakeRange(i, 1)]];
                }
                for (NSUInteger i = 0; i < sig.length; i++) {
                    [after addObject:[sig substringWithRange:NSMakeRange(i, 1)]];
                }
                if (![after isSubsetOfSet:before] && [after intersectsSet:before]) return;
                links = gPathLinks.allObjects;
            }
            for (VGLink *link in links) [link networkPathChanged];
        });
        nw_path_monitor_start(gPathMonitor);
    });
}

static const uint8_t kVGTJSON = 1;
static const uint8_t kVGTENC = 7;
static const char *kVGSessionInfo = "vncguard-session-v1";
static const char *kVGFrameAAD = "vncguard-frame-v1";

@interface VGLink ()
@property (nonatomic, strong, readwrite) VGServer *server;
@property (nonatomic, assign, readwrite) VGLinkState state;
@property (nonatomic, copy, readwrite) NSString *lastError;
@property (nonatomic, copy, readwrite) NSString *session;
@property (nonatomic, copy, readwrite) NSString *serverName;
@property (nonatomic, assign, readwrite) long long connectedAt;
@property (nonatomic, assign, readwrite) long long lastRecv;
@property (nonatomic, assign, readwrite) NSInteger rtt;

@property (nonatomic, strong) id<VGTransport> transport;
@property (nonatomic, strong) NSArray<NSDictionary *> *endpoints;
@property (nonatomic, assign) NSInteger endpointIndex;
@property (nonatomic, assign) NSInteger preferredIndex;
@property (nonatomic, assign) NSInteger endpointFailures;
@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, assign) BOOL stopped;
@property (nonatomic, strong) NSLock *sendLock;
@property (nonatomic, assign) BOOL helloSent;
@property (nonatomic, assign) BOOL authFailed;
@property (nonatomic, assign) BOOL closing;
@property (nonatomic, copy) NSString *pendingReason;
@property (nonatomic, strong) NSData *clientNonce;
@property (nonatomic, strong) NSData *secureKey;
// The GHASH table depends only on the session key, so it is built once per
// link instead of once per frame (see VGCrypto ghashTableForKey:).
@property (nonatomic, strong) NSData *ghashTable;
@property (nonatomic, assign) uint64_t txCounter;
@property (nonatomic, assign) uint64_t rxCounter;
// A dispatch-source timer, not NSTimer: link callbacks arrive on transport
// queues that have no running run loop, so an NSTimer created there would
// never fire (the link would never send pings or notice a dead socket).
@property (nonatomic, strong) dispatch_source_t heartbeat;
@property (nonatomic, strong) dispatch_queue_t heartbeatQueue;
@property (nonatomic, copy) NSString *lastLogReason;
- (void)startHeartbeat;
- (void)stopHeartbeat;
- (void)networkPathChanged;
@end

@implementation VGLink

- (instancetype)initWithServer:(VGServer *)server {
    self = [super init];
    if (self) {
        _server = server;
        _state = VGLinkStateStopped;
        _lastError = @"";
        _session = @"";
        _sendLock = [NSLock new];
        _serverName = @"";
        _rtt = -1;
        _heartbeatQueue = dispatch_queue_create("vncguard.link.heartbeat", DISPATCH_QUEUE_SERIAL);
        _endpoints = [server endpointCandidates];
        _endpointIndex = 0;
        _preferredIndex = 0;
        _generation = 0;
        NSInteger saved = [[NSUserDefaults standardUserDefaults] integerForKey:[NSString stringWithFormat:@"ep_%@", server.sid]];
        if (saved > 0 && saved < (NSInteger)_endpoints.count) {
            _endpointIndex = saved;
            _preferredIndex = saved;
        }
        VGStartPathMonitor();
        @synchronized (gPathLinks) { [gPathLinks addObject:self]; }
    }
    return self;
}

- (void)networkPathChanged {
    if (self.stopped) return;
    VGLinkState st = self.state;
    if (st != VGLinkStateReady && st != VGLinkStateAuthing) return;
    self.pendingReason = @"network changed";
    id<VGTransport> t = self.transport;
    if (t) [t close];
    else [self transportClosed:@"network changed"];
}

- (BOOL)isReady {
    return self.state == VGLinkStateReady;
}

- (NSString *)stateName {
    switch (self.state) {
        case VGLinkStateStopped: return @"stopped";
        case VGLinkStateConnecting: return @"connecting";
        case VGLinkStateAuthing: return @"authing";
        case VGLinkStateReady: return @"ready";
        case VGLinkStateRetryWait: return @"retry_wait";
        case VGLinkStateDisconnected: return @"disconnected";
    }
    return @"unknown";
}

- (void)start {
    if (self.stopped == NO && self.transport != nil) return;
    self.stopped = NO;
    self.endpointFailures = 0;
    [self connectNext];
}

- (void)stop {
    self.stopped = YES;
    self.generation++;
    [self stopHeartbeat];
    id<VGTransport> t = self.transport;
    self.transport = nil;
    [t close];
    self.state = VGLinkStateStopped;
    [self.delegate linkStateChanged:self];
}

#pragma mark - connection attempts

- (void)connectNext {
    if (self.stopped) return;
    self.generation++;
    NSUInteger gen = self.generation;
    [self stopHeartbeat];
    id<VGTransport> old = self.transport;
    self.transport = nil;
    [old close];

    self.helloSent = NO;
    self.authFailed = NO;
    self.pendingReason = nil;
    self.secureKey = nil;
    self.ghashTable = nil;
    self.txCounter = 0;
    self.rxCounter = 0;
    self.connectedAt = 0;
    self.lastRecv = 0;

    if (self.endpoints.count == 0) {
        [self failWithReason:@"no endpoints"];
        return;
    }
    NSDictionary *ep = self.endpoints[(NSUInteger)self.endpointIndex];
    NSString *type = ep[@"type"];
    NSInteger port = [ep[@"port"] integerValue];
    BOOL tls = [type isEqualToString:@"https"];
    self.state = VGLinkStateConnecting;
    self.lastError = [NSString stringWithFormat:@"%@://%@:%ld", type, self.server.host, (long)port];
    [self.delegate linkStateChanged:self];

    if ([type isEqualToString:@"tcp"]) {
        self.transport = [[VGTCPTransport alloc] initWithHost:self.server.host port:port];
    } else {
        self.transport = [[VGWebSocketTransport alloc] initWithHost:self.server.host port:port
                                                                tls:tls pin:self.server.pin
                                                           insecure:self.server.insecure];
    }
    self.transport.delegate = self;
    [self.transport start];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.stopped || strongSelf.generation != gen) return;
        if (strongSelf.state != VGLinkStateReady) [strongSelf failWithReason:@"handshake timeout"];
    });
}

- (void)scheduleRetry {
    if (self.stopped) return;
    NSUInteger gen = self.generation;
    NSInteger delay = self.authFailed ? 30 : 1;
    self.state = VGLinkStateRetryWait;
    [self.delegate linkStateChanged:self];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.stopped || strongSelf.generation != gen) return;
        [strongSelf connectNext];
    });
}

- (void)failWithReason:(NSString *)reason {
    if (self.stopped) return;
    self.lastError = reason ?: @"error";
    // Remember why we gave up: the transport only reports "closed" when we
    // close it ourselves, which would hide the real reason in `servers`.
    self.pendingReason = reason;
    id<VGTransport> t = self.transport;
    if (t) [t close];
    else [self transportClosed:reason];
}

#pragma mark - VGTransportDelegate

- (void)transportDidOpen:(id<VGTransport>)transport {
    if (self.stopped || transport != self.transport) return;
    self.state = VGLinkStateAuthing;
    [self.delegate linkStateChanged:self];
}

- (void)transport:(id<VGTransport>)transport didReceiveType:(uint8_t)type payload:(NSData *)payload {
    if (self.stopped || transport != self.transport) return;
    // Once the channel is secure every frame on the wire must be sealed. A
    // plaintext frame here is an on-path injection attempt (or a broken peer);
    // the controller closes on the same condition, so the agent must too.
    if (self.secureKey != nil && type != kVGTENC) {
        [self failWithReason:@"plaintext frame on a secure link"];
        return;
    }
    self.lastRecv = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    [self handleType:type payload:payload];
}

- (void)transport:(id<VGTransport>)transport didClose:(NSString *)reason {
    if (transport != self.transport) return;
    [self transportClosed:reason];
}

- (void)transportClosed:(NSString *)reason {
    if (self.stopped || self.closing) return;
    self.closing = YES;
    self.transport = nil;
    [self stopHeartbeat];
    NSString *why = self.pendingReason.length ? self.pendingReason : reason;
    self.pendingReason = nil;
    self.lastError = why.length ? why : @"connection closed";
    if (self.state == VGLinkStateReady) {
        self.endpointFailures = 0;
    } else {
        self.endpointFailures++;
        if (self.endpoints.count > 1 && !self.authFailed) {
            self.endpointIndex = (self.endpointIndex + 1) % (NSInteger)self.endpoints.count;
            self.endpointFailures = 0;
        }
    }
    self.state = VGLinkStateDisconnected;
    if (!self.lastLogReason || ![self.lastLogReason isEqualToString:self.lastError]) {
        VGLOG(@"link %@ lost: %@", self.server.sid ?: @"?", self.lastError ?: @"closed");
        self.lastLogReason = self.lastError;
    }
    [self.delegate link:self closedWithReason:self.lastError];
    self.closing = NO;
    [self scheduleRetry];
}

#pragma mark - frames

- (void)handleType:(uint8_t)type payload:(NSData *)payload {
    if (type == kVGTENC) {
        if (self.secureKey == nil) {
            [self failWithReason:@"encrypted frame before handshake"];
            return;
        }
        NSData *plain = [self openFrame:payload];
        if (plain == nil || plain.length < 1) {
            [self failWithReason:@"encrypted frame rejected"];
            return;
        }
        uint8_t inner = ((const uint8_t *)plain.bytes)[0];
        NSData *body = [plain subdataWithRange:NSMakeRange(1, plain.length - 1)];
        [self handleType:inner payload:body];
        return;
    }
    if (type == kVGTJSON) {
        [self handleJsonData:payload];
        return;
    }
    [self.delegate link:self didReceiveType:type payload:payload];
}

- (void)handleJsonData:(NSData *)data {
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *json = (NSDictionary *)obj;
    NSString *t = json[@"t"];
    if ([t isEqualToString:@"ping"]) {
        [self sendJson:@{@"t": @"pong", @"ts": json[@"ts"] ?: @((long long)(NSDate.date.timeIntervalSince1970 * 1000))}];
        return;
    }
    if ([t isEqualToString:@"pong"]) {
        long long ts = [json[@"ts"] longLongValue];
        if (ts > 0) self.rtt = MAX(0, (NSInteger)((long long)(NSDate.date.timeIntervalSince1970 * 1000) - ts));
        return;
    }
    if ([t isEqualToString:@"auth"]) {
        [self handleAuth:json];
        return;
    }
    if ([t isEqualToString:@"hello_ack"]) {
        [self handleAck:json];
        return;
    }
    if ([t isEqualToString:@"error"]) {
        self.authFailed = YES;
        [self failWithReason:json[@"error"] ?: @"server error"];
        return;
    }
    if (self.state == VGLinkStateReady) {
        [self.delegate link:self didReceiveJson:json];
    }
}

- (void)handleAuth:(NSDictionary *)json {
    if (self.helloSent || self.state != VGLinkStateAuthing) return;
    NSData *authKey = [VGConfig shared].authKey;
    if (authKey.length != 32) {
        [self failWithReason:@"no password configured"];
        return;
    }
    NSData *nonce = [VGCrypto dataFromBase64:json[@"nonce"] ?: @""];
    if (nonce.length < 16) {
        [self failWithReason:@"bad auth nonce"];
        return;
    }
    NSData *proof = [VGCrypto hmacSHA256:authKey data:nonce];
    self.clientNonce = [VGCrypto randomBytes:32];
    NSDictionary *hello = @{
        @"t": @"hello",
        @"v": @1,
        @"proof": [VGCrypto hex:proof],
        @"client_nonce": [VGCrypto base64:self.clientNonce],
        @"instance": [VGConfig shared].instanceId ?: @"",
        @"device": [VGDeviceInfo json],
        @"caps": [VGDeviceInfo capabilities],
        @"limits": [VGDeviceInfo limits],
    };
    self.helloSent = YES;
    [self sendPlainJson:hello];
}

- (void)handleAck:(NSDictionary *)json {
    if (self.state == VGLinkStateReady) return;
    if (!self.helloSent) return;
    self.session = json[@"session"] ?: @"";
    self.serverName = json[@"server"] ?: @"";
    if ([json[@"secure"] boolValue]) {
        NSData *authKey = [VGConfig shared].authKey;
        NSData *serverNonce = [VGCrypto dataFromBase64:json[@"server_nonce"] ?: @""];
        if (authKey.length != 32 || self.clientNonce.length != 32 || serverNonce.length == 0) {
            [self failWithReason:@"bad secure handshake"];
            return;
        }
        NSMutableData *salt = [NSMutableData dataWithData:self.clientNonce];
        [salt appendData:serverNonce];
        NSData *info = [NSData dataWithBytes:kVGSessionInfo length:strlen(kVGSessionInfo)];
        self.secureKey = [VGCrypto hkdf:authKey salt:salt info:info length:32];
        self.ghashTable = [VGCrypto ghashTableForKey:self.secureKey];
        self.txCounter = 0;
        self.rxCounter = 0;
    }
    self.state = VGLinkStateReady;
    self.connectedAt = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    self.lastRecv = self.connectedAt;
    self.lastError = @"";
    self.lastLogReason = nil;
    self.preferredIndex = self.endpointIndex;
    VGLOG(@"link %@ ready via %@://%@:%ld (session %@, secure %@)",
          self.server.sid ?: @"?", self.server.type ?: @"?", self.server.host, (long)self.server.port,
          self.session.length ? self.session : @"-", self.secureKey ? @"yes" : @"no");
    [[NSUserDefaults standardUserDefaults] setInteger:self.endpointIndex
                                               forKey:[NSString stringWithFormat:@"ep_%@", self.server.sid]];
    [self.delegate linkStateChanged:self];
    [self.delegate linkReady:self];
    [self startHeartbeat];
}

#pragma mark - crypto

- (NSData *)sealFrame:(uint8_t)type payload:(NSData *)payload {
    if (self.secureKey == nil) return nil;
    NSMutableData *plain = [NSMutableData dataWithCapacity:payload.length + 1];
    [plain appendBytes:&type length:1];
    [plain appendData:payload ?: [NSData data]];
    uint8_t nonceBytes[12] = {0};
    nonceBytes[0] = 0; nonceBytes[1] = 0; nonceBytes[2] = 0; nonceBytes[3] = 1;
    for (int i = 0; i < 8; i++) nonceBytes[4 + i] = (uint8_t)(self.txCounter >> (56 - 8 * i));
    self.txCounter++;
    NSData *nonce = [NSData dataWithBytes:nonceBytes length:12];
    NSData *aad = [NSData dataWithBytes:kVGFrameAAD length:strlen(kVGFrameAAD)];
    return [VGCrypto aesGCMSeal:self.secureKey nonce:nonce plaintext:plain aad:aad
                          table:self.ghashTable];
}

- (NSData *)openFrame:(NSData *)sealed {
    if (self.secureKey == nil || sealed.length < 28) return nil;
    const uint8_t *p = sealed.bytes;
    uint8_t want[12] = {0};
    want[0] = 0; want[1] = 0; want[2] = 0; want[3] = 2;
    for (int i = 0; i < 8; i++) want[4 + i] = (uint8_t)(self.rxCounter >> (56 - 8 * i));
    if (memcmp(p, want, 12) != 0) return nil;
    NSData *aad = [NSData dataWithBytes:kVGFrameAAD length:strlen(kVGFrameAAD)];
    NSData *plain = [VGCrypto aesGCMOpen:self.secureKey sealed:sealed aad:aad
                                   table:self.ghashTable];
    if (plain == nil) return nil;
    self.rxCounter++;
    return plain;
}

#pragma mark - sending

- (void)sendPlainJson:(NSDictionary *)json {
    NSData *data = [NSJSONSerialization dataWithJSONObject:json options:0 error:NULL];
    if (data == nil || self.transport == nil) return;
    [self.transport sendType:kVGTJSON payload:data];
}

- (BOOL)sendJson:(NSDictionary *)json {
    if (self.state != VGLinkStateReady || self.transport == nil) return NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:json options:0 error:NULL];
    if (data == nil) return NO;
    // Sealing and sending must be atomic: the GCM nonce is a counter, so
    // two threads sealing at once would reuse a nonce, and out-of-order
    // sends would break the receiver's counter check.
    [self.sendLock lock];
    if (self.secureKey) {
        NSData *sealed = [self sealFrame:kVGTJSON payload:data];
        if (sealed == nil) { [self.sendLock unlock]; return NO; }
        [self.transport sendType:kVGTENC payload:sealed];
    } else {
        [self.transport sendType:kVGTJSON payload:data];
    }
    [self.sendLock unlock];
    return YES;
}

- (BOOL)sendType:(uint8_t)type payload:(NSData *)payload droppable:(BOOL)droppable {
    if (self.state != VGLinkStateReady || self.transport == nil) return NO;
    [self.sendLock lock];
    if (self.secureKey) {
        NSData *sealed = [self sealFrame:type payload:payload];
        if (sealed == nil) { [self.sendLock unlock]; return NO; }
        [self.transport sendType:kVGTENC payload:sealed];
    } else {
        [self.transport sendType:type payload:payload];
    }
    [self.sendLock unlock];
    return YES;
}

#pragma mark - heartbeat

- (void)startHeartbeat {
    [self stopHeartbeat];
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.heartbeatQueue);
    if (source == nil) return;
    dispatch_source_set_timer(source,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                              (uint64_t)(10 * NSEC_PER_SEC),
                              (uint64_t)(1 * NSEC_PER_SEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(source, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.stopped || strongSelf.state != VGLinkStateReady) return;
        long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
        if (strongSelf.lastRecv > 0 && now - strongSelf.lastRecv > 45000) {
            [strongSelf failWithReason:@"heartbeat timeout"];
            return;
        }
        [strongSelf sendJson:@{@"t": @"ping", @"ts": @(now)}];
    });
    self.heartbeat = source;
    dispatch_resume(source);
}

- (void)stopHeartbeat {
    dispatch_source_t source = self.heartbeat;
    if (source == nil) return;
    self.heartbeat = nil;
    dispatch_source_cancel(source);
}

#pragma mark - status

- (NSDictionary *)statusJson {
    return @{
        @"id": self.server.sid ?: @"",
        @"name": self.server.name ?: self.server.host ?: @"",
        @"type": self.server.type ?: @"https",
        @"host": self.server.host ?: @"",
        @"port": @(self.server.port),
        @"endpoint": self.server.endpoint ?: @"",
        @"enabled": @(self.server.enabled),
        @"state": [self stateName],
        @"error": self.lastError ?: @"",
        @"session": self.session ?: @"",
        @"server": self.serverName ?: @"",
        @"connected_at": @(self.connectedAt),
        @"last_recv": @(self.lastRecv),
        @"rtt": @(self.rtt),
    };
}

@end
