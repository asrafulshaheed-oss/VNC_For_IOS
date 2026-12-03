#import "VGCamera.h"
#import "VGLink.h"
#import "VGImage.h"

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

static const NSInteger kVGPhotoWindow = 2;

@interface VGPhotoJob : NSObject <AVCapturePhotoCaptureDelegate>
@property (nonatomic, strong) dispatch_semaphore_t semaphore;
@property (nonatomic, strong) NSData *jpeg;
@property (nonatomic, assign) NSInteger width;
@property (nonatomic, assign) NSInteger height;
@property (nonatomic, copy) NSString *error;
@property (nonatomic, assign) NSInteger quality;
@property (nonatomic, assign) NSInteger maxWidth;
@end

@implementation VGPhotoJob

- (instancetype)init {
    self = [super init];
    if (self) _semaphore = dispatch_semaphore_create(0);
    return self;
}

- (void)captureOutput:(AVCapturePhotoOutput *)output
didFinishProcessingPhoto:(AVCapturePhoto *)photo error:(NSError *)error {
    if (error) {
        self.error = error.localizedDescription;
    } else {
        NSData *data = [photo fileDataRepresentation];
        UIImage *image = data ? [UIImage imageWithData:data] : nil;
        if (image != nil) {
            NSInteger w = 0, h = 0;
            self.jpeg = [VGImage jpegFromUIImage:image maxWidth:self.maxWidth quality:self.quality
                                        outWidth:&w outHeight:&h];
            self.width = w;
            self.height = h;
        }
        if (self.jpeg == nil) self.error = @"photo encoding failed";
    }
    dispatch_semaphore_signal(self.semaphore);
}

@end

@interface VGCameraSubscriber : NSObject
@property (nonatomic, weak) VGLink *link;
@property (nonatomic, assign) NSInteger credit;
@end

@implementation VGCameraSubscriber
@end

@interface VGCamera () <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (nonatomic, strong) AVCaptureSession *session;
@property (nonatomic, strong) AVCaptureVideoDataOutput *output;
@property (nonatomic, strong) dispatch_queue_t sessionQueue;
@property (nonatomic, strong) dispatch_queue_t videoQueue;
@property (nonatomic, strong) NSMutableArray<VGCameraSubscriber *> *subscribers;
@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) BOOL front;
@property (nonatomic, assign) double interval;
@property (nonatomic, assign) CFTimeInterval lastFrame;
@property (nonatomic, assign) NSInteger quality;
@property (nonatomic, assign) NSInteger maxWidth;
@property (nonatomic, assign) long long seq;
@property (nonatomic, assign) NSUInteger generation;
@end

@implementation VGCamera

- (instancetype)init {
    self = [super init];
    if (self) {
        _subscribers = [NSMutableArray array];
        _sessionQueue = dispatch_queue_create("vncguard.camera.session", DISPATCH_QUEUE_SERIAL);
        _videoQueue = dispatch_queue_create("vncguard.camera.video", DISPATCH_QUEUE_SERIAL);
        _interval = 1.0;
        _quality = 60;
        _maxWidth = 960;
    }
    return self;
}

- (BOOL)isRunning {
    return self.running;
}

- (NSString *)facing {
    return self.front ? @"front" : @"back";
}

- (VGCameraSubscriber *)subscriberForLink:(VGLink *)link {
    @synchronized (self) {
        for (VGCameraSubscriber *s in self.subscribers) if (s.link == link) return s;
    }
    return nil;
}

- (NSDictionary *)start:(NSDictionary *)args forLink:(VGLink *)link {
    if (link == nil) return @{@"ok": @NO, @"error": @"no link"};
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusDenied || status == AVAuthorizationStatusRestricted) {
        return @{@"ok": @NO, @"error": @"camera permission not granted"};
    }
    if (status == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {}];
        return @{@"ok": @NO, @"error": @"camera permission requested; approve it on the device"};
    }

    BOOL wantFront = [args[@"facing"] isEqualToString:@"front"] ||
                     [args[@"facing"] isEqualToString:@"selfie"];
    NSInteger intervalMs = [args[@"interval_ms"] integerValue];
    if (intervalMs <= 0) intervalMs = 1000;
    intervalMs = MAX(100, MIN(86400000, intervalMs));
    NSInteger q = [args[@"quality"] integerValue];
    self.quality = MAX(20, MIN(95, q <= 0 ? 60 : q));
    NSInteger mw = [args[@"max_width"] integerValue];
    self.maxWidth = MAX(240, MIN(1920, mw <= 0 ? 960 : mw));
    self.interval = intervalMs / 1000.0;

    // Discover the device synchronously so a caller on a device with no
    // camera gets a clean failure instead of a false ok:true with no frames.
    AVCaptureDevicePosition wantPos = wantFront ? AVCaptureDevicePositionFront
                                                : AVCaptureDevicePositionBack;
    AVCaptureDeviceDiscoverySession *probe =
        [AVCaptureDeviceDiscoverySession
            discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera]
                                  mediaType:AVMediaTypeVideo
                                   position:wantPos];
    if (probe.devices.firstObject == nil) {
        return @{@"ok": @NO, @"error": @"no camera"};
    }

    VGCameraSubscriber *sub = [self subscriberForLink:link];
    if (sub == nil) {
        sub = [VGCameraSubscriber new];
        sub.link = link;
        sub.credit = kVGPhotoWindow;
        @synchronized (self) { [self.subscribers addObject:sub]; }
    }

    BOOL sameSource = self.running && wantFront == self.front;
    if (sameSource) {
        return @{@"ok": @YES, @"mode": @"camera", @"facing": [self facing],
                 @"interval_ms": @(intervalMs), @"quality": @(self.quality),
                 @"max_width": @(self.maxWidth), @"already": @YES};
    }

    self.front = wantFront;
    [self rebuildSession];
    return @{@"ok": @YES, @"mode": @"camera", @"facing": [self facing],
             @"interval_ms": @(intervalMs), @"quality": @(self.quality),
             @"max_width": @(self.maxWidth), @"w": @(self.maxWidth)};
}

