#import "VGScreen.h"
#import "VGLink.h"
#import "VGImage.h"

#import <UIKit/UIKit.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

static NSString *const kVGAppGroup = @"group.com.vncguard.ios";
static const NSInteger kVGScreenWindow = 2;

@protocol VGFrameSink <NSObject>
- (void)deliverJPEG:(NSData *)jpeg width:(NSInteger)width height:(NSInteger)height;
@end

@interface VGSubscriber : NSObject
@property (nonatomic, weak) VGLink *link;
@property (nonatomic, assign) NSInteger credit;
@end

@implementation VGSubscriber
@end

#pragma mark - iOS 27 ScreenCaptureKit engine

API_AVAILABLE(ios(27.0))
@interface VGScreenEngine : NSObject <SCStreamOutput, SCStreamDelegate, SCContentSharingPickerObserver>
@property (nonatomic, weak) id<VGFrameSink> sink;
@property (nonatomic, strong) SCStream *stream;
@property (nonatomic, strong) SCContentFilter *filter;
@property (nonatomic, assign) NSInteger maxWidth;
@property (nonatomic, assign) NSInteger quality;
@property (nonatomic, assign) double minInterval;
@property (nonatomic, assign) CFTimeInterval lastSent;
@property (nonatomic, strong) CIContext *ciContext;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, assign) BOOL starting;
@property (nonatomic, copy) void (^started)(NSError *error);
@property (nonatomic, assign) BOOL stopped;
@end

@implementation VGScreenEngine

- (instancetype)init {
    self = [super init];
    if (self) {
        _maxWidth = 960;
        _quality = 55;
        _minInterval = 1.0 / 10.0;
        _ciContext = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @NO}];
        _queue = dispatch_queue_create("vncguard.screen", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)requestConsent:(void (^)(NSError *error))completion {
    self.started = completion;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
            NSError *e = [NSError errorWithDomain:@"VGScreen" code:4
                                        userInfo:@{NSLocalizedDescriptionKey:
                                        @"open VNC Guard on the device to approve screen capture"}];
            if (self.started) self.started(e);
            self.started = nil;
            return;
        }
        SCContentSharingPicker *picker = SCContentSharingPicker.sharedPicker;
        if (!picker.isAvailable) {
            NSError *e = [NSError errorWithDomain:@"VGScreen" code:1
                                        userInfo:@{NSLocalizedDescriptionKey: @"screen capture is not available on this device"}];
            if (self.started) self.started(e);
            return;
        }
        [picker addObserver:self];
        picker.active = YES;
        [picker presentPickerUsingContentStyle:SCShareableContentStyleDisplay];

        // The picker can be dismissed without a delegate callback. Do not
        // leave the agent waiting for consent forever.
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(120 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            typeof(self) self_ = weakSelf;
            if (!self_ || self_.started == nil) return;
            [SCContentSharingPicker.sharedPicker removeObserver:self_];
            [self_ stop];
            NSError *e = [NSError errorWithDomain:@"VGScreen" code:5
                                        userInfo:@{NSLocalizedDescriptionKey:
                                        @"screen capture approval timed out"}];
            void (^cb)(NSError *) = self_.started;
            self_.started = nil;
            if (cb) cb(e);
        });
    });
}

- (void)contentSharingPicker:(SCContentSharingPicker *)picker didUpdateWithFilter:(SCContentFilter *)filter forStream:(SCStream *)stream {
    dispatch_async(dispatch_get_main_queue(), ^{
        [picker removeObserver:self];
    });
    [self startWithFilter:filter];
}

- (void)contentSharingPicker:(SCContentSharingPicker *)picker didCancelForStream:(SCStream *)stream {
    dispatch_async(dispatch_get_main_queue(), ^{
        [picker removeObserver:self];
    });
    self.stopped = YES;
    NSError *e = [NSError errorWithDomain:@"VGScreen" code:2
                                userInfo:@{NSLocalizedDescriptionKey: @"screen capture was not approved"}];
    if (self.started) self.started(e);
    self.started = nil;
}

- (void)contentSharingPickerStartDidFailWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        [SCContentSharingPicker.sharedPicker removeObserver:self];
    });
    self.stopped = YES;
    if (self.started) self.started(error);
    self.started = nil;
}

