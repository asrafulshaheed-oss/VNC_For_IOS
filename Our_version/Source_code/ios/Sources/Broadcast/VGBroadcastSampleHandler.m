//
//  VGBroadcastSampleHandler.m
//  VNC Guard broadcast upload extension (iOS 18-26 screen capture)
//
//  ReplayKit hands the extension CMSampleBuffers from the whole display.
//  We encode the newest video frame as JPEG and drop it in the shared app
//  group; the main app polls that folder and forwards frames over the
//  normal vncguard.v1 link. Keeping the extension dumb means it can be
//  killed by the system at any time without breaking the connection.
//

#import <ReplayKit/ReplayKit.h>
#import <UIKit/UIKit.h>
#import <CoreImage/CoreImage.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>

static NSString *const kVGBroadcastGroup = @"group.com.vncguard.ios";
static const NSInteger kVGBroadcastMaxWidth = 960;
static const double kVGBroadcastQuality = 0.55;
static const CFTimeInterval kVGBroadcastMinInterval = 1.0 / 10.0;

@interface VGBroadcastSampleHandler : RPBroadcastSampleHandler
@property (nonatomic, strong) CIContext *ciContext;
@property (nonatomic, assign) CFTimeInterval lastSent;
@property (nonatomic, assign) unsigned long long seq;
@end

@implementation VGBroadcastSampleHandler

- (instancetype)init {
    self = [super init];
    if (self) {
        _ciContext = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @NO}];
    }
    return self;
}

- (NSURL *)framesDirectory {
    NSURL *container = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:kVGBroadcastGroup];
    if (container == nil) return nil;
    NSURL *dir = [container URLByAppendingPathComponent:@"frames" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    return dir;
}

- (void)broadcastStartedWithSetupInfo:(NSDictionary<NSString *, NSObject *> *)setupInfo {
    NSLog(@"[VNCGuard] broadcast started");
    self.lastSent = 0;
    self.seq = 0;
}

- (void)broadcastPaused {
    NSLog(@"[VNCGuard] broadcast paused");
}

- (void)broadcastResumed {
    NSLog(@"[VNCGuard] broadcast resumed");
}

- (void)broadcastFinished {
    NSLog(@"[VNCGuard] broadcast finished");
    NSURL *dir = [self framesDirectory];
    if (dir == nil) return;
    for (NSURL *url in [NSFileManager.defaultManager contentsOfDirectoryAtURL:dir
                                                    includingPropertiesForKeys:nil
                                                                       options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                         error:NULL]) {
        if ([url.pathExtension.lowercaseString isEqualToString:@"jpg"]) {
            [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
        }
    }
}

- (void)processSampleBuffer:(CMSampleBufferRef)sampleBuffer withType:(RPSampleBufferType)sampleBufferType {
    if (sampleBufferType != RPSampleBufferTypeVideo) return;
    if (!CMSampleBufferIsValid(sampleBuffer)) return;

    CFTimeInterval now = CACurrentMediaTime();
    if (now - self.lastSent < kVGBroadcastMinInterval) return;

    CVImageBufferRef buffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (buffer == NULL) return;

    CIImage *image = [CIImage imageWithCVPixelBuffer:buffer];
    if (image == nil) return;

    CGSize extent = image.extent.size;
    if (extent.width < 2 || extent.height < 2) return;
    CGFloat scale = extent.width > kVGBroadcastMaxWidth ? kVGBroadcastMaxWidth / extent.width : 1.0;
    NSInteger width = (NSInteger)lround(extent.width * scale);
    NSInteger height = (NSInteger)lround(extent.height * scale);
    if (width < 2 || height < 2) return;

    CGImageRef cg = [self.ciContext createCGImage:image fromRect:image.extent];
    if (cg == NULL) return;
    NSData *jpeg = [self jpegFromImage:cg width:width height:height];
    CGImageRelease(cg);
    if (jpeg.length == 0) return;

    NSURL *dir = [self framesDirectory];
    if (dir == nil) return;
    self.lastSent = now;
    self.seq++;
    unsigned long long stamp = (unsigned long long)(NSDate.date.timeIntervalSince1970 * 1000);
    NSString *name = [NSString stringWithFormat:@"%llu-%llu-%ld-%ld.jpg",
                      stamp, self.seq, (long)width, (long)height];
    [jpeg writeToURL:[dir URLByAppendingPathComponent:name] atomically:YES];
    [self prune:dir];
}

- (void)prune:(NSURL *)dir {
    NSArray<NSURL *> *files = [[NSFileManager.defaultManager contentsOfDirectoryAtURL:dir
                                                          includingPropertiesForKeys:nil
                                                                             options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                               error:NULL]
                               sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        return [a.lastPathComponent compare:b.lastPathComponent];
    }];
    if (files.count <= 4) return;
    NSUInteger drop = files.count - 4;
    for (NSUInteger i = 0; i < drop; i++) {
        [NSFileManager.defaultManager removeItemAtURL:files[i] error:NULL];
    }
}

- (NSData *)jpegFromImage:(CGImageRef)image width:(NSInteger)width height:(NSInteger)height {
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
                               @(kVGBroadcastQuality)};
    CGImageDestinationAddImage(dest, scaled, (__bridge CFDictionaryRef)opts);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(scaled);
    return ok ? out : nil;
}

@end
