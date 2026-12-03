#import "VGVideo.h"

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

@interface VGVideoRecorder : NSObject <AVCaptureFileOutputRecordingDelegate>
@property (nonatomic, strong) AVCaptureSession *session;
@property (nonatomic, strong) AVCaptureMovieFileOutput *output;
@property (nonatomic, strong) dispatch_semaphore_t done;
@property (nonatomic, strong) NSError *error;
@property (nonatomic, assign) BOOL finished;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, assign) double seconds;
@end

@implementation VGVideoRecorder

- (void)captureOutput:(AVCaptureFileOutput *)output
didFinishRecordingToOutputFileAtURL:(NSURL *)outputFileURL
      fromConnections:(NSArray<AVCaptureConnection *> *)connections
                error:(NSError *)error {
    self.error = error;
    self.path = outputFileURL.path;
    self.finished = YES;
    dispatch_semaphore_signal(self.done);
}

@end

@interface VGVideo ()
@property (nonatomic, strong) VGVideoRecorder *recorder;
@end

@implementation VGVideo

- (BOOL)isRecording {
    return self.recorder != nil;
}

- (NSDictionary *)recordForSeconds:(double)seconds args:(NSDictionary *)args {
    if (self.recorder != nil) return @{@"ok": @NO, @"error": @"a video recording is already running"};
    if (seconds <= 0) seconds = 5;
    seconds = MIN(seconds, 3600);

    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo] != AVAuthorizationStatusAuthorized) {
        return @{@"ok": @NO, @"error": @"camera permission not granted"};
    }
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusAuthorized) {
        return @{@"ok": @NO, @"error": @"microphone permission not granted"};
    }

    BOOL front = [args[@"facing"] isEqualToString:@"front"] ||
                 [args[@"facing"] isEqualToString:@"selfie"];
    AVCaptureSession *session = [AVCaptureSession new];
    session.sessionPreset = AVCaptureSessionPreset1280x720;
    NSError *err = nil;

    AVCaptureDeviceDiscoverySession *ds =
        [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera]
                                                               mediaType:AVMediaTypeVideo
                                                                position:front ? AVCaptureDevicePositionFront : AVCaptureDevicePositionBack];
    AVCaptureDevice *videoDevice = ds.devices.firstObject;
    if (videoDevice == nil) return @{@"ok": @NO, @"error": @"no camera"};
    AVCaptureDeviceInput *videoIn = [AVCaptureDeviceInput deviceInputWithDevice:videoDevice error:&err];
    if (videoIn == nil || ![session canAddInput:videoIn]) {
        return @{@"ok": @NO, @"error": err.localizedDescription ?: @"camera unavailable"};
    }
    [session addInput:videoIn];

    AVCaptureDevice *mic = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio];
    if (mic != nil) {
        AVCaptureDeviceInput *micIn = [AVCaptureDeviceInput deviceInputWithDevice:mic error:&err];
        if (micIn != nil && [session canAddInput:micIn]) [session addInput:micIn];
    }

    AVCaptureMovieFileOutput *output = [AVCaptureMovieFileOutput new];
    if (![session canAddOutput:output]) return @{@"ok": @NO, @"error": @"movie output unavailable"};
    [session addOutput:output];
    AVCaptureConnection *conn = [output connectionWithMediaType:AVMediaTypeVideo];
    if (@available(iOS 17.0, *)) {
        if ([conn isVideoRotationAngleSupported:90]) conn.videoRotationAngle = 90;
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        if (conn.isVideoOrientationSupported) conn.videoOrientation = AVCaptureVideoOrientationPortrait;
#pragma clang diagnostic pop
    }

    // Same rule as the WAV recorder: visible in Files, excluded from backup.
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
                     stringByAppendingPathComponent:@"recordings"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    [[NSURL fileURLWithPath:dir] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    NSString *name = [NSString stringWithFormat:@"video-%lld.mp4",
                      (long long)(NSDate.date.timeIntervalSince1970 * 1000)];
    NSString *path = [dir stringByAppendingPathComponent:name];
    [NSFileManager.defaultManager removeItemAtPath:path error:NULL];

    VGVideoRecorder *rec = [VGVideoRecorder new];
    rec.session = session;
    rec.output = output;
    rec.done = dispatch_semaphore_create(0);
    rec.seconds = seconds;
    rec.path = path;
    self.recorder = rec;

    [session startRunning];
    // AVFoundation ends the file itself at the requested length (the delegate
    // timestamp stays accurate). The timer is only a backstop for runtimes
    // that ignore the limit.
    output.maxRecordedDuration = CMTimeMakeWithSeconds(seconds, 600);
    [output startRecordingToOutputFileURL:[NSURL fileURLWithPath:path] recordingDelegate:rec];
    __weak AVCaptureMovieFileOutput *weakOutput = output;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((seconds + 2) * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        AVCaptureMovieFileOutput *out = weakOutput;
        if (out.isRecording) [out stopRecording];
    });

    long wait = dispatch_semaphore_wait(rec.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((seconds + 25) * NSEC_PER_SEC)));
    if (wait != 0 && output.isRecording) {
        // Backstop in case the duration limit was ignored: stop now and give
        // finalization a bounded window instead of reporting a timeout while
        // the file is still being written.
        @try { [output stopRecording]; } @catch (NSException *ignored) {}
        wait = dispatch_semaphore_wait(rec.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)));
    }
    if (output.isRecording) {
        @try { [output stopRecording]; } @catch (NSException *ignored) {}
    }
    [session stopRunning];
    self.recorder = nil;

    if (wait != 0) return @{@"ok": @NO, @"error": @"video recording timed out"};
    if (rec.error != nil) {
        id finishedOK = rec.error.userInfo[AVErrorRecordingSuccessfullyFinishedKey];
        if (finishedOK == nil || ![finishedOK boolValue]) {
            return @{@"ok": @NO, @"error": rec.error.localizedDescription ?: @"video recording failed"};
        }
    }
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
    if (attrs == nil) return @{@"ok": @NO, @"error": @"video file missing"};
    return @{@"ok": @YES, @"path": path, @"name": name,
             @"size": @([attrs[NSFileSize] longLongValue]),
             @"seconds": @(seconds), @"facing": front ? @"front" : @"back",
             @"w": @1280, @"h": @720};
}

- (void)stop {
    VGVideoRecorder *rec = self.recorder;
    if (rec == nil) return;
    if (rec.output.isRecording) [rec.output stopRecording];
}

@end