- (void)startWithFilter:(SCContentFilter *)filter {
    if (self.stopped) return;
    self.filter = filter;
    CGFloat scale = filter.pointPixelScale > 0 ? filter.pointPixelScale : 1.0;
    CGSize size = filter.contentRect.size;
    NSInteger width = (NSInteger)lround(size.width * scale);
    NSInteger height = (NSInteger)lround(size.height * scale);
    if (width <= 0 || height <= 0) {
        width = (NSInteger)UIScreen.mainScreen.bounds.size.width * (NSInteger)UIScreen.mainScreen.scale;
        height = (NSInteger)UIScreen.mainScreen.bounds.size.height * (NSInteger)UIScreen.mainScreen.scale;
    }
    if (self.maxWidth > 0 && width > self.maxWidth) {
        height = (NSInteger)lround((double)height * self.maxWidth / (double)width);
        width = self.maxWidth;
    }
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    config.width = (size_t)MAX(2, width);
    config.height = (size_t)MAX(2, height);

    SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:self];
    NSError *err = nil;
    if (![stream addStreamOutput:self type:SCStreamOutputTypeScreen
             sampleHandlerQueue:self.queue error:&err]) {
        if (self.started) self.started(err ?: [NSError errorWithDomain:@"VGScreen" code:3
                                                                 userInfo:@{NSLocalizedDescriptionKey: @"cannot attach screen output"}]);
        self.started = nil;
        return;
    }
    self.stream = stream;
    __weak typeof(self) weakSelf = self;
    [stream startCaptureWithCompletionHandler:^(NSError *error) {
        typeof(self) self_ = weakSelf;
        if (!self_) return;
        if (error) {
            self_.stream = nil;
        } else {
            self_.starting = YES;
        }
        if (self_.started) self_.started(error);
        self_.started = nil;
    }];
}

- (void)stop {
    self.stopped = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        [SCContentSharingPicker.sharedPicker removeObserver:self];
    });
    SCStream *s = self.stream;
    self.stream = nil;
    if (s) [s stopCaptureWithCompletionHandler:^(NSError *error) {}];
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    if (self.stopped) return;
    self.stream = nil;
    self.starting = NO;
    [self.sink deliverJPEG:[NSData data] width:0 height:0];
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
         ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || self.stopped) return;
    if (!CMSampleBufferIsValid(sampleBuffer)) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - self.lastSent < self.minInterval) return;

    CVImageBufferRef buffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (buffer == NULL) return;
    CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    size_t pw = CVPixelBufferGetWidth(buffer);
    size_t ph = CVPixelBufferGetHeight(buffer);
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    if (pw == 0 || ph == 0) return;

    CIImage *image = [CIImage imageWithCVPixelBuffer:buffer];
    if (image == nil) return;
    CGSize extent = image.extent.size;
    CGFloat scale = 1.0;
    if (self.maxWidth > 0 && extent.width > self.maxWidth) {
        scale = self.maxWidth / extent.width;
    }
    NSInteger ow = (NSInteger)lround(extent.width * scale);
    NSInteger oh = (NSInteger)lround(extent.height * scale);
    if (ow < 2 || oh < 2) return;

    CGImageRef cg = [self.ciContext createCGImage:image fromRect:image.extent];
    if (cg == NULL) return;
    NSData *jpeg = [self jpegFromImage:cg width:ow height:oh quality:self.quality];
    CGImageRelease(cg);
    if (jpeg.length == 0) return;

    self.lastSent = now;
    [self.sink deliverJPEG:jpeg width:ow height:oh];
}

- (NSData *)jpegFromImage:(CGImageRef)image width:(NSInteger)width height:(NSInteger)height quality:(NSInteger)quality {
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)width, (size_t)height, 8, 0, space,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    if (ctx == NULL) return nil;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), image);
    CGImageRef scaled = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (scaled == NULL) return nil;

    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out,
                                                                  CFSTR("public.jpeg"), 1, NULL);
    if (dest == NULL) { CGImageRelease(scaled); return nil; }
    NSDictionary *opts = @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality:
                               @(MAX(0.2, MIN(0.95, quality / 100.0)))};
    CGImageDestinationAddImage(dest, scaled, (__bridge CFDictionaryRef)opts);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(scaled);
    return ok ? out : nil;
}