- (void)rebuildSession {
    // Every start/stop bumps the generation; a session build that was queued
    // before a stop must not bring the camera back up.
    NSUInteger gen = ++self.generation;
    dispatch_async(self.sessionQueue, ^{
        if (gen != self.generation) return;
        [self.session stopRunning];
        self.session = nil;
        self.output = nil;
        self.running = NO;

        AVCaptureSession *session = [AVCaptureSession new];
        session.sessionPreset = AVCaptureSessionPreset1280x720;
        AVCaptureDevicePosition pos = self.front ? AVCaptureDevicePositionFront : AVCaptureDevicePositionBack;
        AVCaptureDeviceDiscoverySession *ds =
            [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera]
                                                                   mediaType:AVMediaTypeVideo
                                                                    position:pos];
        AVCaptureDevice *device = ds.devices.firstObject;
        if (device == nil) {
            NSLog(@"[VNCGuard] no camera at position %ld", (long)pos);
            return;
        }
        NSError *err = nil;
        AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&err];
        if (input == nil || ![session canAddInput:input]) {
            NSLog(@"[VNCGuard] camera input failed: %@", err.localizedDescription);
            return;
        }
        [session addInput:input];

        AVCaptureVideoDataOutput *out = [AVCaptureVideoDataOutput new];
        out.alwaysDiscardsLateVideoFrames = YES;
        out.videoSettings = @{(NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)};
        [out setSampleBufferDelegate:self queue:self.videoQueue];
        if (![session canAddOutput:out]) return;
        [session addOutput:out];
        AVCaptureConnection *conn = [out connectionWithMediaType:AVMediaTypeVideo];
        if (@available(iOS 17.0, *)) {
            if ([conn isVideoRotationAngleSupported:90]) conn.videoRotationAngle = 90;
        } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            if (conn.isVideoOrientationSupported) conn.videoOrientation = AVCaptureVideoOrientationPortrait;
#pragma clang diagnostic pop
        }
        self.output = out;
        self.session = session;
        [session startRunning];
        if (gen != self.generation) {
            [session stopRunning];
            self.session = nil;
            self.output = nil;
            return;
        }
        self.running = YES;
    });
}

- (NSDictionary *)stopForLink:(VGLink *)link {
    if (link) {
        VGCameraSubscriber *sub = [self subscriberForLink:link];
        @synchronized (self) { if (sub) [self.subscribers removeObject:sub]; }
    }
    BOOL empty = NO;
    @synchronized (self) { empty = (self.subscribers.count == 0); }
    if (empty) [self stopAll];
    return @{@"ok": @YES};
}

- (void)stopAll {
    self.generation++;
    @synchronized (self) { [self.subscribers removeAllObjects]; }
    self.running = NO;
    AVCaptureSession *session = self.session;
    dispatch_async(self.sessionQueue, ^{
        [session stopRunning];
    });
    self.session = nil;
    self.output = nil;
}

- (NSDictionary *)info {
    NSMutableArray *links = [NSMutableArray array];
    NSArray<VGCameraSubscriber *> *subs;
    @synchronized (self) { subs = [self.subscribers copy]; }
    for (VGCameraSubscriber *s in subs) {
        [links addObject:@{@"credit": @(s.credit), @"link": s.link.server.sid ?: @""}];
    }
    return @{@"ok": @YES, @"on": @(self.running), @"facing": [self facing],
             @"interval_ms": @((NSInteger)lround(self.interval * 1000)),
             @"w": @(self.maxWidth), @"h": @0, @"subscribers": links};
}

#pragma mark - frames

- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
       fromConnection:(AVCaptureConnection *)connection {
    if (!self.running) return;
    @synchronized (self) { if (self.subscribers.count == 0) return; }
    CFTimeInterval now = CACurrentMediaTime();
    if (now - self.lastFrame < self.interval) return;
    self.lastFrame = now;

    NSInteger w = 0, h = 0;
    NSData *jpeg = [VGImage jpegFromSampleBuffer:sampleBuffer maxWidth:self.maxWidth
                                          quality:self.quality outWidth:&w outHeight:&h];
    if (jpeg.length == 0) return;
    [self sendJPEG:jpeg width:w height:h];
}

