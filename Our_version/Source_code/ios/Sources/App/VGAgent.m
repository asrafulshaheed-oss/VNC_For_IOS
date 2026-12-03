#import "VGAgent.h"
#import "VGCommandDispatcher.h"
#import "VGConfig.h"
#import "VGDeviceInfo.h"
#import "VGLog.h"

@interface VGAgent ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, VGLink *> *linkMap;
@property (nonatomic, strong) NSMutableDictionary<NSString *, VGCommandDispatcher *> *dispatchers;
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, strong, readwrite) VGScreen *screen;
@property (nonatomic, strong, readwrite) VGCamera *camera;
@property (nonatomic, strong, readwrite) VGAudio *audio;
@property (nonatomic, strong, readwrite) VGVideo *video;
@property (nonatomic, assign) BOOL running;
@end

@implementation VGAgent

+ (instancetype)shared {
    static VGAgent *agent = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        agent = [[VGAgent alloc] init];
    });
    return agent;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _linkMap = [NSMutableDictionary dictionary];
        _dispatchers = [NSMutableDictionary dictionary];
        _lock = [NSLock new];
        _screen = [VGScreen new];
        _camera = [VGCamera new];
        _audio = [VGAudio new];
        _video = [VGVideo new];
    }
    return self;
}

- (void)start {
    if (self.running) return;
    if (![[VGConfig shared] hasPassword]) {
        // No verifier yet: a link would fail every handshake and the 1 s
        // retry would spin forever. Launch/location/push wakes all call this.
        VGLOG(@"agent start skipped: no password set");
        return;
    }
    self.running = YES;
    VGLOG(@"agent start: %@ / iOS %@, %lu server(s)",
          [VGDeviceInfo modelIdentifier], [VGDeviceInfo iosVersion],
          (unsigned long)[[VGConfig shared] servers].count);
    [self buildLinks];
}

- (void)buildLinks {
    NSArray<VGServer *> *servers = [[VGConfig shared] servers];
    for (VGServer *server in servers) {
        if (!server.enabled) continue;
        VGLink *link = [[VGLink alloc] initWithServer:server];
        link.delegate = self;
        VGCommandDispatcher *dispatcher = [[VGCommandDispatcher alloc] initWithLink:link];
        [self.lock lock];
        self.linkMap[server.sid] = link;
        self.dispatchers[server.sid] = dispatcher;
        [self.lock unlock];
        [link start];
    }
}

- (void)stop {
    self.running = NO;
    VGLOG(@"agent stop");
    [self.lock lock];
    NSArray<VGLink *> *links = self.linkMap.allValues;
    NSArray<VGCommandDispatcher *> *dispatchers = self.dispatchers.allValues;
    [self.linkMap removeAllObjects];
    [self.dispatchers removeAllObjects];
    [self.lock unlock];
    for (VGLink *link in links) [link stop];
    for (VGCommandDispatcher *d in dispatchers) [d shutdown];
    [self.screen stopAll];
    [self.camera stopAll];
    [self.audio stopAll];
    [self.video stop];
}

- (void)reload {
    [self stop];
    self.running = YES;
    [self buildLinks];
}

- (NSArray<VGLink *> *)links {
    [self.lock lock];
    NSArray *all = self.linkMap.allValues;
    [self.lock unlock];
    return all;
}

- (VGLink *)linkForServerId:(NSString *)sid {
    if (sid.length == 0) return nil;
    [self.lock lock];
    VGLink *link = self.linkMap[sid];
    [self.lock unlock];
    return link;
}

- (void)broadcastEvent:(NSString *)event data:(id)data {
    NSDictionary *payload = @{@"event": event ?: @"", @"data": data ?: @{}};
    for (VGLink *link in [self links]) {
        if (link.isReady) [link sendJson:payload];
    }
}

#pragma mark - VGLinkDelegate

- (void)linkStateChanged:(VGLink *)link {
    NSLog(@"[VNCGuard] %@ %@", link.server.display, [link stateName]);
}

- (void)linkReady:(VGLink *)link {
    NSLog(@"[VNCGuard] connected to %@ (%@)", link.server.display, link.session);
}

- (void)link:(VGLink *)link closedWithReason:(NSString *)reason {
    NSLog(@"[VNCGuard] %@ closed: %@", link.server.display, reason);
    [self.screen stopForLink:link];
    [self.camera stopForLink:link];
    [self.audio stopForLink:link];
}

- (void)link:(VGLink *)link didReceiveJson:(NSDictionary *)json {
    VGCommandDispatcher *dispatcher = nil;
    [self.lock lock];
    dispatcher = self.dispatchers[link.server.sid];
    [self.lock unlock];
    [dispatcher onJson:json];
}

- (void)link:(VGLink *)link didReceiveType:(uint8_t)type payload:(NSData *)payload {
    VGCommandDispatcher *dispatcher = nil;
    [self.lock lock];
    dispatcher = self.dispatchers[link.server.sid];
    [self.lock unlock];
    [dispatcher onBinary:type payload:payload];
}

@end