@end

#pragma mark - ReplayKit broadcast relay (iOS 18-26)

@interface VGScreen () <VGFrameSink>
@property (nonatomic, strong) NSMutableArray<VGSubscriber *> *subscribers;
@property (nonatomic, strong) id engine;
@property (nonatomic, assign) BOOL renderMode;
@property (nonatomic, assign) double renderInterval;
@property (nonatomic, assign) NSInteger quality;
@property (nonatomic, assign) NSInteger maxWidth;
@property (nonatomic, assign) double frameInterval;
@property (nonatomic, assign) long long seq;
@property (nonatomic, strong) NSData *lastJpeg;
@property (nonatomic, assign) NSInteger lastW;
@property (nonatomic, assign) NSInteger lastH;
@property (nonatomic, assign) CFTimeInterval lastFrameAt;
@property (nonatomic, strong) dispatch_source_t bridgeTimer;
@property (nonatomic, assign) unsigned long long bridgeLastStamp;
@property (nonatomic, assign) BOOL bridgeRunning;
@property (nonatomic, assign) BOOL consentPending;
@property (nonatomic, assign) CFTimeInterval lastRenderAt;
#if VG_SIMULATOR
@property (nonatomic, strong) NSTimer *simTimer;
#endif
@end

@implementation VGScreen

- (instancetype)init {
    self = [super init];
    if (self) {
        _subscribers = [NSMutableArray array];
        _quality = 55;
        _maxWidth = 960;
        _frameInterval = 0.1;
        _renderInterval = 1.0;
    }
    return self;
}

+ (BOOL)available {
    if (@available(iOS 27.0, *)) {
        return NSClassFromString(@"SCStream") != nil;
    }
    return NO;
}

- (BOOL)isCapturing {
    return self.subscribers.count > 0 && !self.renderMode;
}

- (BOOL)isRendering {
    return self.subscribers.count > 0 && self.renderMode;
}

- (VGSubscriber *)subscriberForLink:(VGLink *)link {
    @synchronized (self) {
        for (VGSubscriber *s in self.subscribers) {
            if (s.link == link) return s;
        }
    }
    return nil;
}

- (NSDictionary *)start:(NSDictionary *)args forLink:(VGLink *)link {
    if (link == nil) return @{@"ok": @NO, @"error": @"no link"};
    NSInteger fps = [args[@"fps"] integerValue];
    if (fps <= 0) fps = 10;
    fps = MAX(1, MIN(30, fps));
    NSInteger quality = [args[@"quality"] integerValue];
    if (quality <= 0) quality = 55;
    self.quality = MAX(20, MIN(95, quality));
    NSInteger maxWidth = [args[@"max_width"] integerValue];
    if (maxWidth <= 0) maxWidth = 960;
    self.maxWidth = MAX(240, MIN(1920, maxWidth));
    self.frameInterval = 1.0 / (double)fps;
    self.renderMode = NO;

    // Fail fast when ScreenCaptureKit is absent (e.g. restricted iOS 27
    // runtimes). Without this the picker can never appear and the caller
    // waits out the 120 s watchdog for a prompt that will not show.
    if (@available(iOS 27.0, *)) {
        if (![VGScreen available]) {
            return @{@"ok": @NO, @"available": @NO,
                     @"error": @"screen capture is not available on this device"};
        }
    }

    VGSubscriber *sub = [self subscriberForLink:link];
    if (sub == nil) {
        sub = [VGSubscriber new];
        sub.link = link;
        sub.credit = kVGScreenWindow;
        @synchronized (self) { [self.subscribers addObject:sub]; }
    }

    if (@available(iOS 27.0, *)) {
        if (self.consentPending) {
            return @{@"ok": @NO, @"needs_consent": @YES,
                     @"error": @"waiting for screen capture approval on the device"};
        }
        if (self.engine != nil) {
            VGScreenEngine *live = (VGScreenEngine *)self.engine;
            live.maxWidth = self.maxWidth;
            live.quality = self.quality;
            live.minInterval = self.frameInterval;
            return @{@"ok": @YES, @"w": @(self.lastW), @"h": @(self.lastH),
                     @"fps": @(fps), @"quality": @(self.quality), @"window": @(kVGScreenWindow),
                     @"already": @YES};
        }
        VGScreenEngine *engine = [[VGScreenEngine alloc] init];
        engine.sink = self;
        engine.maxWidth = self.maxWidth;
        engine.quality = self.quality;
        engine.minInterval = self.frameInterval;
        self.engine = engine;
        self.consentPending = YES;
        __weak typeof(self) weakSelf = self;
        [engine requestConsent:^(NSError *error) {
            typeof(self) self_ = weakSelf;
            if (!self_) return;
            self_.consentPending = NO;
            if (error) {
                [self_ dropAllSubscribers];
                NSLog(@"[VNCGuard] screen consent failed: %@", error.localizedDescription);
            }
        }];
        return @{@"ok": @NO, @"needs_consent": @YES,
                 @"error": @"approve screen capture on the device"};
    }

    // iOS 18-26: relay frames written by the broadcast extension.
    if ([self sharedFramesDirectory] == nil) {
        [self stopForLink:link];   // undo the subscriber we just added
        return @{@"ok": @NO,
                 @"error": @"screen capture needs the app group entitlement; install with TrollStore or a provisioning profile that allows app groups"};
    }
    [self startBridge];
    return @{@"ok": @NO, @"needs_consent": @YES,
             @"error": @"start the VNC Guard broadcast from Control Center"};
}