- (void)sendJPEG:(NSData *)jpeg width:(NSInteger)width height:(NSInteger)height {
    self.seq++;
    uint8_t head[20];
    uint32_t s32 = (uint32_t)self.seq, w32 = (uint32_t)width, h32 = (uint32_t)height;
    uint64_t ts = (uint64_t)(NSDate.date.timeIntervalSince1970 * 1000);
    for (int i = 0; i < 4; i++) {
        head[i] = (uint8_t)(s32 >> (24 - 8 * i));
        head[4 + i] = (uint8_t)(w32 >> (24 - 8 * i));
        head[8 + i] = (uint8_t)(h32 >> (24 - 8 * i));
    }
    for (int i = 0; i < 8; i++) head[12 + i] = (uint8_t)(ts >> (56 - 8 * i));
    NSMutableData *payload = [NSMutableData dataWithCapacity:20 + jpeg.length];
    [payload appendBytes:head length:20];
    [payload appendData:jpeg];

    NSArray<VGCameraSubscriber *> *subs;
    @synchronized (self) { subs = [self.subscribers copy]; }
    for (VGCameraSubscriber *s in subs) {
        VGLink *link = s.link;
        if (link == nil || !link.isReady) continue;
        // Camera frames are droppable and uncredited, like the Android agent:
        // the interval already bounds the rate.
        [link sendType:2 payload:payload droppable:YES];
    }
}

#pragma mark - stills

- (NSDictionary *)capture:(NSString *)facing quality:(NSInteger)quality {
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status != AVAuthorizationStatusAuthorized) {
        if (status == AVAuthorizationStatusNotDetermined) {
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {}];
        }
        return @{@"ok": @NO, @"error": @"camera permission not granted"};
    }
    BOOL front = [facing isEqualToString:@"front"] || [facing isEqualToString:@"selfie"];

    // Reuse a running session when it already points the right way.
    if (self.running && front == self.front) {
        return [self captureOnSession:self.session front:front quality:quality];
    }

    // Different facing while the live feed owns the camera: only one session
    // may hold it, so pause the feed (stopRunning is synchronous on its own
    // queue), take the still, then rebuild the feed with its original facing.
    BOOL pausedRender = NO;
    if (self.running) {
        dispatch_sync(self.sessionQueue, ^{
            [self.session stopRunning];
            self.running = NO;
        });
        pausedRender = YES;
    }

    AVCaptureSession *session = [AVCaptureSession new];
    session.sessionPreset = AVCaptureSessionPresetPhoto;
    AVCaptureDeviceDiscoverySession *ds =
        [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera]
                                                               mediaType:AVMediaTypeVideo
                                                                position:front ? AVCaptureDevicePositionFront : AVCaptureDevicePositionBack];
    AVCaptureDevice *device = ds.devices.firstObject;
    if (device == nil) return @{@"ok": @NO, @"error": @"no camera"};
    NSError *err = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&err];
    if (input == nil) return @{@"ok": @NO, @"error": err.localizedDescription ?: @"camera unavailable"};
    if (![session canAddInput:input]) return @{@"ok": @NO, @"error": @"cannot open camera"};
    [session addInput:input];
    NSDictionary *result = [self captureOnSession:session front:front quality:quality];

    if (pausedRender) {
        BOOL wanted;
        @synchronized (self) { wanted = self.subscribers.count > 0; }
        if (wanted) [self rebuildSession];
    }
    return result;
}

- (NSDictionary *)captureOnSession:(AVCaptureSession *)session front:(BOOL)front quality:(NSInteger)quality {
    if (session == nil) return @{@"ok": @NO, @"error": @"no camera session"};
    AVCapturePhotoOutput *photoOut = [AVCapturePhotoOutput new];
    if (![session canAddOutput:photoOut]) return @{@"ok": @NO, @"error": @"photo output unavailable"};
    [session addOutput:photoOut];

    VGPhotoJob *job = [VGPhotoJob new];
    job.quality = MAX(20, MIN(95, quality <= 0 ? 80 : quality));
    job.maxWidth = 1600;

    BOOL alreadyRunning = session.isRunning;
    if (!alreadyRunning) [session startRunning];

    AVCapturePhotoSettings *settings = [AVCapturePhotoSettings photoSettings];
    @try {
        [photoOut capturePhotoWithSettings:settings delegate:job];
    } @catch (NSException *e) {
        if (!alreadyRunning) [session stopRunning];
        return @{@"ok": @NO, @"error": e.reason ?: @"capture failed"};
    }
    long wait = dispatch_semaphore_wait(job.semaphore, dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC));
    if (!alreadyRunning) [session stopRunning];
    [session removeOutput:photoOut];

    if (wait != 0) return @{@"ok": @NO, @"error": @"camera capture timed out"};
    if (job.jpeg.length == 0) return @{@"ok": @NO, @"error": job.error ?: @"capture failed"};
    return @{@"ok": @YES, @"jpeg_b64": [job.jpeg base64EncodedStringWithOptions:0],
             @"w": @(job.width), @"h": @(job.height), @"facing": front ? @"front" : @"back"};
}

@end