- (NSDictionary *)startRender:(NSDictionary *)args forLink:(VGLink *)link {
    NSInteger interval = [args[@"interval_ms"] integerValue];
    if (interval <= 0) interval = 1000;
    NSTimeInterval seconds = MAX(0.5, MIN(300.0, interval / 1000.0));
    NSDictionary *r = [self start:args forLink:link];
#if VG_SIMULATOR
    // The simulator has neither ScreenCaptureKit (SCStream is nil) nor the
    // app-group entitlement the ReplayKit relay needs. Capture the app's own
    // window on a timer so the render pipeline (periodic JPEG frames -> T3
    // frames -> controller) is testable end-to-end. This path is compiled
    // only for simulator builds; device builds are unchanged.
    if (![r[@"ok"] boolValue] && ![r[@"needs_consent"] boolValue]) {
        self.renderMode = YES;
        self.renderInterval = seconds;
        [self startSimulatorRenderForLink:link];
        return @{@"ok": @YES, @"mode": @"screenshot",
                 @"via": @"simulator-self-window",
                 @"interval_ms": @(interval),
                 @"quality": @(self.quality),
                 @"max_width": @(self.maxWidth)};
    }
#endif
    if ([r[@"ok"] boolValue] || [r[@"needs_consent"] boolValue]) {
        // Only claim render mode once the capture path actually exists.
        self.renderMode = YES;
        self.renderInterval = seconds;
        NSMutableDictionary *out = [r mutableCopy];
        out[@"mode"] = @"screenshot";
        out[@"interval_ms"] = @(interval);
        out[@"quality"] = @(self.quality);
        out[@"max_width"] = @(self.maxWidth);
        return out;
    }
    return r;
}

#if VG_SIMULATOR
- (void)startSimulatorRenderForLink:(VGLink *)link {
    VGSubscriber *sub = [self subscriberForLink:link];
    if (sub == nil) {
        sub = [VGSubscriber new];
        sub.link = link;
        sub.credit = kVGScreenWindow;
        @synchronized (self) { [self.subscribers addObject:sub]; }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.simTimer invalidate];
        NSTimeInterval tick = MAX(0.5, self.renderInterval);
        self.simTimer = [NSTimer scheduledTimerWithTimeInterval:tick
                                                       repeats:YES
                                                         block:^(NSTimer *timer) {
            [self captureOwnWindow];
        }];
        [self captureOwnWindow];
    });
}

- (void)stopSimulatorTimer {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.simTimer invalidate];
        self.simTimer = nil;
    });
}

- (void)captureOwnWindow {
    if (self.subscribers.count == 0) { [self stopSimulatorTimer]; return; }
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) { window = w; break; }
        }
        if (window) break;
    }
    if (window == nil && UIApplication.sharedApplication.windows.count > 0) {
        window = UIApplication.sharedApplication.windows.firstObject;
    }
    if (window == nil) return;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = 1.0;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:window.bounds.size format:fmt];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [window drawViewHierarchyInRect:window.bounds afterScreenUpdates:NO];
    }];
    NSInteger w = 0, h = 0;
    NSData *jpeg = [VGImage jpegFromUIImage:image maxWidth:self.maxWidth
                                    quality:self.quality
                                   outWidth:&w outHeight:&h];
    if (jpeg.length > 0) [self deliverJPEG:jpeg width:w height:h];
}
#endif

- (NSDictionary *)stopForLink:(VGLink *)link {
    if (link) {
        VGSubscriber *sub = [self subscriberForLink:link];
        @synchronized (self) { if (sub) [self.subscribers removeObject:sub]; }
    }
    BOOL empty = NO;
    @synchronized (self) { empty = (self.subscribers.count == 0); }
    if (empty) [self stopAll];
    return @{@"ok": @YES};
}

- (NSDictionary *)stopRenderForLink:(VGLink *)link {
    return [self stopForLink:link];
}

- (void)stopAll {
    @synchronized (self) { [self.subscribers removeAllObjects]; }
#if VG_SIMULATOR
    [self stopSimulatorTimer];
#endif
    [self stopBridge];
    if (@available(iOS 27.0, *)) {
        VGScreenEngine *engine = (VGScreenEngine *)self.engine;
        [engine stop];
    }
    self.engine = nil;
    self.lastJpeg = nil;
    self.renderMode = NO;
}

- (void)dropAllSubscribers {
    @synchronized (self) { [self.subscribers removeAllObjects]; }
    self.engine = nil;
}

- (NSDictionary *)info {
    NSMutableArray *links = [NSMutableArray array];
    NSArray<VGSubscriber *> *subs;
    @synchronized (self) { subs = [self.subscribers copy]; }
    for (VGSubscriber *s in subs) {
        [links addObject:@{@"credit": @(s.credit), @"link": s.link.server.sid ?: @""}];
    }
    return @{@"ok": @YES, @"running": @(self.subscribers.count > 0),
             @"mode": self.renderMode ? @"screenshot" : @"stream",
             @"w": @(self.lastW), @"h": @(self.lastH), @"seq": @(self.seq),
             @"fps": @(self.frameInterval > 0 ? (NSInteger)lround(1.0 / self.frameInterval) : 0),
             @"quality": @(self.quality), @"max_width": @(self.maxWidth),
             @"subscribers": links, @"available": @([VGScreen available]),
             @"engine": self.engine ? @"screencapturekit" : (self.bridgeRunning ? @"replaykit" : @"none")};
}

- (NSDictionary *)screenshot:(NSInteger)quality {
    if (self.lastJpeg.length > 0 && CACurrentMediaTime() - self.lastFrameAt < 5.0) {
        return @{@"ok": @YES, @"w": @(self.lastW), @"h": @(self.lastH),
                 @"via": @"stream", @"jpeg_b64": [self b64:self.lastJpeg]};
    }
    return @{@"ok": @NO, @"needs_consent": @YES,
             @"error": @"start screen capture first"};
}

- (void)ack:(long long)seq forLink:(VGLink *)link {
    VGSubscriber *s = [self subscriberForLink:link];
    if (s == nil) return;
    @synchronized (self) {
        s.credit = MIN(kVGScreenWindow, s.credit + 1);
    }
}

#pragma mark - frame fan-out

- (void)deliverJPEG:(NSData *)jpeg width:(NSInteger)width height:(NSInteger)height {
    if (jpeg.length == 0 || width <= 0 || height <= 0) {
        // A nil frame means the capture engine stopped.
        [self stopAll];
        return;
    }
    NSMutableData *payload = nil;
    NSMutableArray<VGLink *> *targets = [NSMutableArray array];
    @synchronized (self) {
        self.seq++;
        self.lastJpeg = jpeg;
        self.lastW = width;
        self.lastH = height;
        self.lastFrameAt = CACurrentMediaTime();

        if (self.renderMode) {
            // Screenshot mode: keep only the newest frame and send on interval.
            if (self.lastFrameAt - self.lastRenderAt < self.renderInterval) return;
            self.lastRenderAt = self.lastFrameAt;
        }

        unsigned char head[20];
        uint32_t s32 = (uint32_t)self.seq;
        uint32_t w32 = (uint32_t)width;
        uint32_t h32 = (uint32_t)height;
        uint64_t ts = (uint64_t)(NSDate.date.timeIntervalSince1970 * 1000);
        for (int i = 0; i < 4; i++) {
            head[i] = (unsigned char)(s32 >> (24 - 8 * i));
            head[4 + i] = (unsigned char)(w32 >> (24 - 8 * i));
            head[8 + i] = (unsigned char)(h32 >> (24 - 8 * i));
        }
        for (int i = 0; i < 8; i++) head[12 + i] = (unsigned char)(ts >> (56 - 8 * i));

        payload = [NSMutableData dataWithCapacity:20 + jpeg.length];
        [payload appendBytes:head length:20];
        [payload appendData:jpeg];

        for (VGSubscriber *s in self.subscribers) {
            VGLink *link = s.link;
            if (link == nil || !link.isReady) continue;
            if (s.credit <= 0) continue;      // drop: show "now", never queue
            s.credit--;
            [targets addObject:link];
        }
    }
    // Send outside the lock: screen_ack arrives on the link's receive thread
    // and must not wait for a socket write.
    for (VGLink *link in targets) {
        if (![link sendType:2 payload:payload droppable:YES]) {
            @synchronized (self) {
                VGSubscriber *s = [self subscriberForLink:link];
                if (s) s.credit = MIN(kVGScreenWindow, s.credit + 1);
            }
        }
    }
}

- (NSString *)b64:(NSData *)data {
    return [data base64EncodedStringWithOptions:0];
}

#pragma mark - ReplayKit relay

- (NSURL *)sharedFramesDirectory {
    NSURL *container = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:kVGAppGroup];
    if (container == nil) return nil;
    NSURL *dir = [container URLByAppendingPathComponent:@"frames" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    return dir;
}

- (void)startBridge {
    if (self.bridgeRunning) return;
    NSURL *dir = [self sharedFramesDirectory];
    if (dir == nil) return;
    self.bridgeRunning = YES;
    dispatch_queue_t q = dispatch_queue_create("vncguard.replay", DISPATCH_QUEUE_SERIAL);
    self.bridgeTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(self.bridgeTimer,
                              dispatch_time(DISPATCH_TIME_NOW, 0),
                              (uint64_t)(0.1 * NSEC_PER_SEC),
                              (uint64_t)(0.02 * NSEC_PER_SEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(self.bridgeTimer, ^{
        [weakSelf pollBridge];
    });
    dispatch_resume(self.bridgeTimer);
}

- (void)stopBridge {
    if (self.bridgeTimer) {
        dispatch_source_cancel(self.bridgeTimer);
        self.bridgeTimer = nil;
    }
    self.bridgeRunning = NO;
}

- (void)pollBridge {
    NSURL *dir = [self sharedFramesDirectory];
    if (dir == nil) return;
    NSArray<NSURL *> *files = [[NSFileManager.defaultManager contentsOfDirectoryAtURL:dir
                                                          includingPropertiesForKeys:nil
                                                                             options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                               error:NULL]
                               sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        return [a.lastPathComponent compare:b.lastPathComponent];
    }];
    if (files.count == 0) return;
    for (NSURL *url in files) {
        if (![url.pathExtension.lowercaseString isEqualToString:@"jpg"]) continue;
        NSString *name = url.lastPathComponent;
        NSArray<NSString *> *parts = [name.stringByDeletingPathExtension componentsSeparatedByString:@"-"];
        if (parts.count < 4) { [NSFileManager.defaultManager removeItemAtURL:url error:NULL]; continue; }
        unsigned long long stamp = strtoull(parts[0].UTF8String, NULL, 10);
        NSInteger w = parts[2].integerValue;
        NSInteger h = parts[3].integerValue;
        if (stamp <= self.bridgeLastStamp) { [NSFileManager.defaultManager removeItemAtURL:url error:NULL]; continue; }
        NSData *jpeg = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:NULL];
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
        self.bridgeLastStamp = stamp;
        if (jpeg.length > 0) [self deliverJPEG:jpeg width:w height:h];
    }
}

@end
